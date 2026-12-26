#!/usr/bin/env bash
# Actual selectors, providers/scanners and native Debian metadata. Only HTTP,
# package transactions, package database and service effects are modeled.
set -euo pipefail
ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/../..")
work=$(mktemp -d "$TMPDIR/release-package-selection.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
# Map only package-service effects. Selection and private provider metadata
# staging are sourced unchanged.
sed -e "s|/var/lib/scripts-underground/release-services|$work/release-services|g" \
  "$ROOT/misc/tools.func" > "$work/subject.func"
source "$work/subject.func"
failures=0 checks=0 NATIVE=amd64 native_status=0 native_output='' transport_status=0
STD='' FORCE_DEPLOY=0
export STD FORCE_DEPLOY
mkdir -p "$work/empty" "$work/packages"

check() {
  checks=$((checks + 1))
  if [[ "$1" == "$2" ]]; then printf 'PASS %s\n' "$3"; else
    printf 'FAIL %s: expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    failures=$((failures + 1))
  fi
}

capture() {
  result='' status=0
  result=$("$@" < /dev/null 2> "$work/last-error") || status=$?
}

url_array() { jq -cn --args '$ARGS.positional' "$@"; }
msg_info() { :; }
msg_ok() { :; }
msg_warn() { printf '%s\n' "$*" >&2; }
msg_error() { printf '%s\n' "$*" >&2; }
ensure_dependencies() { command -v jq > /dev/null; }
getent() { return 0; }
sleep() { :; }

dpkg() {
  if [[ "$1" == --print-architecture ]]; then
    [[ -z "${CASE_ROOT:-}" ]] || printf 'native\n' >> "$CASE_ROOT/native-queries"
    [[ "$native_status" == 0 ]] || return "$native_status"
    printf '%s' "${native_output:-$NATIVE$'\n'}"
  else
    printf 'dpkg %s\n' "$*" >> "$CASE_ROOT/effects"
    return 86
  fi
}
dpkg-query() { printf 'inventory\n' >> "$CASE_ROOT/effects"; }
systemctl() {
  printf 'service %s\n' "$*" >> "$CASE_ROOT/effects"
  return 86
}
apt() {
  printf 'apt %s\n' "$*" >> "$CASE_ROOT/effects"
  # Read the actual selected payload at the package consumer, without installing
  # into the guest. The filename/URL decision and metadata gate are not mocked.
  dpkg-deb --fsys-tarfile "${*: -1}" | tar -xOf - ./usr/share/su-selector/payload > "$CASE_ROOT/installed"
}

selector_cases() {
  local arch alias urls desired foreign output family expected name bad
  for arch in amd64 arm64; do
    [[ "$arch" != amd64 ]] && foreign=amd64 || foreign=arm64
    for alias in "$arch" "$([[ "$arch" == amd64 ]] && printf x86_64 || printf aarch64)"; do
      desired="https://fixture.invalid/postgresql-15_2_bookworm_${alias}.deb?signature=literal#fragment"
      urls=$(url_array "https://fixture.invalid/postgresql-14_2_bookworm_${arch}.deb" \
        "https://fixture.invalid/postgresql-15_2_bullseye_${arch}.deb" \
        "https://fixture.invalid/postgresql-15_2_bookworm_${foreign}.deb" "$desired")
      for output in "$urls" "$(jq -c reverse <<< "$urls")"; do
        capture _release_deb_select "$arch" 'postgresql-15_*_bookworm_*.deb' "$output"
        check "$status/$result" "0/$desired" "$arch/$alias reordered sibling/major/distro selection"
      done
    done
    for alias in all noarch; do
      desired="https://fixture.invalid/probe_${alias}.deb"
      capture _release_deb_select "$arch" '' "$(url_array "$desired")"
      check "$status/$result" "0/$desired" "$arch $alias independent candidate"
      capture _release_deb_select "$arch" '' "$(url_array "$desired" "https://fixture.invalid/probe_${arch}.deb")"
      check "$status/$result" '65/' "$arch native plus $alias is ambiguous"
    done
    desired=https://fixture.invalid/thingsboard-4.2.deb
    capture _release_deb_select "$arch" '' "$(url_array "$desired" "$desired")"
    check "$status/$result" "0/$desired" "$arch unique unlabelled URL deduplicated"
    capture _release_deb_select "$arch" '' "$(url_array "$desired" "https://fixture.invalid/probe_${arch}.deb")"
    check "$status/$result" '65/' "$arch native plus unlabelled is ambiguous"
    capture _release_deb_select "$arch" 'missing-*.deb' "$(url_array "$desired")"
    check "$status/$result" '250/' "$arch explicit miss never relaxes"
    capture _release_deb_select "$arch" '*' "$(url_array "https://fixture.invalid/probe_${foreign}.deb")"
    check "$status/$result" '250/' "$arch explicit glob cannot admit foreign architecture"
    capture _release_deb_select "$arch" '' "$(url_array "https://fixture.invalid/probe_${arch}_all.deb")"
    check "$status/$result" '250/' "$arch conflicting independent label is inapplicable"
  done
  for family in i386 i686 386 x86 armhf armv7 armv7l arm7 armel armv6 armv6l armv5 armv5l arm ppc64el ppc64le loong64 s390x riscv64; do
    case "$family" in
      i386 | i686 | 386 | x86) expected=i386 ;;
      armhf | armv7 | armv7l | arm7) expected=armhf ;;
      armv5 | armv5l) expected=armv5 ;;
      armel | armv6 | armv6l) expected=armel ;;
      ppc64el | ppc64le) expected=ppc64el ;;
      *) expected="$family" ;;
    esac
    capture _release_deb_filename_arch "probe_${family}.deb" amd64
    check "$status/$result" "0/$expected" "$family filename family normalization"
    capture _release_deb_select amd64 '*' "$(url_array "https://fixture.invalid/probe_${family}.deb")"
    check "$status/$result" '250/' "$family cannot pass a native-amd64 glob"
    capture _release_deb_select "$expected" '' "$(url_array "https://fixture.invalid/probe_${family}.deb")"
    check "$status" 0 "$family admitted for its native family"
  done
  # Names as real releases publish them, for more processors than Proxmox VE runs on.
  local prefix
  for prefix in OliveTin_linux navidrome_0.66.0_linux xcaddy_0.4.7_linux geoipupdate_8.0.0_linux; do
    for arch in amd64 arm64; do
      capture _release_deb_select "$arch" '' "$(url_array "https://fixture.invalid/$prefix"_{386,amd64,arm64,armv5,armv6,armv7,riscv64}.deb)"
      check "$status/$result" "0/https://fixture.invalid/${prefix}_$arch.deb" "$prefix has one $arch package"
    done
  done
  capture _release_deb_filename_arch tool_1.386.0_amd64.deb amd64
  check "$status/$result" '0/amd64' '386 inside a version number is no architecture'
  for name in charm64.deb notamd64.deb myaarch64tool.deb fooarmv7lbar.deb; do
    capture _release_deb_filename_arch "$name" amd64
    check "$status/$result" '0/' "$name architecture substring is not a token"
  done
  capture _release_deb_filename_arch probe_amd64_x86_64.deb amd64
  check "$status/$result" '0/amd64' 'same-family aliases do not conflict'
  capture _release_deb_filename_arch probe_amd64_arm64.deb amd64
  check "$status/$result" '1/' 'two different architecture families conflict'
  capture _release_deb_select loong64 '' '["https://fixture.invalid/probe_amd64.deb","https://fixture.invalid/probe_loong64.deb"]'
  check "$status/$result" '0/https://fixture.invalid/probe_loong64.deb' 'unknown native architecture matches itself, never amd64'
  capture _release_deb_select loong64 '' '["https://fixture.invalid/probe.deb"]'
  check "$status" 0 'unknown native architecture admits unique unlabelled candidate'
  capture _release_deb_select kfreebsd-amd64 '' '["https://fixture.invalid/probe_kfreebsd-amd64.deb"]'
  check "$status" 0 'unknown compound native token is matched whole, not split into a foreign family'
  for urls in '[]' '["https://fixture.invalid/probe.tar.gz"]'; do
    capture _release_deb_select amd64 '' "$urls"
    check "$status/$result" '250/' 'absence/non-package has no selected URL'
  done
  for urls in \
    '["https://fixture.invalid/probe_amd64.deb","https://fixture.invalid/tool_amd64.deb"]' \
    '["https://fixture.invalid/probe_amd64.deb?a=1","https://fixture.invalid/probe_amd64.deb?a=2"]'; do
    capture _release_deb_select amd64 '' "$urls"
    check "$status/$result" '65/' 'distinct applicable URLs remain ambiguous'
    check "$(grep -c 'Ambiguous Debian release assets' "$work/last-error")" 1 'ambiguity has a useful stderr diagnostic'
  done
  for bad in null '{}' '"urls"' '[false]' '[""]' '["https://fixture.invalid/"]' \
    '["https://fixture.invalid/good.deb","bad\nname.deb"]' \
    '["https://fixture.invalid/good.deb","bad\u0000name.deb"]' \
    '["bad\tname.deb"]' '["bad\rname.deb"]' '["bad\u007fname.deb"]' '[broken' \
    '[] ["https://fixture.invalid/probe.deb"]'; do
    capture _release_deb_select amd64 '' "$bad"
    check "$status/$result" '65/' 'malformed URL array refuses without partial stdout'
  done
  capture _release_deb_select 'amd64 arm64' '' '[]'
  check "$status" 65 'selector rejects malformed native architecture'
  capture _release_deb_select amd64 "\$(touch '$work/evaluated')" '["https://fixture.invalid/probe_amd64.deb"]'
  check "$status/$result" '250/' 'pattern bytes are never evaluated'
  check "$(test -e "$work/evaluated" && printf present || printf absent)" absent 'glob selection executes no embedded shell command'
  capture _release_deb_select amd64 'probe *.deb' '["https://fixture.invalid/probe package_amd64.deb"]'
  check "$status/$result" '0/https://fixture.invalid/probe package_amd64.deb' 'URL basename whitespace is preserved without word splitting'
}

