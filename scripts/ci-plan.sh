#!/usr/bin/env bash
# Print the (package, system) CI jobs for a change as one JSON object:
# {"include":[{"package","system","os","cache"}]}
#
# A path selects a package only when it is packages/<name>/... and <name> is
# a flake package. workflow_dispatch builds exactly the named packages.
# A base of only zeros is a push with no ancestor, so the plan is empty.
# ciCache comes from passthru; a missing value means push.
# Import-from-derivation stays off: forester's opam solver belongs to the
# build, and that package keeps the default push.

set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"

die() {
  echo "ci-plan: $*" >&2
  exit 1
}

event=""
base=""
head="HEAD"
packages=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --event)
      [[ $# -ge 2 ]] || die "missing value for --event"
      event=$2
      shift 2
      ;;
    --base)
      [[ $# -ge 2 ]] || die "missing value for --base"
      base=$2
      shift 2
      ;;
    --head)
      [[ $# -ge 2 ]] || die "missing value for --head"
      head=$2
      shift 2
      ;;
    --packages)
      [[ $# -ge 2 ]] || die "missing value for --packages"
      packages=$2
      shift 2
      ;;
    -h | --help)
      echo "usage: scripts/ci-plan.sh [--event NAME] [--base REV] [--head REV] [--packages LIST]"
      exit 0
      ;;
    *)
      die "unknown argument: $1"
      ;;
  esac
done

runners_json='[
  {"system":"x86_64-linux","os":"ubuntu-latest"},
  {"system":"aarch64-linux","os":"ubuntu-24.04-arm"},
  {"system":"aarch64-darwin","os":"macos-latest"}
]'

names_json=$(
  nix eval --json .#packages --apply 'ps: builtins.mapAttrs (_: builtins.attrNames) ps'
)

known=()
while IFS= read -r name; do
  [[ -n "$name" ]] && known+=("$name")
done < <(
  jq -r --argjson runners "$runners_json" '
    [ $runners[].system as $s | (.[$s] // [])[] ] | unique | .[]
  ' <<<"$names_json"
)

is_known() {
  local name=$1 n
  for n in "${known[@]}"; do
    [[ "$n" == "$name" ]] && return 0
  done
  return 1
}

trim() {
  local s=$1
  s=${s#"${s%%[![:space:]]*}"}
  s=${s%"${s##*[![:space:]]}"}
  printf '%s' "$s"
}

selected_file=$(mktemp)
trap 'rm -f "$selected_file"' EXIT

add_selected() {
  local name=$1
  [[ "$name" =~ ^[A-Za-z0-9._+-]+$ ]] || die "invalid package name: $name"
  printf '%s\n' "$name" >>"$selected_file"
}

if [[ "$event" == "workflow_dispatch" ]]; then
  unknown=()
  IFS=',' read -ra parts <<<"$packages"
  for raw in "${parts[@]}"; do
    name=$(trim "$raw")
    [[ -n "$name" ]] || continue
    if is_known "$name"; then
      add_selected "$name"
    else
      unknown+=("$name")
    fi
  done
  if ((${#unknown[@]} > 0)); then
    joined=$(printf '%s\n' "${unknown[@]}" | sort -u | jq -R . | jq -sr 'join(", ")')
    die "unknown packages: $joined"
  fi
else
  # GitHub sets before to an all-zero SHA when the push has no ancestor.
  trimmed=$base
  while [[ "$trimmed" == 0* ]]; do trimmed=${trimmed#0}; done
  while [[ "$trimmed" == *0 ]]; do trimmed=${trimmed%0}; done
  if [[ -n "$trimmed" ]]; then
    diff_file=$(mktemp)
    git diff --name-only "${base}...${head}" >"$diff_file"
    while IFS= read -r path; do
      [[ "$path" =~ ^packages/([A-Za-z0-9._+-]+)/ ]] || continue
      name=${BASH_REMATCH[1]}
      is_known "$name" || continue
      add_selected "$name"
    done <"$diff_file"
    rm -f "$diff_file"
  fi
fi

if [[ -s "$selected_file" ]]; then
  sort -u "$selected_file" -o "$selected_file"
fi

cache_json='{}'
if [[ -s "$selected_file" ]]; then
  while IFS= read -r name; do
    system=$(
      jq -r --arg n "$name" --argjson runners "$runners_json" '
        first($runners[].system as $s | select((.[$s] // []) | index($n) != null) | $s) // empty
      ' <<<"$names_json"
    )
    [[ -n "$system" ]] || die "$name is not exposed on a CI runner"
    err_file=$(mktemp)
    if value=$(
      nix eval --option allow-import-from-derivation false --json \
        ".#packages.${system}.${name}" \
        --apply 'p: if p ? ciCache then p.ciCache else "push"' \
        2>"$err_file"
    ); then
      cache_json=$(jq -c --arg n "$name" --argjson v "$value" '. + {($n): $v}' <<<"$cache_json")
    elif grep -q "allow-import-from-derivation" "$err_file"; then
      echo "ci-plan: $name keeps cache push; its evaluation imports a derivation" >&2
      cache_json=$(jq -c --arg n "$name" '. + {($n): "push"}' <<<"$cache_json")
    else
      cat "$err_file" >&2
      rm -f "$err_file"
      die "failed to read ciCache for $name"
    fi
    rm -f "$err_file"
  done <"$selected_file"
fi

selected_json=$(jq -Rn '[inputs | select(length > 0)]' <"$selected_file")

jq -c -n \
  --argjson names "$names_json" \
  --argjson runners "$runners_json" \
  --argjson selected "$selected_json" \
  --argjson caches "$cache_json" \
  '{
    include: [
      $runners[] as $r
      | ($names[$r.system] // [])[] as $package
      | select($selected | index($package) != null)
      | {
          package: $package,
          system: $r.system,
          os: $r.os,
          cache: ($caches[$package] // "push")
        }
    ]
  }'
