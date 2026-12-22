# sshreset HOST [ssh-args...]: for when ssh refuses a connection with
# "REMOTE HOST IDENTIFICATION HAS CHANGED" -- expected churn on dev boxes
# that get reimaged/reinstalled, not a real MITM. Strict host-key checking
# stays the default for every other ssh invocation; this is an explicit,
# per-use "yes, I know, trust whatever key it's presenting now" rather than
# a blanket StrictHostKeyChecking=no somewhere in ssh config.
#
# Keeps trusted dev-box keys in their own file (~/.ssh/known_hosts_dev)
# instead of your real known_hosts, so this never has to touch or prune
# that file.
function sshreset() {
    if [ $# -eq 0 ]; then
        echo "usage: sshreset <host> [ssh args...]" >&2
        return 1
    fi
    local host="$1"
    shift
    local bare_host="${host#*@}"
    local dev_known_hosts="$HOME/.ssh/known_hosts_dev"

    ssh-keygen -R "$bare_host" -f "$dev_known_hosts" >/dev/null 2>&1

    ssh -o UserKnownHostsFile="$dev_known_hosts" -o StrictHostKeyChecking=accept-new "$host" "$@"
}