metadata_cases() {
  local provider json expected arch
  for provider in github codeberg gitlab; do
    if [[ "$provider" == gitlab ]]; then
      json='{"assets":{"links":[{"direct_asset_url":"direct","url":"fallback"},{"url":"second"}]}}'
      expected='["direct","second"]'
    else
      json='{"assets":[{"browser_download_url":"first"},{"browser_download_url":"second"}]}'
      expected='["first","second"]'
    fi
    capture _release_deb_urls "$provider" "$json"
    check "$status/$result" "0/$expected" "$provider checked URL field producer"
    for json in '{}' '{"assets":{}}' '{"assets":[null]}' '{"assets":{"links":[{"url":7}]}}' 'malformed' "$json $json"; do
      capture _release_deb_urls "$provider" "$json"
      check "$((status != 0))/$result" '1/' "$provider malformed container is not absence"
    done
  done
  capture _release_deb_urls unsupported '{}'
  check "$status" 65 'URL producer rejects unknown provider'
  capture bash -c 'source "$1"; PATH="$2"; _release_deb_urls github "{\"assets\":[]}"' _ "$work/subject.func" "$work/empty"
  check "$status/$result" '127/' 'checked URL producer retains missing jq failure'
  capture _release_deb_native_arch
  check "$status/$result" '0/amd64' 'native architecture checked producer'
  native_status=43
  capture _release_deb_native_arch
  check "$status/$result" '43/' 'native architecture producer failure is exact'
  native_status=0
  for native_output in $'amd64\narm64\n' $'amd64\n\n' $'amd64\t\n' all; do
    capture _release_deb_native_arch
    check "$status/$result" '65/' 'native architecture requires one valid token'
  done
  native_output=''
  capture bash -c 'source "$1"; PATH="$2"; _release_deb_native_arch' _ "$work/subject.func" "$work/empty"
  check "$status/$result" '127/' 'missing dpkg never falls back to uname'
  for arch in amd64 arm64 all; do
    mkdir -p "$work/package-$arch/DEBIAN" "$work/package-$arch/usr/share/su-selector"
    printf 'Package: su-selector\nVersion: 2.0\nArchitecture: %s\nMaintainer: Fixture <fixture@example.invalid>\nDescription: selector payload\n' "$arch" > "$work/package-$arch/DEBIAN/control"
    printf '%s\n' "$arch" > "$work/package-$arch/usr/share/su-selector/payload"
    dpkg-deb --build "$work/package-$arch" "$work/packages/$arch.deb" > "$work/build-$arch.log"
  done
  for NATIVE in amd64 arm64; do
    for arch in "$NATIVE" all; do
      capture _release_deb_architecture_check "$work/packages/$arch.deb"
      check "$status" 0 "$NATIVE native payload architecture $arch accepted"
    done
    [[ "$NATIVE" != amd64 ]] && arch=amd64 || arch=arm64
    capture _release_deb_architecture_check "$work/packages/$arch.deb"
    check "$status/$result" '65/' "$NATIVE falsely labelled foreign payload rejected by native metadata"
  done
  NATIVE=amd64
  printf 'not a Debian archive' > "$work/packages/broken.deb"
  capture _release_deb_architecture_check "$work/packages/broken.deb"
  check "$((status != 0))/$result" '1/' 'native dpkg-deb failure never becomes an applicable payload'
  native_status=44
  capture _release_deb_architecture_check "$work/packages/amd64.deb"
  check "$status/$result" '44/' 'payload admission preserves native producer failure'
  native_status=0
}

