#!/usr/bin/env bash
# Actual GitLab request/selection/check/deploy helpers and native file/package
# consumers; only HTTP, DNS, dependency installation and package effects are models.
set -euo pipefail
python3 -B "$(dirname -- "${BASH_SOURCE[0]}")/lib/entrypoint.py" gitlab-release-selection "$@" || exit $?
[[ "${SU_TEST_GUARD_ONLY:-0}" != 1 ]] || exit 0
systemd-detect-virt --vm --quiet || exit 65
: "${TMPDIR:?disk TMPDIR required}"
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 65 ;; esac
ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
work=$(mktemp -d "$TMPDIR/gitlab-release-selection.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
source "$ROOT/misc/tools.func"
mkdir -p "$work/home" "$work/tmp"
export HOME="$work/home" TMPDIR="$work/tmp" STD=''
failures=0 checks=0 scenario=normal jq_failure=0 dependency_failure=0 dns_failure=0
PAGE1='[]' PAGE2='[]' OLDER='[]' PIN='{"tag_name":"v2.1","assets":{"links":[]}}'
HTTP_CODE=200 CURL_STATUS=0 GITLAB_TOKEN='fixture-private-token-never-print'
UPDATE_FORCE=0 APP='' NSAPP='' APP_SLUG='' var_appversion=''
FORCE_DEPLOY=0 CLEAN_INSTALL=1 download_failure=0 older_failure=0

# Native metadata and unpacked payload are consumed without installing into the
# guest's package database. This package deliberately contains no service units.
mkdir -p "$work/package/DEBIAN" "$work/package/usr/share/gl-selection" "$work/archive/source"
printf 'Package: su-gl-selection\nVersion: 2.1\nArchitecture: amd64\nMaintainer: Fixture <fixture@example.invalid>\nDescription: GitLab identity fixture\n' > "$work/package/DEBIAN/control"
printf 'native-binary\n' > "$work/package/usr/share/gl-selection/payload"
find "$work/package" -type d -exec chmod 755 {} +
chmod 644 "$work/package/DEBIAN/control" "$work/package/usr/share/gl-selection/payload"
dpkg-deb --build "$work/package" "$work/payload.deb" > "$work/package-build.log"

check() {
  checks=$((checks + 1))
  if [[ "$1" == "$2" ]]; then printf 'PASS %s\n' "$3"; else
    printf 'FAIL %s: expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    failures=$((failures + 1))
  fi
}
msg_info() { :; }
msg_ok() { printf '%s\n' "$*" >> "$work/messages"; }
msg_warn() { printf '%s\n' "$*" >&2; }
msg_error() { printf '%s\n' "$*" >&2; }
ensure_dependencies() {
  printf 'dependency output must stay off JSON stdout\n'
  return "$dependency_failure"
}
getent() { return "$dns_failure"; }
sleep() { :; }
jq() {
  [[ "$jq_failure" == 0 ]] || return "$jq_failure"
  if [[ "$scenario" == older-producer && "$*" == *'expected one release'* ]] && grep -q per_page=15 "$work/requests"; then return 47; fi
  command jq "$@"
}
release() { command jq -cn --arg tag "$1" '{tag_name:$tag,assets:{links:[]}}'; }
asset_release() {
  command jq -cn --arg tag "$1" --arg url "$2" '{tag_name:$tag,assets:{links:[{direct_asset_url:$url,url:"https://wrong.invalid/unused"}]}}'
}
dpkg() {
  [[ "$*" == --print-architecture ]] || return 86
  printf 'amd64\n'
}
dpkg-query() { :; }
systemctl() { return 86; }
apt() {
  printf '%s\n' "$*" >> "$work/package-effects"
  dpkg-deb --fsys-tarfile "${!#}" | tar -xOf - ./usr/share/gl-selection/payload > "$work/package-consumer"
}
reset() {
  scenario=normal jq_failure=0 dependency_failure=0 dns_failure=0
  PAGE1='[]' PAGE2='[]' OLDER='[]' PIN=$(release v2.1)
  HTTP_CODE=200 CURL_STATUS=0 UPDATE_FORCE=0 FORCE_DEPLOY=0
  download_failure=0 older_failure=0
  APP='' NSAPP='' APP_SLUG='' var_appversion=''
  rm -rf -- "$work/live" "$HOME/.probe"
  mkdir -p "$work/live"
  printf 'old-payload\n' > "$work/live/origin"
  printf 'old-payload\n' > "$work/live/probe"
  printf 'old-marker\n' > "$HOME/.probe"
  : > "$work/requests"
  : > "$work/messages"
  : > "$work/downloads"
  : > "$work/package-effects"
  : > "$work/package-consumer"
  printf 'stale metadata\n' > "$work/selected"
}

curl() {
  local out='' url='' private=no redirects=no body code="$HTTP_CODE" transport="$CURL_STATUS"
  while (($#)); do
    case "$1" in
      -o)
        out="$2"
        shift
        ;;
      -H)
        [[ "$2" != PRIVATE-TOKEN:* ]] || private=yes
        shift
        ;;
      -L | --location | *sSL*) redirects=yes ;;
      https:*) url="$1" ;;
    esac
    shift
  done
  printf '%s|%s|%s|%s\n' "$url" "$out" "$private" "$redirects" >> "$work/requests"
  if [[ "$url" != https://gitlab.com/api/v4/* && "$url" != https://assets.invalid/api/* ]]; then
    printf '%s\n' "$url" >> "$work/downloads"
    [[ "$download_failure" == 0 ]] || {
      printf partial > "$out"
      return "$download_failure"
    }
    case "${url%%[?#]*}" in
      *.tar.gz)
        printf '%s\n' "$url" > "$work/archive/source/origin"
        tar -czf "$out" -C "$work/archive" source
        ;;
      *.deb) command cp -- "$work/payload.deb" "$out" ;;
      *) printf '%s\n' "$url" > "$out" ;;
    esac
    return 0
  fi
  case "$url" in
    *releases\?per_page=15*)
      body="$OLDER"
      transport="$older_failure"
      ;;
    *releases\?*page=2*) body="$PAGE2" ;;
    *releases\?*) body="$PAGE1" ;;
    *) body="$PIN" ;;
  esac
  if [[ "$scenario" == older-auth && "$url" == *releases\?per_page=15* ]]; then code=401; fi
  if [[ "$scenario" == numeric-forward && "$url" == */releases/2.1 ||
    "$scenario" == numeric-reverse && "$url" == */releases/v2.1 ]]; then
    code=404 body='{"message":"Not Found"}'
  fi
  if [[ "$scenario" == concurrent ]]; then
    printf '%s\n' "$out" >&"$sync_fd"
    if [[ "$url" == *owner%2Fone/* ]]; then
      IFS= read -rt 20 -u "$gate_one_fd" _ || return 124
      body='[{"tag_name":"version/one"}]'
    else
      IFS= read -rt 20 -u "$gate_two_fd" _ || return 124
      body='[{"tag_name":"version/two"}]'
    fi
  fi
  printf '%s' "$body" > "$out"
  printf '%s' "$code"
  return "$transport"
}

# Only stdin needs a real terminal to exercise the provider's actual prompt
# boundary. The cold child sources the real helpers and copies transport state.
deploy_tty() {
  local mode="$1" request="$2" pattern="$3" prefix="$4" answer="${5:-n}"
  {
    printf 'set -euo pipefail\nsource %q\n' "$ROOT/misc/tools.func"
    declare -f curl ensure_dependencies getent jq msg_info msg_ok msg_warn msg_error dpkg dpkg-query systemctl apt
    declare -p work scenario PAGE1 PAGE2 OLDER PIN HTTP_CODE CURL_STATUS GITLAB_TOKEN \
      jq_failure dependency_failure dns_failure download_failure older_failure \
      APP NSAPP APP_SLUG var_appversion FORCE_DEPLOY CLEAN_INSTALL
    printf 'export HOME=%q TMPDIR=%q STD=%q\n' "$HOME" "$TMPDIR" "$STD"
    printf '[[ -t 0 ]] || exit 86\nterminal_status=0\n'
    printf 'fetch_and_deploy_gl_release probe owner/probe %q %q %q %q %q || terminal_status=$?\n' \
      "$mode" "$request" "$work/live" "$pattern" "$prefix"
    printf 'printf "%%s\\n" "$terminal_status" > %q\n' "$work/tty-status"
  } > "$work/tty-driver"
  python3 - "$work/tty-driver" "$work/tty-output" "$answer" << 'PY'
import os, pty, subprocess, sys
master, slave = pty.openpty()
try:
    os.write(master, (sys.argv[3] + '\n').encode())
    with open(sys.argv[2], 'wb') as output:
        result = subprocess.run(['bash', sys.argv[1]], stdin=slave, stdout=output,
                                stderr=subprocess.STDOUT, timeout=30)
    if result.returncode:
        raise SystemExit(result.returncode)
finally:
    os.close(slave)
    os.close(master)
PY
  status=$(cat "$work/tty-status")
}

deploy() {
  status=0
  fetch_and_deploy_gl_release "${5:-probe}" owner/probe "$1" "$2" "$work/live" "$3" "$4" \
    > "$work/stdout" 2> "$work/stderr" < /dev/null || status=$?
}

retained() {
  check "$(cat "$HOME/.probe")/$(cat "$work/live/origin")/$(cat "$work/live/probe")/$(cat "$work/package-effects")" \
    'old-marker/old-payload/old-payload/' "$1 retains previous marker/payload without package effects"
}

select_release() {
  status=0
  _gl_release_json "${3:-owner/probe}" "$1" "$2" "$work/selected" > "$work/stdout" 2> "$work/stderr" || status=$?
}
request_cases() {
  local malformed code status http
  reset
  _gitlab_release_request https://gitlab.com/api/v4/projects/owner%2Fprobe/releases/v2.1 "$work/selected" http
  check "$http/$(jq -r .tag_name "$work/selected")" '200/v2.1' 'completed request returns checked object and caller-owned HTTP status'
  check "$(cut -d'|' -f3-4 "$work/requests")" 'yes|no' 'private token stays on API origin without redirect forwarding'
  : > "$work/requests"
  _gitlab_release_request https://assets.invalid/api/v4/releases/v2.1 "$work/selected" http
  check "$(cut -d'|' -f3-4 "$work/requests")" 'no|no' 'other origins do not receive private GitLab authentication'
  PAGE1='[{"tag_name":"version/4.2","assets":{"links":[{"direct_asset_url":"direct","url":"fallback"},{"url":"other"}]}}]'
  _gitlab_release_request 'https://gitlab.com/api/v4/projects/o/releases?page=1' "$work/selected" http
  check "$(jq -r '.[0].tag_name' "$work/selected")" version/4.2 'request accepts checked release array and preferred/fallback link fields'
  for malformed in 'not-json' '' '{}' '[] []' '{"tag_name":""}' '{"tag_name":7}' \
    '[{"tag_name":"ok"},null]' '{"tag_name":"ok","assets":[]}' \
    '{"tag_name":"ok","assets":{"links":null}}' \
    '{"tag_name":"ok","assets":{"links":[{"url":7}]}}' \
    '{"tag_name":"ok","assets":{"links":[{"direct_asset_url":7,"url":"fallback"}]}}'; do
    PIN="$malformed" status=0
    _gitlab_release_request https://gitlab.com/api/v4/projects/o/releases/pin "$work/selected" http 2> "$work/stderr" || status=$?
    check "$status/$http/$(cat "$work/selected")" '22/200/' 'malformed/error release data clears output, never partial selection'
  done
  PIN=$(release v2.1) CURL_STATUS=18 status=0
  _gitlab_release_request https://gitlab.com/api/v4/projects/o/releases/pin "$work/selected" http 2> "$work/stderr" || status=$?
  check "$status/$http/$(cat "$work/selected")" '18/200/' 'partial curl failure wins over HTTP200 and plausible complete JSON'
  CURL_STATUS=1 status=0
  _gitlab_release_request https://gitlab.com/api/v4/projects/o/releases/pin "$work/selected" http 2> "$work/stderr" || status=$?
  check "$status/$http/$(cat "$work/selected")" '22/200/' 'transport status1 cannot masquerade as checker no-update'
  CURL_STATUS=0
  for code in 401 403 404 429 500; do
    HTTP_CODE="$code" status=0
    _gitlab_release_request https://gitlab.com/api/v4/projects/o/releases/pin "$work/selected" http 2> "$work/stderr" || status=$?
    check "$status/$http/$(cat "$work/selected")" "22/$code/" "HTTP$code remains an error with named HTTP status"
  done
  check "$(grep -c "$GITLAB_TOKEN" "$work/stderr" || true)" 0 'request diagnostics never expose token value'
}

selection_cases() {
  local prefix pin returned expected
  reset
  PAGE1='[{"tag_name":"web-v3.0.0"},{"tag_name":"web-v2.9.0"},{"tag_name":"web-v2.10.0"}]'
  select_release latest web-v2.
  check "$status/$(jq -r .tag_name "$work/selected")" '0/web-v2.9.0' 'Storyteller line uses released_at API order, never version sort'
  check "$(cat "$work/stdout")" '' 'dependency output cannot contaminate selected JSON'
  check "$(cut -d'|' -f1 "$work/requests")" 'https://gitlab.com/api/v4/projects/owner%2Fprobe/releases?per_page=100&page=1&order_by=released_at&sort=desc' 'project path encoded and latest page explicitly ordered'
  select_release latest ''
  check "$(jq -r .tag_name "$work/selected")" web-v3.0.0 'empty prefix selects first release without invented prerelease filtering'
  PAGE2='not-json'
  PAGE1=$(command jq -cn '[{tag_name:"web-v2.9.0"}] + [range(0;99)|{tag_name:("unrelated/"+tostring)}]')
  : > "$work/requests"
  select_release latest web-v2.
  check "$status/$(jq -r .tag_name "$work/selected")/$(wc -l < "$work/requests")" '0/web-v2.9.0/1' 'valid first match does not require enumeration of older pages'
  PAGE1=$(command jq -cn '[range(0;100)|{tag_name:("unrelated/"+tostring)}]')
  PAGE2='[{"tag_name":"web-v2.8.0"}]'
  : > "$work/requests"
  select_release latest web-v2.
  check "$status/$(jq -r .tag_name "$work/selected")/$(wc -l < "$work/requests")" '0/web-v2.8.0/2' 'prefix reaches matching line on second checked page'
  PAGE2="$PAGE1"
  select_release latest web-v2.
  check "$status/$(cat "$work/selected")" '22/' 'repeated nonprogress page fails without partial output or numeric cap'
  PAGE2='[]'
  select_release latest web-v2.
  check "$status/$(cat "$work/selected")" '250/' 'genuine list exhaustion is absence, never another line'
  PAGE2='[{"tag_name":7}]'
  select_release latest web-v2.
  check "$status/$(cat "$work/selected")" '22/' 'later malformed page is not exhaustion'
  for prefix in 'web-v2.[x]*?' 'version/'; do
    PAGE1=$(command jq -cn --arg tag "${prefix}chosen" '[{tag_name:"wrong"},{tag_name:$tag}]')
    select_release latest "$prefix"
    check "$status/$(jq -r .tag_name "$work/selected")" "0/${prefix}chosen" 'prefix metacharacters and slash are literal startswith bytes'
  done
  reset
  PIN=$(release 'version/4.2%#?')
  select_release 'version/4.2%#?' unrelated 'group/sub project'
  check "$status/$(jq -r .tag_name "$work/selected")" '0/version/4.2%#?' 'explicit raw word/slash pin wins over prefix'
  check "$(cut -d'|' -f1 "$work/requests")" 'https://gitlab.com/api/v4/projects/group%2Fsub%20project/releases/version%2F4.2%25%23%3F' 'project and raw tag delimiters use jq URI encoding'
  for scenario in numeric-forward numeric-reverse; do
    if [[ "$scenario" == numeric-forward ]]; then pin=2.1 returned=v2.1; else pin=v2.1 returned=2.1; fi
    PIN=$(release "$returned")
    : > "$work/requests"
    select_release "$pin" ''
    check "$status/$(jq -r .tag_name "$work/selected")/$(wc -l < "$work/requests")" "0/$returned/2" "$scenario permits only numeric-v alternate after404"
  done
  scenario=normal PIN=$(release ersion/4.2)
  select_release version/4.2 ''
  check "$status/$(cat "$work/selected")" '250/' 'word-tag returned identity mismatch never strips leading v'
  for expected in 401 404; do
    HTTP_CODE="$expected"
    : > "$work/requests"
    select_release version/4.2 ''
    check "$status/$(cat "$work/selected")/$(wc -l < "$work/requests")" '22//1' 'word pin auth/not-found never falls back to release list'
  done
  reset
  CURL_STATUS=18
  select_release 2.1 ''
  check "$status/$(cat "$work/selected")/$(wc -l < "$work/requests")" '18//1' 'numeric pin curl failure cannot trigger spelling or latest fallback'
  reset
  jq_failure=47
  select_release latest ''
  check "$status/$(cat "$work/selected")/$(cat "$work/requests")" '47//' 'URI producer failure is exact, with empty output and no request'
  reset
  dependency_failure=48
  select_release latest ''
  check "$status/$(cat "$work/selected")/$(cat "$work/requests")" '100//' 'dependency failure clears stale output before metadata effects'
  reset
  dns_failure=1
  select_release latest ''
  check "$status/$(cat "$work/selected")/$(cat "$work/requests")" '6//' 'shared DNS failure is not no-update or absence'
  reset
  PAGE1='[]'
  select_release latest ''
  check "$status/$(cat "$work/selected")" '250/' 'empty successful release list returns absence250'
}

checker_cases() {
  local status raw
  reset
  PAGE1='[{"tag_name":"web-v3.0"},{"tag_name":"web-v2.4"}]'
  printf 'web-v2.4\n' > "$HOME/.probe"
  CHECK_UPDATE_RELEASE=stale status=0
  check_for_gl_release probe owner/probe latest '' web-v2. > "$work/stdout" 2> "$work/stderr" || status=$?
  check "$status/$CHECK_UPDATE_RELEASE/$(cat "$HOME/.probe")" '1//web-v2.4' 'checker same selected line returns only no-update1 and clears stale tag'
  UPDATE_FORCE=1 status=0
  check_for_gl_release probe owner/probe latest '' web-v2. > "$work/stdout" 2> "$work/stderr" || status=$?
  check "$status/$CHECK_UPDATE_RELEASE" '0/web-v2.4' 'FORCE reselects same raw tag without changing marker'
  UPDATE_FORCE=0
  APP=probe var_appversion=v2.1 PIN=$(release v2.1)
  check_for_gl_release probe owner/probe latest held web-v2. > "$work/stdout" 2> "$work/stderr" || true
  check "$CHECK_UPDATE_RELEASE" v2.1 'main-app ambient pin is authoritative over latest prefix'
  printf 'v2.1\n' > "$HOME/.probe"
  CHECK_UPDATE_RELEASE=stale status=0
  check_for_gl_release probe owner/probe latest held web-v2. > "$work/stdout" 2> "$work/stderr" || status=$?
  check "$status/$CHECK_UPDATE_RELEASE" '1/' 'numeric-v own-marker compatibility returns no update for explicit pin'
  check "$(grep -c 'held' "$work/messages")" 1 'checker retains explicit pin reason'
  status=0
  check_for_gl_release prerequisite owner/probe latest '' web-v2. > "$work/stdout" 2> "$work/stderr" || status=$?
  check "$status/$CHECK_UPDATE_RELEASE" '0/web-v2.4' 'independent prerequisite does not inherit ambient app pin'
  HTTP_CODE=401 CHECK_UPDATE_RELEASE=stale status=0
  check_for_gl_release probe owner/probe latest '' web-v2. > "$work/stdout" 2> "$work/stderr" || status=$?
  check "$status/$CHECK_UPDATE_RELEASE/$(cat "$HOME/.probe")" '22//v2.1' 'checker auth failure is not no-update and preserves marker'
  reset
  PAGE1='[{"tag_name":"version/4.2"}]'
  raw=$(get_latest_gitlab_release owner/probe false 2> "$work/stderr")
  check "$raw" version/4.2 'latest adapter preserves raw word tag'
  PAGE1='[{"tag_name":"v2.1"}]'
  raw=$(get_latest_gitlab_release owner/probe 2> "$work/stderr")
  check "$raw" 2.1 'latest adapter retains numeric-v strip default'
}

asset_helper_cases() {
  local json output status malformed
  reset
  json='{"tag_name":"word/tag","assets":{"links":[{"direct_asset_url":"https://fixture.invalid/probe file.bin?signature=literal#x","url":"wrong"},{"url":"https://fixture.invalid/other.bin"}]}}'
  output=$(_gl_asset_urls "$json")
  check "$output" $'https://fixture.invalid/probe file.bin?signature=literal#x\nhttps://fixture.invalid/other.bin' 'ordinary-scope URL helper prefers direct URL and preserves whitespace records'
  output=$(_gl_asset_select "$json" 'probe *.bin')
  check "$output" 'https://fixture.invalid/probe file.bin?signature=literal#x' 'glob selection uses literal records and path basename without signature'
  output=$(_gl_asset_select "$json" '*.bin')
  check "$output" 'https://fixture.invalid/probe file.bin?signature=literal#x' 'nonbinary selection retains API first matching asset rather than binary ambiguity semantics'
  status=0 output=''
  output=$(_gl_asset_select "$json" 'missing*') || status=$?
  check "$status/$output" '250/' 'glob miss is genuine absence without relaxed pattern'
  status=0
  _gl_asset_select "$json" '' > "$work/stdout" || status=$?
  check "$status" 65 'empty nonbinary glob refuses explicitly'
  for json in '{"tag_name":"ok"}' '{"tag_name":"ok","assets":{}}' "$(release ok)"; do
    output=$(_gl_asset_urls "$json")
    check "$output" '' 'optional missing/empty asset links are an empty inventory'
  done
  for malformed in 'not-json' '[]' '{"tag_name":"ok","assets":{"links":null}}' \
    '{"tag_name":"ok","assets":{"links":[{"url":"good"},{"url":7}]}}' \
    '{"tag_name":"ok","assets":{"links":[{"url":"good"},{"url":"bad\nname"}]}}' \
    '{"tag_name":"ok","assets":{"links":[{"url":""}]}}'; do
    status=0 output=''
    output=$(_gl_asset_urls "$malformed" 2> "$work/stderr") || status=$?
    check "$status/$output" '22/' 'URL helper validates the completed producer before emitting any record'
  done
  jq_failure=47 status=0 output=''
  output=$(_gl_asset_select "$json" '*' 2> "$work/stderr") || status=$?
  check "$status/$output" '47/' 'asset selector propagates the URL producer failure'
}

deployment_cases() {
  local expected pin returned prefix mode request scenario_name wrong old selected pattern expected_status
  reset
  PAGE1='[{"tag_name":"web-v3.0"},{"tag_name":"web-v2.9"}]'
  expected='https://gitlab.com/owner/probe/-/archive/web-v2.9/probe-web-v2.9.tar.gz'
  deploy tarball latest '' web-v2.
  check "$status/$(cat "$work/downloads")/$(cat "$work/live/origin")/$(cat "$HOME/.probe")" \
    "0/$expected/$expected/web-v2.9" 'latest other-line before Storyteller v2 deploys only selected archive and marker'
  : > "$work/downloads"
  deploy tarball latest '' web-v2.
  check "$status/$(cat "$work/downloads")" '0/' 'deployer own selected marker remains a no-op'
  FORCE_DEPLOY=1
  deploy tarball latest '' web-v2.
  check "$status/$(cat "$work/downloads")/$(cat "$HOME/.probe")" "0/$expected/web-v2.9" 'FORCE re-downloads the same selected raw release'
  reset
  printf 'v2.1\n' > "$HOME/.probe"
  deploy tarball v2.1 '' ''
  check "$status/$(cat "$work/downloads")/$(cat "$HOME/.probe")" '0//v2.1' 'deployer numeric-v own-marker compatibility remains a no-op'
  reset
  PAGE1=$(command jq -cn '[range(0;100)|{tag_name:("web-v3."+tostring)}]')
  PAGE2='[{"tag_name":"web-v2.8"}]'
  deploy source latest '' web-v2.
  check "$status/$(cat "$work/live/origin")/$(cat "$HOME/.probe")" \
    '0/https://gitlab.com/owner/probe/-/archive/web-v2.8/probe-web-v2.8.tar.gz/web-v2.8' 'page2 selected raw release reaches source consumer and marker'
  for prefix in 'web-v2.[x]*?' 'version/'; do
    reset
    PAGE1=$(command jq -cn --arg tag "${prefix}chosen" '[{tag_name:"wrong"},{tag_name:$tag}]')
    deploy tarball latest '' "$prefix"
    expected=$(command jq -rn --arg tag "${prefix}chosen" '$tag|@uri')
    check "$status/$(cat "$HOME/.probe")" "0/${prefix}chosen" 'literal prefix remains literal through deployment'
    check "$(grep -cF -- "/archive/$expected/" "$work/downloads" || true)" 1 'archive path encodes the complete selected raw tag'
  done
  reset
  PIN=$(release 'version/4.2%#?')
  deploy tarball 'version/4.2%#?' '' unrelated
  check "$status/$(cat "$work/live/origin")/$(cat "$HOME/.probe")" \
    '0/https://gitlab.com/owner/probe/-/archive/version%2F4.2%25%23%3F/probe-version-4.2%25%23%3F.tar.gz/version/4.2%#?' 'raw slash/word pin survives encoded archive URL and literal final marker'
  for scenario_name in numeric-forward numeric-reverse; do
    reset
    scenario="$scenario_name"
    if [[ "$scenario" == numeric-forward ]]; then pin=2.1 returned=v2.1; else pin=v2.1 returned=2.1; fi
    PIN=$(release "$returned")
    deploy tarball "$pin" '' web-v2.
    check "$status/$(cat "$work/live/origin")/$(cat "$HOME/.probe")" \
      "0/https://gitlab.com/owner/probe/-/archive/$returned/probe-2.1.tar.gz/2.1" 'numeric-v404 alias uses returned raw archive tag and normalized marker'
  done
  reset
  APP=probe var_appversion=v2.1 PIN=$(release v2.1)
  PAGE1='[{"tag_name":"web-v3.0"},{"tag_name":"web-v2.7"}]'
  deploy tarball latest '' web-v2.
  check "$status/$(cat "$HOME/.probe")/$(cat "$work/live/origin")" \
    '0/2.1/https://gitlab.com/owner/probe/-/archive/v2.1/probe-2.1.tar.gz' 'main-app ambient pin remains authoritative through archive deployment'
  deploy tarball latest '' web-v2. prerequisite
  check "$status/$(cat "$HOME/.prerequisite")/$(cat "$work/live/origin")" \
    '0/web-v2.7/https://gitlab.com/owner/probe/-/archive/web-v2.7/prerequisite-web-v2.7.tar.gz' 'independent prerequisite selects its own latest prefix rather than app pin'

  for mode in binary prebuild singlefile; do
    case "$mode" in binary)
      pattern='probe_*.deb'
      selected='https://fixture.invalid/older/probe_amd64.deb'
      ;;
    prebuild)
      pattern='probe-*.tar.gz'
      selected='https://fixture.invalid/older/probe-amd64.tar.gz?signature=raw'
      ;;
    singlefile)
      pattern='probe*.bin'
      selected='https://fixture.invalid/older/probe file.bin?signature=raw'
      ;;
    esac
    for request in explicit ambient; do
      for scenario_name in non-tty tty; do
        reset
        PIN=$(release v2.1)
        OLDER="[$(asset_release v2.0 "$selected")]"
        pin=v2.1
        if [[ "$request" == ambient ]]; then APP=probe var_appversion=v2.1 pin=latest; fi
        if [[ "$scenario_name" == tty ]]; then deploy_tty "$mode" "$pin" "$pattern" ''; else deploy "$mode" "$pin" "$pattern" ''; fi
        check "$status/$(cat "$work/downloads")/$(wc -l < "$work/requests")" '250//1' "$mode $request pin with $scenario_name never scans or downloads another release"
        retained "$mode $request pin with $scenario_name"
        if [[ "$scenario_name" == tty ]]; then
          check "$(grep -c 'Use version' "$work/tty-output" || true)" 0 "$mode missing pinned asset never prompts on a TTY"
        fi
      done
    done
    reset
    PAGE1="[$(release web-v2.9)]"
    wrong=$(asset_release web-v3.0 "$selected")
    # A changed entry for the selected tag must still be skipped by raw identity.
    old=$(asset_release web-v2.9 "$selected")
    OLDER="[$wrong,$old,$(asset_release web-v2.8 "$selected")]"
    deploy "$mode" latest "$pattern" web-v2.
    check "$status/$(cat "$work/downloads")/$(cat "$HOME/.probe")" "0/$selected/web-v2.8" "$mode latest fallback stays on the same line and skips selected raw tag"
    if [[ "$mode" == binary ]]; then
      check "$(cat "$work/package-consumer")" native-binary 'binary fallback reaches actual selected package payload consumer'
    elif [[ "$mode" == prebuild ]]; then
      check "$(cat "$work/live/origin")" "$selected" 'prebuild fallback archive consumer retains exact signed URL identity'
    else
      check "$(cat "$work/live/probe")" "$selected" 'singlefile fallback consumer retains whitespace URL as one selected asset'
    fi
    check "$(grep -c 'per_page=15' "$work/requests" || true)" 1 "$mode asset fallback retains one bounded15 request"
    reset
    PAGE1="[$(release web-v2.9)]"
    OLDER="[$(asset_release web-v3.0 "$selected"),$(asset_release web-v2.8 https://fixture.invalid/unrelated.zip)]"
    deploy "$mode" latest "$pattern" web-v2.
    check "$status/$(cat "$work/downloads")" '250/' "$mode latest fallback cannot use another line or relax the original pattern"
    retained "$mode latest no eligible same-line asset"
    for scenario_name in malformed partial auth ambiguous producer; do
      reset
      PAGE1="[$(release web-v2.9)]"
      OLDER="[$(asset_release web-v2.8 "$selected")]"
      expected_status=22
      case "$scenario_name" in
        malformed) OLDER='[{"tag_name":"web-v2.8","assets":{"links":null}}]' ;;
        partial)
          older_failure=18
          expected_status=18
          ;;
        auth) scenario=older-auth ;;
        ambiguous)
          [[ "$mode" == binary ]] || continue
          OLDER='[{"tag_name":"web-v2.8","assets":{"links":[{"url":"https://fixture.invalid/probe_amd64.deb"},{"url":"https://fixture.invalid/probe_all.deb"}]}}]'
          expected_status=65
          ;;
        producer)
          scenario=older-producer
          expected_status=47
          ;;
      esac
      deploy "$mode" latest "$pattern" web-v2.
      check "$status/$(cat "$work/downloads")" "$expected_status/" "$mode older $scenario_name failure propagates instead of becoming absence"
      retained "$mode older $scenario_name failure"
    done
  done
  for scenario_name in malformed partial auth mismatch producer download; do
    reset
    PIN=$(release v2.1) expected_status=22
    case "$scenario_name" in
      malformed) PIN='not-json' ;;
      partial)
        CURL_STATUS=18
        expected_status=18
        ;;
      auth) HTTP_CODE=401 ;;
      mismatch)
        PIN=$(release v9)
        expected_status=250
        ;;
      producer)
        jq_failure=47
        expected_status=47
        ;;
      download)
        download_failure=18
        expected_status=250
        ;;
    esac
    deploy tarball v2.1 '' ''
    check "$status" "$expected_status" "deployer $scenario_name returns failure"
    retained "deployer $scenario_name"
    check "$(grep -c 'per_page=15' "$work/requests" || true)" 0 "deployer $scenario_name cannot fall back from pin"
  done
  reset
  deploy tarball latest '' ''
  check "$status/$(cat "$work/downloads")" '250/' 'empty latest release list cannot deploy or manufacture a marker'
  retained 'empty latest release list'
  reset
  PIN=$(release v2.1)
  rm -f -- "$HOME/.probe"
  mkdir "$HOME/.probe"
  deploy singlefile v2.1 '*' ''
  check "$status" 250 'absent pinned asset is refused before marker publication'
  PIN=$(asset_release v2.1 https://fixture.invalid/probe.bin)
  deploy singlefile v2.1 '*' ''
  check "$status/$(grep -c 'Deployed:' "$work/messages" || true)" '252/0' 'failed final marker write cannot report deployment success'
}

scanner_cases() {
  local output status prefix='web-v2.[x]*?' selected='https://fixture.invalid/probe.bin'
  reset
  OLDER="[$(asset_release web-v3.0 "$selected"),$(asset_release "${prefix}selected" "$selected"),$(asset_release "${prefix}older" "$selected")]"
  output=$(_gl_scan_older_releases owner/probe owner%2Fprobe https://gitlab.com singlefile 'probe*.bin' "${prefix}selected" '' "$prefix" < /dev/null)
  check "$(jq -r .tag_name <<< "$output")" "${prefix}older" 'standalone scanner prefix metacharacters are literal and skip tag stays raw'
  OLDER=$(command jq -cn '[range(0;16)|{tag_name:("v"+tostring),assets:{links:[]}}]')
  status=0 output=''
  output=$(_gl_scan_older_releases owner/probe owner%2Fprobe https://gitlab.com singlefile '*' skip < /dev/null 2> "$work/stderr") || status=$?
  check "$status/$output" '22/' 'oversized asset scan response cannot expand the bounded15 horizon'
  OLDER='[]' status=0 output=''
  output=$(_gl_scan_older_releases owner/probe owner%2Fprobe https://gitlab.com singlefile '*' skip < /dev/null) || status=$?
  check "$status/$output" '250/' 'empty checked older list is absence without output'
  reset
  PAGE1="[$(release web-v2.9)]"
  OLDER="[$(asset_release web-v2.8 "$selected")]"
  deploy_tty singlefile latest '*.bin' web-v2. n
  check "$status/$(cat "$work/downloads")" '250/' 'TTY latest fallback preserves user decline'
  retained 'TTY latest decline'
  deploy_tty singlefile latest '*.bin' web-v2. y
  check "$status/$(cat "$work/live/probe")/$(cat "$HOME/.probe")" "0/$selected/web-v2.8" 'TTY latest affirmative choice deploys selected older asset and marker'
}

concurrent_cases() {
  local one two first='' second='' status_one=0 status_two=0 distinct=0
  reset
  mkfifo "$work/sync" "$work/gate-one" "$work/gate-two"
  exec {sync_fd}<> "$work/sync" {gate_one_fd}<> "$work/gate-one" {gate_two_fd}<> "$work/gate-two"
  scenario=concurrent
  _gl_release_json owner/one latest '' "$work/concurrent-one" > "$work/stdout-one" 2> "$work/stderr-one" &
  one=$!
  _gl_release_json owner/two latest '' "$work/concurrent-two" > "$work/stdout-two" 2> "$work/stderr-two" &
  two=$!
  IFS= read -rt 20 -u "$sync_fd" first || true
  IFS= read -rt 20 -u "$sync_fd" second || true
  if [[ -n "$first" && -n "$second" && "$first" != "$second" ]]; then distinct=1; fi
  check "$distinct" 1 'both outstanding curl requests have distinct private response files'
  printf 'go\n' >&"$gate_one_fd"
  printf 'go\n' >&"$gate_two_fd"
  wait "$one" || status_one=$?
  wait "$two" || status_two=$?
  check "$status_one/$(jq -r .tag_name "$work/concurrent-one")" '0/version/one' 'first concurrent caller receives only its selected metadata'
  check "$status_two/$(jq -r .tag_name "$work/concurrent-two")" '0/version/two' 'second concurrent caller receives only its selected metadata'
  exec {sync_fd}>&- {gate_one_fd}>&- {gate_two_fd}>&-
  check "$(find "$TMPDIR" -mindepth 1 -maxdepth 1 -print)" '' 'all handled request and selection paths retire private response stages'
}

request_cases
selection_cases
checker_cases
asset_helper_cases
deployment_cases
scanner_cases
concurrent_cases
printf 'GITLAB_RELEASE_SELECTION_RESULT checks=%s failures=%s\n' "$checks" "$failures"
((failures == 0))
