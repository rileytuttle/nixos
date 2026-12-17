#!/usr/bin/env bash
# Send the focused window to a floating "pip" grid workspace -- creating
# that workspace on demand if it doesn't exist yet, and floating the window
# if it isn't already -- then snap up to 4 floating windows there (the most
# recently opened ones) into a 2x2 grid. Bound to Mod+4 in niri-config.kdl.
set -euo pipefail

workspace_name="pip"
max=4

# DMS's top bar reserves this much height via a layer-shell exclusive zone.
# move-floating-window's Y coordinate is relative to the usable area below
# it, but outputs' logical height is the full panel height -- subtract it
# here so the bottom row doesn't overflow past the screen edge. Adjust if
# the bar height changes.
top_bar_px=44

focused_json=$(niri msg -j focused-window)
focused_id=$(jq -r '.id' <<<"$focused_json")
focused_workspace_id=$(jq -r '.workspace_id' <<<"$focused_json")
focused_is_floating=$(jq -r '.is_floating' <<<"$focused_json")

workspaces_json=$(niri msg -j workspaces)
output=$(jq -r --argjson ws "$focused_workspace_id" '.[] | select(.id == $ws) | .output' <<<"$workspaces_json")

pip_id=$(jq -r --arg n "$workspace_name" '.[] | select(.name == $n) | .id' <<<"$workspaces_json")

if [ -z "$pip_id" ]; then
    # No "pip" workspace yet -- claim the trailing (always-empty) workspace
    # on this output and name it. Naming it makes niri spin up a fresh
    # trailing empty workspace to replace it, so the output is never left
    # without one.
    trailing_idx=$(jq -r --arg o "$output" '[.[] | select(.output == $o) | .idx] | max' <<<"$workspaces_json")
    niri msg action set-workspace-name --workspace "$trailing_idx" "$workspace_name"
    workspaces_json=$(niri msg -j workspaces)
    pip_id=$(jq -r --arg n "$workspace_name" '.[] | select(.name == $n) | .id' <<<"$workspaces_json")
fi

if [ "$focused_is_floating" != "true" ]; then
    niri msg action move-window-to-floating --id "$focused_id"
fi
if [ "$focused_workspace_id" != "$pip_id" ]; then
    niri msg action move-window-to-workspace "$workspace_name" --window-id "$focused_id"
fi

read -r ox oy ow oh <<<"$(niri msg -j outputs | jq -r --arg o "$output" '.[$o].logical | "\(.x) \(.y) \(.width) \(.height)"')"
half_w=$((ow / 2))
half_h=$(((oh - top_bar_px) / 2))

# Most recently opened 4 floating windows on the pip workspace, so a
# newly-sent window always claims a grid slot even if 4 were already there.
mapfile -t ids < <(niri msg -j windows | jq -r --argjson ws "$pip_id" \
    '[.[] | select(.workspace_id == $ws and .is_floating)] | sort_by(.id) | .[].id' | tail -n "$max")

positions=(
    "$ox $oy"
    "$((ox + half_w)) $oy"
    "$ox $((oy + half_h))"
    "$((ox + half_w)) $((oy + half_h))"
)

for i in "${!ids[@]}"; do
    id="${ids[$i]}"
    read -r px py <<<"${positions[$i]}"
    niri msg action set-window-width --id "$id" "$half_w"
    niri msg action set-window-height --id "$id" "$half_h"
    niri msg action move-floating-window --id "$id" -x "$px" -y "$py"
done
