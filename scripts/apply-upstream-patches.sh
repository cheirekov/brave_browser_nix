#!/usr/bin/env bash
set -euo pipefail

[[ $# == 1 ]] || { printf 'Usage: %s LEGACY_DRIVER_FIX\n' "$0" >&2; exit 2; }

# Run from the unpacked Chromium source root.
patch_root=$PWD/brave/patches
manifest=$patch_root/.repositories.cfg
if [[ ! -f $manifest ]]; then
  if [[ ! -f brave/script/apply-patches.py ]]; then
    printf 'Missing Brave patch repository manifest and legacy patch driver\n' >&2
    exit 1
  fi
  patch --batch --forward -p1 < "$1"
  exec python3 brave/script/apply-patches.py
fi

# Consume the same repository list as Brave's Node driver. The Nix source
# snapshot has no Git index to reset, so apply Git patches to the working tree.
export LC_ALL=C
shopt -s nullglob
declare -A repositories=()
while IFS= read -r line || [[ -n $line ]]; do
  entry=${line%%#*}
  entry=${entry#"${entry%%[![:space:]]*}"}
  entry=${entry%"${entry##*[![:space:]]}"}
  [[ -n $entry ]] || continue
  if [[ ! $entry =~ ^//([[:alnum:]_.-]+(/[[:alnum:]_.-]+)*)?$ ||
        $entry =~ (^|/)\.{1,2}(/|$) || ${repositories[$entry]+listed} ]]; then
    printf 'Invalid or duplicate Brave patch directory: %s\n' "$entry" >&2
    exit 1
  fi
  repositories[$entry]=1
  relative=${entry#//}
  destination=${relative:-.}
  patches=("$patch_root/$destination"/*.patch "$patch_root/$destination"/.*.patch)
  (("${#patches[@]}")) || continue
  for file in "${patches[@]}"; do
    if ! git -C "$destination" apply --ignore-space-change --ignore-whitespace --whitespace=nowarn "$file"; then
      printf 'Failed to apply Brave patch %s in %s\n' "$file" "$entry" >&2
      exit 1
    fi
  done
done < "$manifest"

if [[ ! ${repositories[//]+listed} ]]; then
  printf 'Brave patch directory manifest is missing the Chromium root (//)\n' >&2
  exit 1
fi
