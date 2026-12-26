#!/usr/bin/env bash
# .devcontainer/dev.sh — run a command inside the devcontainer, starting
# the container first if it isn't running. Builds the image on first run.
# Reads docker-run args from .devcontainer/devcontainer.json.
#
# Usage: dev.sh <cmd> [args...]
#
# Examples:
#   .devcontainer/dev.sh ruby tools/regen-scripts-json.rb
#   .devcontainer/dev.sh bundle exec jekyll build
#   .devcontainer/dev.sh go run ./tools/ast/.
#   .devcontainer/dev.sh bash
set -euo pipefail

IMAGE=scripts-underground-dev:local
CONTAINER=scripts-underground-dev
WORKSPACE=/workspaces/scripts-underground-proxmox
REPO_ROOT="$(cd -P "$(dirname "$0")/.." && pwd -P)"
DEVCONTAINER_JSON="$REPO_ROOT/.devcontainer/devcontainer.json"

fail() {
  printf 'dev.sh: %s\n' "$*" >&2
  exit 1
}

# The four limits as docker reports them: bytes, bytes, processes, nano-CPUs.
# An unlimited container here once took the whole machine down, so a missing,
# zero, negative or unreadable limit is an error and never a default.
read_limits() {
  jq -er '
    def flag($name): .runArgs as $args | [range($args | length) as $i |
      if $args[$i] == $name then $args[$i + 1]
      elif ($args[$i] | startswith($name + "=")) then $args[$i][($name | length) + 1:]
      else empty end] | last // error($name + " is missing from runArgs");
    def positive($name): if . > 0 then . else error($name + " must be positive") end;
    def number($name): (tonumber? // error($name + " is not a number")) | positive($name);
    def bytes($name): (capture("^(?<n>[0-9]+)(?<unit>[bkmg]?)$"; "i") // error($name + " is not a size")) |
      (.n | tonumber) * {"": 1, b: 1, k: 1024, m: 1048576, g: 1073741824}[.unit | ascii_downcase] | positive($name);
    [(flag("--memory") | bytes("--memory")), (flag("--memory-swap") | bytes("--memory-swap")),
     (flag("--pids-limit") | number("--pids-limit")), (flag("--cpus") | number("--cpus") * 1000000000 | round)]
    | map(tostring) | join(" ")
  ' "$DEVCONTAINER_JSON"
}

# NUL-separated docker-run arguments, so values may contain any other byte.
read_run_args() {
  jq -j '
    ((.runArgs // [])
      + [(.forwardPorts // [])[] | "-p\(.):\(.)"]
      + [(.containerEnv // {}) | to_entries[] | "-e\(.key)=\(.value)"])
    | .[] + "\u0000"
  ' "$DEVCONTAINER_JSON"
}

# A container with our name may belong to another checkout or predate the limits.
# Never run a command in it, and never stop or remove it on the user's behalf.
check_container() {
  local expected_limits=$1 details source limits
  details=$(docker container inspect "$CONTAINER") || fail "cannot inspect container $CONTAINER"
  source=$(jq -r --arg target "$WORKSPACE" '[.[0].Mounts[] | select(.Destination == $target) | .Source] | first // ""' <<< "$details") ||
    fail "cannot read the mounts of container $CONTAINER"
  limits=$(jq -r '.[0].HostConfig | [.Memory, .MemorySwap, .PidsLimit, .NanoCpus] | map(. // 0 | tostring) | join(" ")' <<< "$details") ||
    fail "cannot read the limits of container $CONTAINER"
  [[ "$source" == "$REPO_ROOT" ]] ||
    fail "container $CONTAINER belongs to ${source:-another project}, not $REPO_ROOT. Remove it first: docker rm -f $CONTAINER"
  [[ "$limits" == "$expected_limits" ]] ||
    fail "container $CONTAINER has limits <$limits>, devcontainer.json wants <$expected_limits>. Recreate it: docker rm -f $CONTAINER"
}

main() {
  if [ $# -eq 0 ]; then
    echo "Usage: $(basename "$0") <cmd> [args...]" >&2
    exit 1
  fi

  # Read and check the configuration before docker does anything.
  local limits args_file existing running
  local -a run_args=() exec_flags=()
  command -v jq > /dev/null || fail "jq is required"
  limits=$(read_limits) || fail "invalid resource limits in $DEVCONTAINER_JSON"
  args_file=$(mktemp)
  if ! read_run_args > "$args_file"; then
    rm -f -- "$args_file"
    fail "cannot read $DEVCONTAINER_JSON"
  fi
  mapfile -d '' -t run_args < "$args_file"
  rm -f -- "$args_file"

  # List by exact name: unlike a failed inspect, a failed list is not "absent".
  existing=$(docker container ls --all --quiet --filter "name=^/?$CONTAINER\$") || fail "docker is unavailable"
  if [[ -z "$existing" ]]; then
    if ! docker image inspect "$IMAGE" > /dev/null 2>&1; then
      echo "Building $IMAGE (first run only)..." >&2
      docker build -t "$IMAGE" "$REPO_ROOT/.devcontainer" >&2
    fi
    docker run -d \
      --name "$CONTAINER" \
      "${run_args[@]}" \
      -v "$REPO_ROOT:$WORKSPACE" \
      -w "$WORKSPACE" \
      "$IMAGE" > /dev/null
  fi
  check_container "$limits"
  running=$(docker container inspect -f '{{.State.Running}}' "$CONTAINER") || fail "cannot inspect container $CONTAINER"
  [[ "$running" == true ]] || docker start "$CONTAINER" > /dev/null

  # tty detection so interactive commands (bash, etc.) work naturally
  [ -t 0 ] && exec_flags+=(-it)
  exec docker exec "${exec_flags[@]}" -w "$WORKSPACE" "$CONTAINER" "$@"
}

main "$@"