release_object() {
  local provider="$1" tag="$2" urls="$3"
  jq -cn --arg provider "$provider" --arg tag "$tag" --argjson urls "$urls" '
    {tag_name:$tag,draft:false,prerelease:false,assets:
      (if $provider=="gl" then {links:($urls | to_entries | map(
        if .key%2==0 then {direct_asset_url:.value,url:"https://wrong.invalid/unused.deb"}
        else {url:.value} end))}
       else ($urls | map({name:"deliberately-not-the-basename",browser_download_url:.})) end)}'
}

curl_download() {
  printf '%s\n' "$2" >> "$CASE_ROOT/downloads"
  cp -- "${ASSET_PACKAGE:-$work/packages/$NATIVE.deb}" "$1"
}

curl() {
  local out='' format='' url='' body
  while (($#)); do
    case "$1" in
      -o)
        out="$2"
        shift
        ;;
      -w)
        format="$2"
        shift
        ;;
      https:*) url="$1" ;;
    esac
    shift
  done
  if [[ "$url" == https://fixture.invalid/* ]]; then
    curl_download "$out" "$url"
    return $?
  fi
  printf '%s\n' "$url" >> "$CASE_ROOT/requests"
  if [[ "$url" == *per_page=15* ]]; then
    body="$OLDER_JSON"
    [[ "$transport_status" == 0 ]] || return "$transport_status"
  elif [[ "$url" == *codeberg.org*/releases || "$url" == *gitlab.com*/releases\?* ]]; then
    body="[$RELEASE_JSON]"
  else
    body="$RELEASE_JSON"
  fi
  if [[ -n "$out" ]]; then printf '%s' "$body" > "$out"; else printf '%s' "$body"; fi
  [[ -z "$format" ]] || printf 200
}

provider_reset() {
  local provider="$1" scenario="$2"
  CASE_ROOT="$work/$provider-$NATIVE-$scenario"
  mkdir -p "$CASE_ROOT/home" "$CASE_ROOT/tmp" "$CASE_ROOT/target"
  export HOME="$CASE_ROOT/home" TMPDIR="$CASE_ROOT/tmp"
  printf 'old-marker\n' > "$HOME/.probe"
  printf 'operator data\n' > "$CASE_ROOT/target/sentinel"
  : > "$CASE_ROOT/downloads"
  : > "$CASE_ROOT/effects"
  : > "$CASE_ROOT/requests"
  : > "$CASE_ROOT/native-queries"
  ASSET_PACKAGE='' OLDER_JSON='[]' transport_status=0 native_status=0 FORCE_DEPLOY=0
}

provider_invoke() {
  local provider="$1" version="$2" pattern="$3"
  status=0
  "fetch_and_deploy_${provider}_release" probe owner/probe binary "$version" "$CASE_ROOT/target" "$pattern" '' "$CASE_ROOT/selected.json" \
    > "$CASE_ROOT/output" 2> "$CASE_ROOT/errors" < /dev/null || status=$?
}

provider_rejected() {
  local expected="$1" label="$2"
  check "$status" "$expected" "$label status"
  check "$(cat "$CASE_ROOT/downloads")/$(cat "$CASE_ROOT/effects")" '/' "$label no download/package/inventory/service effects"
  check "$(cat "$HOME/.probe")/$(cat "$CASE_ROOT/target/sentinel")" 'old-marker/operator data' "$label marker and target unchanged"
  check "$(find "$work/release-services" -type f -print 2> /dev/null || true)" '' "$label no pending service record"
}

provider_cases() {
  local provider foreign urls selected old mid scenario expected pattern
  for provider in gh codeberg gl; do
    for NATIVE in amd64 arm64; do
      [[ "$NATIVE" != amd64 ]] && foreign=amd64 || foreign=arm64
      provider_reset "$provider" exact
      selected="https://fixture.invalid/postgresql-15_2_bookworm_${NATIVE}.deb?download=1"
      urls=$(url_array "https://fixture.invalid/postgresql-14_2_bookworm_${NATIVE}.deb" \
        "https://fixture.invalid/postgresql-15_2_bookworm_${foreign}.deb" "$selected")
      RELEASE_JSON=$(release_object "$provider" v2.0.0 "$urls")
      provider_invoke "$provider" v2.0.0 'postgresql-15_*_bookworm_*.deb'
      check "$status/$(cat "$CASE_ROOT/downloads")/$(cat "$CASE_ROOT/installed")/$(cat "$HOME/.probe")" \
        "0/$selected/$NATIVE/2.0.0" "$provider/$NATIVE actual provider selected identity reaches package consumer"
      check "$(wc -l < "$CASE_ROOT/native-queries")" 2 "$provider/$NATIVE selection and independent payload check each query native once"
      if [[ "$provider" == gh ]]; then
        check "$(jq -r .tag_name "$CASE_ROOT/selected.json")" v2.0.0 'GitHub raw selected metadata output'
      fi
      : > "$CASE_ROOT/downloads"
      provider_invoke "$provider" v2.0.0 'postgresql-15_*_bookworm_*.deb'
      check "$status/$(cat "$CASE_ROOT/downloads")" '0/' "$provider/$NATIVE same-version marker is still a no-op"
      if [[ "$provider" == gh ]]; then
        check "$(jq -r .tag_name "$CASE_ROOT/selected.json")" v2.0.0 'GitHub no-op still returns selected metadata'
      fi
      FORCE_DEPLOY=1
      provider_invoke "$provider" v2.0.0 'postgresql-15_*_bookworm_*.deb'
      check "$status/$(cat "$CASE_ROOT/downloads")" "0/$selected" "$provider/$NATIVE force redeploys same selected package"
      check "$(grep -c -- '--reinstall' "$CASE_ROOT/effects")" 1 "$provider/$NATIVE force retains APT reinstall option"
      for scenario in miss ambiguous foreign malformed native-failure; do
        provider_reset "$provider" "$scenario"
        pattern='probe_*.deb'
        expected=250
        case "$scenario" in
          miss) urls=$(url_array "https://fixture.invalid/sibling_${NATIVE}.deb") ;;
          ambiguous)
            expected=65
            urls=$(url_array "https://fixture.invalid/probe_${NATIVE}.deb" 'https://fixture.invalid/probe_all.deb')
            ;;
          foreign) urls=$(url_array "https://fixture.invalid/probe_${foreign}.deb") ;;
          malformed)
            expected=65
            urls='["https://fixture.invalid/probe_amd64.deb","https://fixture.invalid/bad\nname.deb"]'
            ;;
          native-failure)
            expected=46
            native_status=46
            urls=$(url_array "https://fixture.invalid/probe_${NATIVE}.deb")
            ;;
        esac
        RELEASE_JSON=$(release_object "$provider" v2.0.0 "$urls")
        provider_invoke "$provider" v2.0.0 "$pattern"
        provider_rejected "$expected" "$provider/$NATIVE $scenario pin"
        check "$(grep -c per_page=15 "$CASE_ROOT/requests" || true)" 0 "$provider/$NATIVE $scenario pin never scans"
        if [[ "$provider" == gh ]]; then
          check "$(cat "$CASE_ROOT/selected.json")" '' 'GitHub failure clears selected metadata output'
        fi
      done
      # Actual foreign payload disguised behind a native-looking URL.
      provider_reset "$provider" payload-foreign
      ASSET_PACKAGE="$work/packages/$foreign.deb"
      RELEASE_JSON=$(release_object "$provider" v2.0.0 "$(url_array "https://fixture.invalid/probe_${NATIVE}.deb")")
      provider_invoke "$provider" v2.0.0 'probe_*.deb'
      check "$status/$(cat "$CASE_ROOT/effects")/$(cat "$HOME/.probe")" '65//old-marker' "$provider/$NATIVE false filename refuses before inventory or install"
      provider_reset "$provider" unlabelled
      RELEASE_JSON=$(release_object "$provider" v2.0.0 '["https://fixture.invalid/thingsboard-4.2.deb"]')
      provider_invoke "$provider" v2.0.0 ''
      check "$status/$(cat "$CASE_ROOT/installed")" "0/$NATIVE" "$provider/$NATIVE unique unlabelled package reaches native gate and consumer"
      provider_reset "$provider" independent
      ASSET_PACKAGE="$work/packages/all.deb"
      RELEASE_JSON=$(release_object "$provider" v2.0.0 '["https://fixture.invalid/probe_all.deb"]')
      provider_invoke "$provider" v2.0.0 ''
      check "$status/$(cat "$CASE_ROOT/installed")" '0/all' "$provider/$NATIVE architecture-independent payload accepted"

      # No ambiguity or malformed inventory may silently enter a latest scan.
      for scenario in ambiguous malformed; do
        provider_reset "$provider" "latest-$scenario"
        urls=$(url_array "https://fixture.invalid/probe_${NATIVE}.deb" 'https://fixture.invalid/probe_all.deb')
        [[ "$scenario" != malformed ]] || urls='["bad\nname.deb"]'
        RELEASE_JSON=$(release_object "$provider" v2.0.0 "$urls")
        provider_invoke "$provider" latest 'probe_*.deb'
        provider_rejected 65 "$provider/$NATIVE latest $scenario"
        check "$(grep -c per_page=15 "$CASE_ROOT/requests" || true)" 0 "$provider/$NATIVE latest $scenario never scans"
      done
      [[ "$provider" != codeberg ]] || continue
      provider_reset "$provider" fallback
      RELEASE_JSON=$(release_object "$provider" v2.0.0 "$(url_array "https://fixture.invalid/sibling_${NATIVE}.deb")")
      mid=$(release_object "$provider" v1.9.0 "$(url_array "https://fixture.invalid/probe_${foreign}.deb")")
      selected="https://fixture.invalid/probe_${NATIVE}.deb"
      old=$(release_object "$provider" v1.8.0 "$(url_array "https://fixture.invalid/sibling_${NATIVE}.deb" "$selected")")
      OLDER_JSON="[$RELEASE_JSON,$mid,$old]"
      provider_invoke "$provider" latest 'probe_*.deb'
      check "$status/$(cat "$CASE_ROOT/downloads")/$(cat "$HOME/.probe")" "0/$selected/1.8.0" "$provider/$NATIVE latest fallback carries exact pattern and native architecture"
      check "$(wc -l < "$CASE_ROOT/native-queries")" 2 "$provider/$NATIVE fallback reuses checked native architecture across releases"
      if [[ "$provider" == gh ]]; then
        check "$(jq -r .tag_name "$CASE_ROOT/selected.json")" v1.8.0 'GitHub fallback metadata belongs to downloaded release'
      fi
      for scenario in ambiguous malformed transport; do
        provider_reset "$provider" "older-$scenario"
        RELEASE_JSON=$(release_object "$provider" v2.0.0 '[]')
        case "$scenario" in
          ambiguous)
            mid=$(release_object "$provider" v1.9.0 "$(url_array "$selected" 'https://fixture.invalid/probe_all.deb')")
            expected=65
            ;;
          malformed)
            mid=$(release_object "$provider" v1.9.0 '["bad\nname.deb"]')
            expected=65
            ;;
          transport)
            mid="$old"
            transport_status=18
            expected=18
            ;;
        esac
        OLDER_JSON="[$mid,$old]"
        provider_invoke "$provider" latest 'probe_*.deb'
        provider_rejected "$expected" "$provider/$NATIVE older $scenario stops scan"
      done
    done
  done
}

