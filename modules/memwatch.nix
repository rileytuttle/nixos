# modules/memwatch.nix
#
# A once-a-minute memory flight recorder, for the next time fw12 runs out of
# memory. Why it exists: on 2026-12-21 the kernel OOM-killed its way through
# the whole session (niri included), and on 2026-12-22 it killed the DMS lock
# screen (see modules/niri.nix, home/dank-material-shell.nix). The kernel's
# own OOM report says *what kind* of memory was full but never *who* held it:
#
#   21:56:29  shmem 13.3 GB, gpu_active 76 MB   -> killed bambustu_main
#   21:58:15  shmem 67 MB,   gpu_active 15.1 GB -> 14.4 GiB in ttm_pool_alloc_page
#
# By the time anyone looks, the processes that owned it are dead. So this
# records, every minute, the things that answer "who", while they still
# exist:
#
#   - /proc/meminfo headline numbers (MemAvailable, Shmem, GPUActive, ...)
#   - GPU memory per process, from the DRM fdinfo xe exposes on every
#     /dev/dri fd (drm-total-*/drm-resident-*), de-duplicated by client id.
#     Printed next to the kernel's GPUActive total: if GPUActive is far
#     above the per-client sum, the memory has no living owner -- a driver
#     leak, not an app.
#   - shmem: per-process RssShmem, memfds by size (an unmapped memfd shows
#     up nowhere else), and tmpfs mounts.
#   - top processes by RSS
#   - top kernel allocation sites from /proc/allocinfo
#     (CONFIG_MEM_ALLOC_PROFILING is on in this kernel; that is where the
#     "14.4 GiB ttm_pool.c:192" line in the OOM report comes from)
#
# Logs: /var/log/memwatch/YYYY-MM-DD.log, one "=====" block per minute, kept
# 7 days, readable by wheel without sudo. Roughly 4 MB a day. Reading one
# after an OOM: `journalctl -k | grep -i oom-kill` for the time, then scroll
# the day's log back from there and watch which number climbs.
#
# Early warning: when GPU memory or shmem crosses its threshold, or
# MemAvailable drops below its percentage, it logs a warning
# (`journalctl -t memwatch`) and sends a desktop notification -- at most once
# per 30 minutes -- so the leak can be caught live, before the OOM killer
# destroys the evidence.
#
# `memwatch` prints the same snapshot on demand; under sudo it can see every
# process, without it only your own.
{ pkgs, lib, ... }:

