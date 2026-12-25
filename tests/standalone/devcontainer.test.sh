#!/usr/bin/env bash
# Launcher admission against a recording docker, and preview ownership with real locks.
set -euo pipefail

ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/../..")
work=$(mktemp -d)
stop_preview() { [[ ! -f "$work/preview.pid" ]] || kill "$(cat "$work/preview.pid")" 2> /dev/null || true; }
trap 'stop_preview; rm -rf "$work"' EXIT
export work

check() {
  if [[ "$1" == "$2" ]]; then
    printf 'PASS %s\n' "$3"
  else
    printf 'FAIL %s expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    exit 1
  fi
}

mkdir -p "$work/bin" "$work/checkout one/.devcontainer"
checkout="$work/checkout one"
cp "$ROOT/.devcontainer/dev.sh" "$checkout/.devcontainer/dev.sh"
cat > "$work/bin/docker" << 'DOCKER'
#!/usr/bin/env bash
case "$1 $2" in
  'container ls')
    [[ "$DOCKER_CASE" != offline ]] || exit 1
    [[ ! -f "$work/container.json" ]] || echo id
    ;;
  'container inspect')
    [[ -f "$work/container.json" ]] || exit 1
    if [[ "$3" == -f ]]; then jq -r '.[0].State.Running' "$work/container.json"; else cat "$work/container.json"; fi
    ;;
  'image inspect') [[ "$DOCKER_CASE" != no-image ]] ;;
  *)
    printf '%q ' "$@" >> "$work/effects"
    printf '\n' >> "$work/effects"
    [[ "$1" != run ]] || container "$CHECKOUT" '17179869184 17179869184 512 8000000000' true
    ;;
esac
DOCKER
chmod +x "$work/bin/docker"

container() {
  jq -n --arg source "$1" --arg limits "$2" --argjson running "$3" '($limits | split(" ") | map(tonumber)) as $l | [{
    State: {Running: $running}, Mounts: [{Destination: "/workspaces/scripts-underground-proxmox", Source: $source}],
    HostConfig: {Memory: $l[0], MemorySwap: $l[1], PidsLimit: $l[2], NanoCpus: $l[3]}}]' > "$work/container.json"
}
export -f container
configuration() { jq "$1" "$ROOT/.devcontainer/devcontainer.json" > "$checkout/.devcontainer/devcontainer.json"; }
launch() {
  : > "$work/effects"
  status=0
  DOCKER_CASE=${1:-ok} CHECKOUT="$checkout" PATH="$work/bin:$PATH" "$checkout/.devcontainer/dev.sh" echo 'two words' < /dev/null > "$work/output" 2>&1 || status=$?
}
refused() {
  check "$([[ "$status" != 0 ]] && printf refused || printf accepted)" refused "$1"
  check "$(cat "$work/effects")" '' "$1 before docker does anything"
}
limits='17179869184 17179869184 512 8000000000'
command_line='exec -w /workspaces/scripts-underground-proxmox scripts-underground-dev echo two\ words '

configuration '.containerEnv.NOTE = "a b\nc"'
launch no-image
check "$status" 0 'a new container starts'
check "$(sed 's/ .*//' "$work/effects" | tr '\n' ' ')" 'build run exec ' 'build, run, then the command'
for argument in --memory=16g --memory-swap=16g --pids-limit=512 --cpus=8 -p4000:4000; do
  check "$(grep -c -- "^run .*$argument " "$work/effects")" 1 "docker run receives $argument"
done
note=$(printf '%q' $'-eNOTE=a b\nc')
check "$(grep -cF -- "$note" "$work/effects")" 1 'environment values keep spaces and newlines'
launch
check "$(cat "$work/effects")" "$command_line" 'a matching running container is reused'
container "$checkout" "$limits" false
launch
check "$(cat "$work/effects")" "$(printf 'start scripts-underground-dev \n%s' "$command_line")" 'a stopped matching container is started'
container "$work/checkout two" "$limits" true
launch
refused "another checkout's container"
container "$checkout" '0 0 0 0' true
launch
refused 'a container without limits'
launch offline
refused 'a docker failure'

rm "$work/container.json"
for change in '.runArgs -= ["--memory=16g"]' '.runArgs = []' 'del(.runArgs)' '.runArgs += ["--memory=0"]' '.runArgs += ["--memory-swap=-1"]' \
  '.runArgs += ["--pids-limit", "-1"]' '.runArgs += ["--cpus=lots"]'; do
  configuration "$change"
  launch
  refused "limits changed by $change"
done
printf '{ broken' > "$checkout/.devcontainer/devcontainer.json"
launch
refused 'malformed devcontainer.json'
configuration '.runArgs = ["--memory", "16384m", "--memory-swap", "16G", "--pids-limit", "512", "--cpus", "8.0"]'
launch
check "$status" 0 'separate flag values and other units are understood'

# The wrapper needs its fixed container paths; only those are redirected.
mkdir "$work/site"
: > "$work/site/_config.yml"
sed -e "s#/workspaces/scripts-underground-proxmox#$work/site#g" -e "s#/tmp/jekyll#$work/jekyll#g" -e 's#/bin/sh.real#/bin/sh#g' \
  "$ROOT/.devcontainer/sh-wrapper" > "$work/sh"
chmod +x "$work/sh"
printf '#!/bin/sh\nexit 7\n' > "$work/bin/curl"
cat > "$work/bin/tini" << 'TINI'
#!/usr/bin/env bash
printf 'start\n' >> "$work/previews"
[[ ! -f "$work/preview-fails" ]] || exit 1
echo $$ > "$work/preview.pid"
exec sleep 600
TINI
printf '#!/bin/sh\n' > "$work/bin/git"
chmod +x "$work/bin/"*
: > "$work/previews"
shell() { PATH="$work/bin:$PATH" "$work/sh" -c "$1"; }
started() { wc -l < "$work/previews"; }
wait_started() {
  for _ in {1..200}; do
    [[ "$(started)" -lt "$1" ]] || return 0
    sleep 0.05
  done
}
lock_free() { flock -n "$work/jekyll.lock" true; }

: > "$work/jekyll.lock"
: > "$work/preview-fails"
check "$(shell 'echo output')" output 'the wrapped shell runs its command and closes its output'
wait_started 1
check "$(started)" 1 'a leftover lock file does not stop the preview'
until lock_free; do sleep 0.05; done
rm "$work/preview-fails"
shell true
wait_started 2
check "$(started)" 2 'a failed preview is retried by the next shell'
for _ in {1..10}; do shell true & done
wait
check "$(lock_free && printf free || printf held)" held 'the running preview holds the lock'
check "$(started)" 2 'concurrent shells share one preview'
stop_preview
until lock_free; do sleep 0.05; done
shell true
wait_started 3
check "$(started)" 3 'a stopped preview is started again'
