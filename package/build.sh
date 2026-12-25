#!/usr/bin/env bash
# Builds unlocked packages of Stash and Stash Lite, then puts their ids in docs/packages.json for the install page.
# Usage: bash package/build.sh <major.minor.patch> <stash folder> <stash-lite folder>
# Needs a default Dev Hub. Normally run by the "Build installer" GitHub Action.
set -euo pipefail
shopt -s inherit_errexit
cd "$(dirname "$0")/.."
ROOT="$PWD"
VERSION="${1:?Version required, like 1.0.0}"
STASH_SRC="${2:?Stash folder required}"
LITE_SRC="${3:?Stash Lite folder required}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must look like 1.0.0" >&2; exit 1; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

run() { # runs sf with --json; prints the reason if it fails
  local out
  if ! out="$(sf "$@" --json)"; then
    jq -r '.message // .' <<<"$out" >&2 || printf '%s\n' "$out" >&2
    return 1
  fi
  printf '%s' "$out"
}

build() { # <package name> <source folder>; prints the 04t id
  local name="$1" dir="$WORK/src" list pkg made built id
  rm -rf "$dir"
  mkdir -p "$dir"
  cp -R "$2/force-app" "$2/sfdx-project.json" "$dir/"
  # Stash's sample profiles were made for a test site. The rest of .forceignore (Lite's label) must not apply here.
  rm -f "$dir"/force-app/main/default/customMetadata/Stash_Profile.Project_*
  cd "$dir"
  list="$(run package list)"
  pkg="$(jq -r --arg n "$name" '[.result[] | select(.Name==$n and .ContainerOptions=="Unlocked")][0].Id // empty' <<<"$list")"
  if [ -z "$pkg" ]; then
    made="$(run package create --name "$name" --package-type Unlocked --path force-app --no-namespace)"
    pkg="$(jq -r '.result.Id' <<<"$made")"
  fi
  jq --arg n "$name" --arg id "$pkg" --arg v "$VERSION" '
    .packageDirectories = [{path:"force-app", default:true, package:$n, versionName:("\($n) \($v)"), versionNumber:("\($v).NEXT")}]
    | .packageAliases = {($n): $id}' sfdx-project.json > project.tmp
  mv project.tmp sfdx-project.json
  echo "Building $name $VERSION..." >&2
  built="$(run package version create --package "$name" --installation-key-bypass --code-coverage --wait 90)"
  id="$(jq -r '.result.SubscriberPackageVersionId // empty' <<<"$built")"
  [[ "$id" =~ ^04t[A-Za-z0-9]+$ ]] || { echo "No package version id came back for $name:" >&2; printf '%s\n' "$built" >&2; return 1; }
  cd "$ROOT"
  printf '%s' "$id"
}

STASH_ID="$(build "Stash" "$(cd "$STASH_SRC" && pwd)")"
LITE_ID="$(build "Stash Lite" "$(cd "$LITE_SRC" && pwd)")"

# Released version numbers cannot be reused, so release only after both have built.
run package version promote --package "$STASH_ID" --no-prompt >/dev/null
run package version promote --package "$LITE_ID" --no-prompt >/dev/null

jq -n --arg s "$STASH_ID" --arg l "$LITE_ID" --arg v "$VERSION" '{release: {version:$v, stash:$s, lite:$l}}' > docs/packages.json
echo "Built Stash ($STASH_ID) and Stash Lite ($LITE_ID)"
