#!/usr/bin/env bash
# The real setup_nodejs against an npm that, like the real one, refuses to replace a
# command another package owns. Each script's own yarn, pnpm and corepack steps run in
# order in one prefix, so its update follows its install.
set -euo pipefail

ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/../..")
work=$(mktemp -d)
export PREFIX="$work/prefix" HOME="$work/home" TMPDIR="$work" BUILD_LOG="$work/log"
mkdir "$HOME"
for library in core tools; do
  # shellcheck source=/dev/null
  source "$ROOT/misc/$library.func"
done
trap 'rm -rf "$work"' EXIT # after sourcing: core.func sets its own EXIT trap
PATH="$PREFIX/bin:$PATH"

check() {
  if [[ "$1" == "$2" ]]; then
    printf 'PASS %s\n' "$3"
  else
    printf 'FAIL %s expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    cat "$work/output" >&2
    exit 1
  fi
}

# Node.js itself is already installed; apt, its keys and the version cache are external.
# shellcheck disable=SC2034  # read by setup_nodejs
STD=''
msg_info() { printf 'info %s\n' "$*"; }
msg_ok() { printf 'ok %s\n' "$*"; }
msg_warn() { printf 'warn %s\n' "$*"; }
msg_error() { printf 'error %s\n' "$*"; }
is_tool_installed() { echo 24; }
download_gpg_key() { :; }
ensure_apt_working() { :; }
cache_installed_version() { :; }
apt-get() { :; }

# The commands in each package, as its registry metadata lists them.
package_bins() {
  case "$1" in
    corepack) echo 'corepack pnpm pnpx yarn yarnpkg' ;;
    yarn) echo 'yarn yarnpkg' ;;
    pnpm) echo 'pnpm pnpx' ;;
    npm) echo 'npm npx' ;;
    *) echo "${1##*/}" ;;
  esac
}
add_package() {
  local root="$PREFIX/modules/$1" bin
  mkdir -p "$root/dist"
  for bin in $(package_bins "$1"); do
    [[ -e "$root/dist/$bin.js" ]] || printf '#!/bin/sh\n' > "$root/dist/$bin.js"
    chmod +x "$root/dist/$bin.js"
  done
  jq -n --arg name "$1" --arg version "$2" --arg bins "$(package_bins "$1")" \
    '{name: $name, version: $version, bin: ($bins | split(" ") | map({(.): "dist/\(.).js"}) | add)}' > "$root/package.json"
}
export -f package_bins add_package

# Node.js 24 from NodeSource: npm and corepack are there, yarn and pnpm are not.
new_prefix() {
  rm -rf "$PREFIX"
  mkdir -p "$PREFIX/bin" "$PREFIX/modules/npm/dist" "$PREFIX/modules/corepack/dist"
  cat > "$PREFIX/modules/npm/dist/npm.js" << 'NPM'
#!/usr/bin/env bash
set -euo pipefail
case "$1 $2" in
  'root -g') echo "$PREFIX/modules" ;;
  'install -g')
    name=${3%@*} version=${3##*@}
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || version=99.0.0
    for bin in $(package_bins "$name"); do
      owner=$(readlink "$PREFIX/bin/$bin") || continue
      [[ "$owner" == "$PREFIX/modules/$name/"* ]] || {
        echo "npm error EEXIST: file already exists: $PREFIX/bin/$bin" >&2
        exit 1
      }
    done
    add_package "$name" "$version"
    for bin in $(package_bins "$name"); do
      ln -sfn "$PREFIX/modules/$name/dist/$bin.js" "$PREFIX/bin/$bin"
    done
    ;;
  *) exit 64 ;;
esac
NPM
  cat > "$PREFIX/modules/corepack/dist/corepack.js" << 'COREPACK'
#!/usr/bin/env bash
set -euo pipefail
for name in pnpm pnpx yarn yarnpkg; do
  rm -f "$PREFIX/bin/$name"
  [[ "$1" != enable ]] || ln -s "$PREFIX/modules/corepack/dist/$name.js" "$PREFIX/bin/$name"
done
COREPACK
  add_package npm 11.0.0
  add_package corepack 0.34.0
  ln -s "$PREFIX/modules/npm/dist/npm.js" "$PREFIX/bin/npm"
  ln -s "$PREFIX/modules/npm/dist/npx.js" "$PREFIX/bin/npx"
  ln -s "$PREFIX/modules/corepack/dist/corepack.js" "$PREFIX/bin/corepack"
}

steps_of() { grep -oE 'NODE_MODULE="[^"]*"|corepack (enable|disable)' "$1"; }
replay() {
  local step list
  new_prefix
  while IFS= read -r step; do
    case "$step" in
      'corepack '*) corepack "${step#corepack }" || return $? ;;
      *)
        list=${step#NODE_MODULE=\"} list=${list%\"}
        # A version the script looks up at run time stands in as an exact one.
        [[ "$list" != *@\$* ]] || list="${list%%@\$*}@10.1.0"
        NODE_VERSION=24 NODE_MODULE="$list" setup_nodejs || return $?
        ;;
    esac
  done
}
outcome() {
  if (replay) > "$work/output" 2>&1; then echo works; else echo fails; fi
}
owner() {
  local path
  path=$(readlink "$PREFIX/bin/$1") || path=none
  path=${path#"$PREFIX/modules/"}
  echo "${path%%/*}"
}

for pair in corepack,yarn corepack,pnpm yarn,corepack; do
  check "$(outcome <<< "NODE_MODULE=\"$pair\"")" fails "npm refuses the second owner in $pair"
done

count=0
for script in "$ROOT"/scripts/*/*.sh; do
  steps=$(steps_of "$script") || continue
  check "$(outcome <<< "$steps")" works "${script#"$ROOT/scripts/"} gets its package managers"
  count=$((count + 1))
done
check "$([[ "$count" -gt 0 ]] && echo found || echo none)" found 'scripts with package managers were replayed'

# The scripts that need corepack's own command, and the one that needs the real pnpm.
while read -r app command package; do
  check "$(outcome <<< "$(steps_of "$ROOT/scripts/lxc/$app.sh")")" works "$app install and update"
  check "$(owner "$command")" "$package" "$app runs $command from $package"
done << 'APPS'
hedgedoc yarn corepack
storyteller yarn corepack
manyfold yarn corepack
linkwarden yarn corepack
metube pnpm corepack
karakeep pnpm pnpm
APPS
