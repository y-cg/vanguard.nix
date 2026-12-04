#!/usr/bin/env bash
# Print the update jobs for the daily schedule or one named package.
# {"include":[{"package","mode"}]}
#
# mode is "script" when the package defines passthru.updateScript, and
# "unstable" when a named package does not (nix-update --version=unstable).
# The schedule includes only packages whose updateScript evaluates.
# Import-from-derivation stays off, so forester's opam solver is not run
# from the planner; that package stays off the schedule.

set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"

die() {
  echo "update-plan: $*" >&2
  exit 1
}

package=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --package)
      [[ $# -ge 2 ]] || die "missing value for --package"
      package=$2
      shift 2
      ;;
    -h | --help)
      echo "usage: scripts/update-plan.sh [--package NAME]"
      exit 0
      ;;
    *)
      die "unknown argument: $1"
      ;;
  esac
done

package=${package#"${package%%[![:space:]]*}"}
package=${package%"${package##*[![:space:]]}"}

names_json=$(
  nix eval --json .#packages.x86_64-linux --apply builtins.attrNames
)

# script | none | ifd
classify() {
  local name=$1 err_file value
  err_file=$(mktemp)
  if value=$(
    nix eval --option allow-import-from-derivation false --json \
      ".#packages.x86_64-linux.${name}" \
      --apply 'p: p ? updateScript' \
      2>"$err_file"
  ); then
    rm -f "$err_file"
    if [[ "$value" == "true" ]]; then
      printf 'script'
    else
      printf 'none'
    fi
    return 0
  fi
  if grep -q "allow-import-from-derivation" "$err_file"; then
    rm -f "$err_file"
    printf 'ifd'
    return 0
  fi
  cat "$err_file" >&2
  rm -f "$err_file"
  return 1
}

if [[ -n "$package" ]]; then
  [[ "$package" =~ ^[A-Za-z0-9._+-]+$ ]] || die "invalid package name: $package"
  if ! jq -e --arg n "$package" 'index($n) != null' >/dev/null <<<"$names_json"; then
    die "unknown package: $package"
  fi
  mode=$(classify "$package")
  case "$mode" in
    script)
      mode=script
      ;;
    none)
      mode=unstable
      ;;
    ifd)
      die "$package cannot be classified because its evaluation imports a derivation"
      ;;
    *)
      die "unexpected classification for $package: $mode"
      ;;
  esac
  jq -c -n --arg package "$package" --arg mode "$mode" \
    '{include: [{package: $package, mode: $mode}]}'
  exit 0
fi

rows='[]'
while IFS= read -r name; do
  [[ -n "$name" ]] || continue
  mode=$(classify "$name")
  case "$mode" in
    script)
      rows=$(jq -c --arg package "$name" '. + [{package: $package, mode: "script"}]' <<<"$rows")
      ;;
    none) ;;
    ifd)
      echo "update-plan: $name stays off the schedule; its evaluation imports a derivation" >&2
      ;;
    *)
      die "unexpected classification for $name: $mode"
      ;;
  esac
done < <(jq -r '.[]' <<<"$names_json")

count=$(jq 'length' <<<"$rows")
if [[ "$count" == "0" ]]; then
  die "no packages define an updateScript"
fi

jq -c -n --argjson include "$rows" '{include: ($include | sort_by(.package))}'