scanner_cases() {
  local provider good malformed
  NATIVE=amd64
  for provider in gh gl; do
    provider_reset "$provider" standalone-scan
    good=$(release_object "$provider" version/older '["https://fixture.invalid/probe_amd64.deb"]')
    OLDER_JSON="[$good]"
    if [[ "$provider" == gh ]]; then
      capture _gh_scan_older_releases owner/probe binary 'probe_*.deb' v2
    else
      capture _gl_scan_older_releases owner/probe owner%2Fprobe https://gitlab.com binary 'probe_*.deb' v2
    fi
    check "$status/$(jq -r .tag_name <<< "$result")" '0/version/older' "$provider direct scan preserves literal raw tag"
    check "$(wc -l < "$CASE_ROOT/native-queries")" 1 "$provider direct scan obtains native architecture once"
    malformed=$(jq -c '.assets = "bad"' <<< "$good")
    OLDER_JSON="[$malformed,$good]"
    if [[ "$provider" == gh ]]; then
      capture _gh_scan_older_releases owner/probe binary '*' v2
    else
      capture _gl_scan_older_releases owner/probe owner%2Fprobe https://gitlab.com binary '*' v2
    fi
    check "$((status != 0))/$result" '1/' "$provider malformed older asset container cannot become absence"
    OLDER_JSON='not-json'
    if [[ "$provider" == gh ]]; then
      capture _gh_scan_older_releases owner/probe binary '*' v2
    else
      capture _gl_scan_older_releases owner/probe owner%2Fprobe https://gitlab.com binary '*' v2
    fi
    check "$((status != 0))/$result" '1/' "$provider malformed older list stops selection"
    native_status=48
    : > "$CASE_ROOT/requests"
    if [[ "$provider" == gh ]]; then
      capture _gh_scan_older_releases owner/probe binary '*' v2
    else
      capture _gl_scan_older_releases owner/probe owner%2Fprobe https://gitlab.com binary '*' v2
    fi
    check "$status/$result/$(cat "$CASE_ROOT/requests")" '48//' "$provider native producer failure stops before scan request"
    native_status=0
  done
}

selector_cases
metadata_cases
provider_cases
scanner_cases
printf 'RELEASE_PACKAGE_SELECTION_RESULT checks=%s failures=%s\n' "$checks" "$failures"
((failures == 0))
