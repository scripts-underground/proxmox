#!/usr/bin/env bash
# Cold updates that replace a release in place. Members declare kept_root plus:
#   kept_paths      operator files the release also ships with other bytes
#   unshipped_paths operator files the release does not ship
#   replaced_paths  release files that must change with a successful update
# Provider HTTP and the service are modeled; selection and publication are real.
# shellcheck disable=SC2034,SC2154
source "$(dirname "${BASH_SOURCE[0]}")/release-outcomes.sh"

kept_state_manifest() (
  set -o pipefail
  tar --sort=name --format=gnu -cf - -C "$c$kept_root" -- "${kept_paths[@]}" "${unshipped_paths[@]}" | sha256sum
)

runtime_hooks_setup() {
  release_outcomes_setup
  local payload="$c/payloads/${release_components[0]}" path
  for path in "${kept_paths[@]}" "${unshipped_paths[@]}" "${replaced_paths[@]}"; do
    mkdir -p "$(dirname "$c$kept_root/$path")"
    printf 'installed %s\n' "$path" > "$c$kept_root/$path"
  done
  for path in "${kept_paths[@]}" "${replaced_paths[@]}"; do
    mkdir -p "$(dirname "$payload/$path")"
    printf 'release %s\n' "$path" > "$payload/$path"
  done
  for path in "${kept_paths[@]}"; do
    chmod 0600 "$c$kept_root/$path"
    command chown 12345:12346 "$c$kept_root/$path"
  done
  mkdir -p "$(dirname "$c$release_executable")"
  release_outcomes_write_executable "$c$release_executable" 'installed v1.0.0'
  release_outcomes_write_executable "$payload/${release_executable##*/}" "selected ${release_tags[0]}"
  release_outcomes_snapshot
  kept_state_manifest > "$c/kept-before"
}

# Source-built apps model only package managers and unit control. Every command is
# recorded with its directory; the release's own files must already be in place.
kept_state_build_model() {
  release_outcomes_model
  : > "$c/builds"
  : > "$c/unit-calls"
  apt() { :; }
  setup_nodejs() { :; }
  corepack() { kept_state_command corepack "$@"; }
  npm() { kept_state_command npm "$@"; }
  npx() { kept_state_command npx "$@"; }
  node() { kept_state_command node "$@"; }
  eval "$(declare -f systemctl | sed '1s/systemctl/kept_state_service/')"
  systemctl() {
    printf '%s\n' "$*" >> "$c/unit-calls"
    case "$*" in
      "stop $app" | "start $app") kept_state_service "$@" ;;
      "start "*" $app") kept_state_service start "$app" ;;
      daemon-reload | enable* | restart* | stop*) ;;
      *) return 65 ;;
    esac
  }
}
kept_state_command() {
  printf '%s|%s\n' "$PWD" "$*" >> "$c/builds"
  kept_state_build "$@"
}
kept_state_build() { :; }

release_outcomes_state_assert() {
  local status=0
  kept_state_manifest > "$c/kept-after" || status=$?
  check "$status" 0 "$app/$mode/$variant operator files remain readable"
  check "$(cat "$c/kept-after")" "$(cat "$c/kept-before")" "$app/$mode/$variant operator files keep bytes, modes, owners and times"
}

kept_state_replaced_assert() {
  local path
  for path in "${replaced_paths[@]}"; do
    check "$(cat "$c$kept_root/$path")" "release $path" "$app/$mode/$variant release file $path updated"
  done
}

runtime_hooks_assert() {
  release_outcomes_assert
  [[ "$expected" != 0 || "$variant" == no-update ]] || kept_state_replaced_assert
}
