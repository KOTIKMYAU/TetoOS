#!/bin/sh
set -eu

image=${1:?usage: lock-palette.sh IMAGE}
config_dir=${XDG_CONFIG_HOME:-"$HOME/.config"}/hypr
output="$config_dir/lock-colors.conf"
tmp=$(mktemp "$config_dir/.lock-colors.XXXXXX")
trap 'rm -f -- "$tmp"' EXIT

palette=$(matugen --dry-run --mode dark --prefer saturation --fallback-color '#ffa2cd' --json hex image "$image")
printf '%s\n' "$palette" | jq -er '
    .colors as $colors
    | {
        backdrop: "surface",
        panel: "surface_container",
        header: "secondary_container",
        field: "surface_container_lowest",
        line: "outline_variant",
        accent: "primary",
        text: "on_surface",
        muted: "on_surface_variant",
        error: "error"
    }
    | to_entries[]
    | .key as $name
    | $colors[.value].dark.color
    | if type == "string" and test("^#[a-fA-F0-9]{6}$")
      then "$lock_" + $name + " = rgb(" + .[1:] + ")"
      else error("invalid color: " + $name)
      end
' > "$tmp"
mv -- "$tmp" "$output"
