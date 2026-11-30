{ pkgs, ... }:

{
  # ---------------------------------------------------------------------
  # Tablet mode: fw12 is a convertible, and a grabbed keyboard folded behind
  # the screen still reports keypresses. Stop kanata when the lid flips past
  # tablet position, start it again on the way back.
  #
  # fw12 only -- import alongside modules/kanata.nix, which provides
  # kanata-keyboard.service that this watcher pauses/resumes. Do not import
  # this on a non-convertible host: with no SW_TABLET_MODE switch to find,
  # the watcher script exits 0 immediately and Restart=always just spins it
  # every RestartSec forever, spamming the journal for no benefit.
  # ---------------------------------------------------------------------

  environment.systemPackages = with pkgs; [
    libinput
    evtest
  ];

  environment.etc."kanata-tablet-watcher.sh" = {
    mode = "0755";
    text = ''
      #!${pkgs.bash}/bin/bash
      WAS_RUNNING_FLAG="/run/kanata-was-running"

      # Find whichever evdev node carries SW_TABLET_MODE rather than trusting
      # a fixed /dev/input/event4 -- that numbering is assignment order, so a
      # kernel bump or a USB device present at boot silently renumbers it and
      # the watcher starts querying something that is not the lid sensor.
      # evtest --query exits 10 when the switch is set, 0 when it is clear,
      # and non-zero/other when the device has no such switch at all.
      find_tablet_switch() {
        local dev rc
        for dev in /dev/input/event*; do
          [ -e "$dev" ] || continue
          ${pkgs.evtest}/bin/evtest --query "$dev" EV_SW SW_TABLET_MODE >/dev/null 2>&1
          rc=$?
          if [ $rc -eq 0 ] || [ $rc -eq 10 ]; then
            echo "$dev"
            return 0
          fi
        done
        return 1
      }

      TABLET_DEV="$(find_tablet_switch)" || {
        echo "no SW_TABLET_MODE device found; nothing to watch"
        exit 0
      }
      echo "watching tablet-mode switch on $TABLET_DEV"

      # Boot/restart straight into tablet mode: catch up to the current state
      # rather than waiting for the next transition.
      ${pkgs.evtest}/bin/evtest --query "$TABLET_DEV" EV_SW SW_TABLET_MODE
      tablet_mode_status=$?
      if [[ $tablet_mode_status -eq 10 ]] && systemctl is-active --quiet kanata-keyboard.service; then
        echo "boot up in tablet mode. pausing kanata"
        touch $WAS_RUNNING_FLAG
        systemctl stop kanata-keyboard.service
      fi

      ${pkgs.libinput}/bin/libinput debug-events 2>/dev/null | while read -r line; do
        if echo "$line" | grep -q "switch tablet-mode state 1"; then
          if systemctl is-active --quiet kanata-keyboard.service; then
            echo "kanata was running and going to tablet mode. pausing kanata"
            touch "$WAS_RUNNING_FLAG"
            systemctl stop kanata-keyboard.service
          fi

        elif echo "$line" | grep -q "switch tablet-mode state 0"; then
          if [ -f "$WAS_RUNNING_FLAG" ]; then
            echo "kanata was paused. resuming"
            rm -f "$WAS_RUNNING_FLAG"
            systemctl start kanata-keyboard.service
          fi
        fi
      done
    '';
  };

  systemd.services.kanata-tablet-watcher = {
    description = "Stop/start kanata based on tablet mode switch";
    wantedBy = [ "multi-user.target" ];
    after = [
      "kanata-keyboard.service"
      "systemd-udevd.service"
    ];

    serviceConfig = {
      ExecStart = "/etc/kanata-tablet-watcher.sh";
      Restart = "always";
      RestartSec = "2s";
      User = "root";
    };
  };
}