let
  gpuWarnMiB = 4096;
  shmemWarnMiB = 4096;
  availWarnPct = 15;
  alertEveryMin = 30;

  memwatch = pkgs.writeShellApplication {
    name = "memwatch";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      gawk
      gnugrep
      procps
      util-linux
      libnotify
    ];
    text = ''
      shopt -s nullglob
      # writeShellApplication turns pipefail on, and every list here ends in
      # `| head`: the producer taking SIGPIPE would abort the whole snapshot.
      set +o pipefail

      section() { printf '\n--- %s\n' "$1"; }

      # A /proc/meminfo field in KiB, 0 if this kernel doesn't have it.
      mi() { awk -v k="$1:" '$1 == k { v = $2 } END { print v + 0 }' /proc/meminfo; }

      snapshot() {
        printf '===== %s\n' "$(date --iso-8601=seconds)"
        awk '
          /^(MemTotal|MemAvailable|AnonPages|Shmem|GPUActive|GPUReclaim|SUnreclaim|SwapTotal|SwapFree):/ {
            printf "%s %.0fM  ", $1, $2 / 1024
          }
          END { print "" }' /proc/meminfo

        section "GPU memory per process (MiB: resident total shared  pid comm)"
        gpu_rows=$(
          find /proc/[0-9]*/fd -maxdepth 1 -lname '/dev/dri/*' 2>/dev/null |
          while read -r fdlink; do
            pid=''${fdlink#/proc/}; pid=''${pid%%/*}; fd=''${fdlink##*/}
            comm=$(cat "/proc/$pid/comm" 2>/dev/null) || continue
            awk -v pid="$pid" -v comm="$comm" '
              function k(v, u) {
                if (u == "KiB") return v
                if (u == "MiB") return v * 1024
                if (u == "GiB") return v * 1048576
                return v / 1024
              }
              /^drm-client-id:/ { id = $2 }
              # [a-z]+: and not a bare prefix -- xe also prints engine
              # counters as drm-total-cycles-rcs: etc., which are not memory.
              /^drm-total-[a-z]+:/    { t += k($2, $3) }
              /^drm-resident-[a-z]+:/ { r += k($2, $3) }
              /^drm-shared-[a-z]+:/   { s += k($2, $3) }
              END { if (id != "") printf "%s\t%s\t%s\t%d\t%d\t%d\n", pid, comm, id, t, r, s }
            ' "/proc/$pid/fdinfo/$fd" 2>/dev/null || true
          done |
          awk -F'\t' '!seen[$3]++ { t[$1] += $4; r[$1] += $5; s[$1] += $6; n[$1] = $2 }
            END { for (p in t) printf "%9.1f %9.1f %9.1f  %7s %s\n", r[p]/1024, t[p]/1024, s[p]/1024, p, n[p] }' |
          sort -rn
        )
        printf '%s\n' "$gpu_rows" | head -10
        printf '%s\n' "$gpu_rows" | awk -v active="$(mi GPUActive)" '
          { sum += $1 }
          END { printf "per-client resident sum %.0fM (shared buffers counted per client) vs kernel GPUActive %.0fM\n", sum, active / 1024 }'

        section "shmem mapped per process (MiB  pid comm)"
        awk '/^RssShmem:/ && $2 > 10240 { split(FILENAME, a, "/"); printf "%.1f %s\n", $2 / 1024, a[3] }' \
          /proc/[0-9]*/smaps_rollup 2>/dev/null |
        while read -r mib pid; do
          printf '%9s  %7s %s\n' "$mib" "$pid" "$(cat "/proc/$pid/comm" 2>/dev/null)"
        done | sort -rn | head -8

        section "memfds by size (MiB  pid comm  name)"
        find /proc/[0-9]*/fd -maxdepth 1 -lname '/memfd:*' 2>/dev/null |
        while read -r fdlink; do
          pid=''${fdlink#/proc/}; pid=''${pid%%/*}
          size=$(stat -L -c %s "$fdlink" 2>/dev/null) || continue
          [ "$size" -ge 10485760 ] || continue
          printf '%9.1f  %7s %s  %s\n' "$((size / 1048576))" "$pid" \
            "$(cat "/proc/$pid/comm" 2>/dev/null)" "$(readlink "$fdlink")"
        done | sort -rn | head -8

        section "tmpfs (used target)"
        df -h -t tmpfs --output=used,target 2>/dev/null | tail -n +2 | sort -rh | head -5

        section "top RSS (MiB  pid comm)"
        ps -eo rss=,pid=,comm= --sort=-rss | head -8 |
          awk '{ printf "%9.1f  %7s %s\n", $1 / 1024, $2, $3 }'

        if [ -r /proc/allocinfo ]; then
          section "top kernel allocation sites (/proc/allocinfo)"
          tail -n +3 /proc/allocinfo | sort -nr | head -10 |
            awk '{ printf "%9.1f MiB  %s %s\n", $1 / 1048576, $3, $4 }'
        fi
        echo
      }

      # notify <urgency> <summary> <body>, to every logged-in user's session
      # bus (same approach as modules/smart-sleep.nix).
      notify() {
        for dir in /run/user/[0-9]*; do
          uid="''${dir##*/}"
          [ "$uid" -ge 1000 ] && [ -S "$dir/bus" ] || continue
          user=$(id -nu "$uid" 2>/dev/null) || continue
          runuser -u "$user" -- env DBUS_SESSION_BUS_ADDRESS="unix:path=$dir/bus" \
            notify-send -u "$1" -t 0 "$2" "$3" || true
        done
      }

      check_thresholds() {
        local gpu shmem avail total reasons="" now last state=/run/memwatch/last-alert
        gpu=$(( $(mi GPUActive) / 1024 ))
        shmem=$(( $(mi Shmem) / 1024 ))
        avail=$(mi MemAvailable); total=$(mi MemTotal)
        [ "$gpu" -ge ${toString gpuWarnMiB} ] && reasons+="GPU memory ''${gpu} MiB; "
        [ "$shmem" -ge ${toString shmemWarnMiB} ] && reasons+="shmem ''${shmem} MiB; "
        [ $(( avail * 100 / total )) -lt ${toString availWarnPct} ] &&
          reasons+="only $(( avail / 1024 )) MiB available; "
        [ -n "$reasons" ] || return 0

        logger -p user.warning -t memwatch -- "''${reasons% } -- see $log_file"
        now=$(date +%s)
        last=$(cat "$state" 2>/dev/null || echo 0)
        [ $(( now - last )) -ge ${toString (alertEveryMin * 60)} ] || return 0
        echo "$now" > "$state"
        notify critical "Memory filling up" \
          "''${reasons% }. Run 'sudo memwatch' now to see who holds it; history in $log_file."
      }

      if [ "''${1:-}" = "--record" ]; then
        mkdir -p /var/log/memwatch /run/memwatch
        log_file=/var/log/memwatch/$(date +%F).log
        snapshot >> "$log_file" 2>&1
        check_thresholds
      else
        [ "$(id -u)" -eq 0 ] || echo "(not root: only your own processes are visible; try sudo memwatch)"
        snapshot
      fi
    '';
  };
in
{
  environment.systemPackages = [ memwatch ];

  systemd.services.memwatch = {
    description = "Record a memory-usage snapshot (see modules/memwatch.nix)";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${memwatch}/bin/memwatch --record";
      Nice = 10;
      IOSchedulingClass = "idle";
      # The recorder is most useful in exactly the minutes before an OOM,
      # so don't let it be an early victim.
      OOMScoreAdjust = -500;
    };
  };

  systemd.timers.memwatch = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "1min";
      OnUnitActiveSec = "1min";
      AccuracySec = "5s";
    };
  };

  # wheel can read the logs without sudo; files older than 7 days go.
  systemd.tmpfiles.rules = [ "d /var/log/memwatch 0750 root wheel 7d" ];
}
