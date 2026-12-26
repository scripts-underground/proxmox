#!/usr/bin/env bash
# Cold real bundles/helpers/filesystem. Deno compilation, network and service
# lifecycle are MODELS; EnvironmentFile decoding is the guest's real systemd.
set -euo pipefail
systemd-detect-virt --vm --quiet || exit 1
: "${TMPDIR:?disk-backed TMPDIR required}"
case "$(realpath -e "$TMPDIR")" in /tmp | /tmp/*) exit 1 ;; esac
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 1 ;; esac
ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")

if [[ "${1:-}" == --namespace ]]; then
  c=$2
  mount --make-rprivate /
  mount --bind /usr "$c/root/usr"
  mount -o remount,bind,ro "$c/root/usr"
  mount --bind "$c/local" "$c/root/usr/local"
  if [[ -e "$c/root/fixture/source-refresh" ]]; then
    mount -t overlay overlay -o "lowerdir=/usr/bin,upperdir=$c/bin-upper,workdir=$c/bin-work" "$c/root/usr/bin"
    # The guest may be a Proxmox VE host; the container it lends its /usr to is not.
    rm -f "$c/root/usr/bin/pveversion"
  fi
  mount --bind /dev "$c/root/dev"
  mount -t proc proc "$c/root/proc"
  mount --bind "$ROOT" "$c/root/source"
  mount -o remount,bind,ro "$c/root/source"
  chroot "$c/root" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    HOME=/root TMPDIR=/work/tmp FIXTURE=/fixture bash /fixture/launch
  exit $?
fi

[[ "${1:-}" == --native || "${1:-}" == --baseline || "${1:-}" == --runtime-lock-only || "${1:-}" == --python-syntax-only ]] || exit 65
# Bash lint does not parse embedded programs, including unexecuted native stages.
# Admit only the feature's direct stdin/quoted-literal Python heredoc form.
globnotes_python_sources=("$ROOT/tests/maintenance-globnotes.test.sh" "$ROOT/tests/maintenance-globnotes-lxc.test.sh")
if [[ "${1:-}" == --python-syntax-only && $# -gt 1 ]]; then globnotes_python_sources=("${@:2}"); fi
python3 - "${globnotes_python_sources[@]}" << 'PY'
import pathlib,re,sys
header=re.compile(r'''^\s*python3\s+-\s+.+?\s+<<\s*(['"])([A-Za-z_][A-Za-z0-9_]*)\1\s*&?\s*$''')
heredoc=re.compile(r'(?<!<)<<-?(?!<)')
interpreter=re.compile(r'\bpython(?:[0-9.]+)?\b')
for filename in sys.argv[1:]:
    lines=pathlib.Path(filename).read_text().splitlines(keepends=True);i=0;count=0
    while i<len(lines):
        start=i;command=lines[i].rstrip('\n');i+=1
        if command.lstrip().startswith('#'):continue
        while command.endswith('\\') and i<len(lines):
            command=command[:-1]+lines[i].rstrip('\n');i+=1
        if not heredoc.search(command):continue
        # PY delimiters also reject an opaque/dynamic interpreter substitution.
        if not interpreter.search(command) and not re.search(r'''<<-?\s*['"]?PY\b''',command):continue
        match=header.fullmatch(command)
        if (match is None or i!=start+1 or len(heredoc.findall(command))!=1
                or re.search(r'[;&|<>`]|\$\(',command.split('<<',1)[0])):
            raise SystemExit(f'{filename}:{start+1}: unrecognized Python heredoc header')
        delimiter=match[2];end=i
        while end<len(lines) and lines[end].rstrip('\n')!=delimiter:end+=1
        if end==len(lines):raise SystemExit(f'{filename}:{start+1}: missing Python heredoc delimiter')
        # Prefix blank lines so the real parser reports original shell line numbers.
        # compile() parses and validates statements; it never executes the body.
        compile('\n'*i+''.join(lines[i:end]),filename,'exec')
        count+=1;print(f'PASS Python heredoc parses: {filename}:{start+1}')
        i=end+1
    if count==0:raise SystemExit(f'{filename}: no literal Python heredocs found')
    print(f'Parsed {count} literal Python heredoc(s): {filename}')
PY
if [[ "${1:-}" == --python-syntax-only ]]; then exit 0; fi
subject=${2:-$ROOT/scripts/lxc/globnotes.sh}
work=$(mktemp -d "$TMPDIR/maintenance-globnotes.XXXXXX")
# Retain failed evidence; the caller may supply an external result directory.
printf 'EVIDENCE %s\n' "$work"
failures=0
check() {
  if [[ "$1" == "$2" ]]; then printf 'PASS %s\n' "$3"; else
    printf 'FAIL %s: expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    failures=$((failures + 1))
  fi
}

check_recipe_status() {
  local expected=$1 label=$2 actual=0
  shift 2
  "$@" || actual=$?
  check "$actual" "$expected" "$label"
}

release_observer_contract() (
  local evidence="$work/release-observer" selected_target='' failures=0 actual repo=$ROOT
  mkdir -p "$evidence/bin"
  # Load only the observer definition, never the live harness entrypoint.
  # shellcheck source=/dev/null
  source <(sed -n -e '/^select_release() {$/,/^}$/p' -e '/^write_release_target() ($/,/^)$/p' "$repo/tests/maintenance-globnotes-lxc.test.sh")
  cat > "$evidence/bin/curl" << 'CURL'
#!/usr/bin/env bash
set -eu
case "${@: -1}" in
  https://api.github.com/repos/alexindigo/globnotes/releases/latest) cat "$observer_data/latest" ;;
  https://api.github.com/repos/alexindigo/globnotes/releases/tags/v2.3.3) cat "$observer_data/pinned" ;;
  'https://api.github.com/repos/alexindigo/globnotes/releases?per_page=100&page=1') cat "$observer_data/page1" ;;
  'https://api.github.com/repos/alexindigo/globnotes/releases?per_page=100&page=2') cat "$observer_data/page2" ;;
  https://api.github.com/repos/alexindigo/globnotes/git/ref/tags/*)
    tag=${!#}; tag=${tag##*/}
    case "$tag" in
      v2.4.0) printf '{"ref":"refs/tags/%s","object":{"type":"commit","sha":"%040d"}}\n' "$tag" 3; exit ;;
      2.4.0) printf '{"ref":"refs/tags/%s","object":{"type":"commit","sha":"%040d"}}\n' "$tag" 4; exit ;;
    esac
    case "$tag" in v2.3.3 | v3.0.0 | 2.10.0) ;; *) exit 22 ;; esac
    printf '{"ref":"refs/tags/%s","object":{"type":"tag","sha":"%040d"}}\n' "$tag" 1
    ;;
  https://api.github.com/repos/alexindigo/globnotes/git/tags/0000000000000000000000000000000000000001)
    printf '{"sha":"%040d","object":{"type":"commit","sha":"%040d"}}\n' 1 2
    ;;
  *) exit 22 ;;
esac
CURL
  chmod +x "$evidence/bin/curl"
  export PATH="$evidence/bin:$PATH" observer_data="$evidence"
  jq -nc 'def release($id;$tag): {id:$id,tag_name:$tag,draft:false,prerelease:false,published_at:"2026-10-01T00:00:00Z",url:("https://api.github.com/repos/alexindigo/globnotes/releases/"+($id|tostring))};
    [release(1;"v3.0.0"), release(2;"v2.3.3"), (release(3;"v2.90.0")|.prerelease=true),
     (release(4;"v2.91.0")|.draft=true), (release(5;"v2.92.0")|.published_at=null),
     release(6;"2.10.0"), release(7;"v2.9.9")]' > "$evidence/releases"
  jq '.[0]' "$evidence/releases" > "$evidence/latest"
  jq '.[1]' "$evidence/releases" > "$evidence/pinned"
  jq '.[0:5] + [range(95) | {draft:true}]' "$evidence/releases" > "$evidence/page1"
  jq '.[5:]' "$evidence/releases" > "$evidence/page2"

  check_recipe_status 0 'observer can select from the installed v2 line' select_release latest v2 2.3.3
  actual=$(jq -c '[.tag,.version,.release.id,.commit,(.gitObjects|length)]' "$selected_target" 2> /dev/null || true)
  check "$actual" '["2.10.0","2.10.0",6,"0000000000000000000000000000000000000002",2]' 'observer records the highest stable v2 across pages and peels its tag'
  check_recipe_status 0 'observer can select from the installed v3 line' select_release latest v3 3.0.0
  check "$(jq -r .tag "$selected_target" 2> /dev/null || true)" v3.0.0 'observer selects stable v3 for v3 installs'
  check_recipe_status 0 'cold install keeps the global latest selector' select_release latest install-latest
  check "$(jq -r .tag "$selected_target" 2> /dev/null || true)" v3.0.0 'global latest still observes v3'
  check_recipe_status 0 'cold install keeps the exact selector' select_release tags/v2.3.3 install-pinned
  check "$(jq -r .tag "$selected_target" 2> /dev/null || true)" v2.3.3 'pinned install still observes v2.3.3'
  check_recipe_status 1 'observer refuses an invalid installed marker' select_release latest bad-marker ''
  printf '[]\n' > "$evidence/page2"
  jq 'map(select(.tag_name != "v2.3.3"))' "$evidence/page1" > "$evidence/no-v2"
  mv "$evidence/no-v2" "$evidence/page1"
  check_recipe_status 1 'observer refuses when no stable release matches the installed major' select_release latest missing-v2 2.3.3

  jq -nc 'def release($id;$tag): {id:$id,tag_name:$tag,draft:false,prerelease:false,published_at:"2026-10-01T00:00:00Z",url:("https://api.github.com/repos/alexindigo/globnotes/releases/"+($id|tostring))};
    [release(8;"v2.4.0"), release(9;"2.4.0")]' > "$evidence/tied"
  local first second expected
  for first in 0 1; do
    second=$((1 - first))
    jq --argjson first "$first" '[.[$first]] + [range(99) | {draft:true}]' "$evidence/tied" > "$evidence/page1"
    jq --argjson second "$second" '[.[$second]]' "$evidence/tied" > "$evidence/page2"
    check_recipe_status 0 "observer selects an equal-version release (order $first)" select_release latest "tie-$first" 2.4.0
    actual=$(jq -c '[.tag,.version,.release.id,.commit]' "$selected_target" 2> /dev/null || true)
    if [[ "$first" == 0 ]]; then
      expected='["2.4.0","2.4.0",9,"0000000000000000000000000000000000000004"]'
    else
      expected='["v2.4.0","2.4.0",8,"0000000000000000000000000000000000000003"]'
    fi
    check "$actual" "$expected" "observer records the updater's later equal-version tag and commit (order $first)"
  done
  return "$failures"
)

prepare_v3_fixture_runtime() {
  local binary=$1
  # A real exec'ed process supplies MainPID identity and a real NUL environment.
  if ! cc -std=c17 -Wall -Wextra -Werror -x c -o "$binary" - << 'C' || [[ ! -x "$binary" ]]; then
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[argc - 1], "server/main.ts") == 0) {
        FILE *proof = fopen("/fixture/startup-proof", "w");
        if (!proof) return 77;
        fputs(getenv("SU_GLOBNOTES_ROOTS_SHA256") ? "set\n" : "unset\n", proof);
        if (fclose(proof) != 0) return 77;
        FILE *ready = fopen("/fixture/ready", "w");
        if (!ready || fclose(ready) != 0) return 77;
        for (;;) pause();
    }
    argv[0] = "/fixture/deno";
    execv(argv[0], argv);
    perror(argv[0]);
    return 77;
}
C
    printf '%s\n' 'The Globnotes --native fixture requires a usable C17 toolchain (cc, C library headers and linker) to build its v3 process shim.' >&2
    return 69
  fi
}

compiler_preflight_contract() {
  local scenario actual status binary="$work/compiler-negative"
  for scenario in missing broken; do
    status=0
    actual=$(
      case "$scenario" in
        missing) PATH="$work/no-compiler-path" prepare_v3_fixture_runtime "$binary" ;;
        broken)
          cc() { return 86; }
          prepare_v3_fixture_runtime "$binary"
          ;;
      esac 2>&1
    ) || status=$?
    check "$status" 69 "native fixture explicitly refuses a $scenario cc"
    check "$(if [[ "$actual" == *'requires a usable C17 toolchain'* ]]; then printf explained; fi)" explained "native fixture explains the $scenario toolchain prerequisite"
  done
}

if [[ "${1:-}" == --native ]]; then
  prepare_v3_fixture_runtime "$work/deno-process"
  compiler_preflight_contract
  release_observer_contract || failures=$((failures + $?))
fi

documented_refresh_contract() (
  local snippet output actual failures=0
  snippet=$(awk '/^### Updates and existing v2 installs$/ { section=1 }
    section && /^```bash$/ { block=1; next }
    block && /^```$/ { exit }
    block { print }' "$ROOT/_lxc/globnotes.md")
  check "$(test -n "$snippet" && printf present)" present 'documented refresh command is present'
  curl() {
    case "$download" in
      failed) return 22 ;;
      partial | complete)
        printf '%s\n' 'printf "invoked: %s\n" "$*"'
        [[ "$download" == complete ]] || return 18
        ;;
      empty) return 0 ;;
    esac
  }
  local download
  for download in failed partial empty complete; do
    actual=0
    output=$(eval "$snippet") || actual=$?
    case "$download" in
      failed | partial | empty)
        check "$(test "$actual" -ne 0 && printf refused)" refused "documented refresh rejects $download download"
        check "$(if [[ "$output" == *invoked:* ]]; then printf invoked; else printf skipped; fi)" skipped "documented refresh does not execute $download download"
        ;;
      complete)
        check "$actual:$output" '0:invoked: --refresh-updater' 'documented refresh executes a complete download with the refresh flag'
        ;;
    esac
  done
  return "$failures"
)

refresh_source_contract() (
  local dir="$work/refresh-source" fd
  mkdir "$dir"
  # Load the source definitions without invoking the normal bootstrap.
  # shellcheck source=/dev/null
  source <(sed '/^source <(curl/,$d' "$subject")
  check_recipe_status 65 'source refresh refuses extra options before the bootstrap' gn_refresh_updater --refresh-updater --clean
  pveversion() { :; }
  check_recipe_status 69 'source refresh refuses to run on the Proxmox VE host' gn_refresh_updater --refresh-updater
  unset -f pveversion
  touch "$dir/update" "$dir/other"
  ln -s "$dir/update" "$dir/alias"
  exec {fd}< "$dir/alias"
  check_recipe_status 75 'drain guard detects an open updater through its alias' gn_require_drained_updater "$dir/update"
  check_recipe_status 0 'drain guard ignores a different inode' gn_require_drained_updater "$dir/other"
  exec {fd}<&-
  check_recipe_status 0 'drain guard admits an updater after descriptor closes' gn_require_drained_updater "$dir/update"
  return "$failures"
)

recipe_contract() {
  local dir="$work/recipe" actual
  mkdir "$dir"
  # Load precisely the literal code extracted by the bundle owner; do not run
  # the source script's bootstrap or either app hook for these small checks.
  # shellcheck source=/dev/null
  source <(sed -n "/<< 'GN_RECIPE'/,/^GN_RECIPE\$/{ /GN_RECIPE/d; p; }" "$subject")
  if ! declare -F gn_select_release > /dev/null; then
    check missing loaded 'baked recipe is present'
    return
  fi
  check "$(gn_version_major v2.2)" 2 'version parser preserves stable two-part version shape'
  check "$(gn_version_major 3.12.1)" 3 'version parser recognizes an unprefixed stable v3'
  check_recipe_status 65 'version parser rejects release suffixes' gn_version_major v3.1.0-rc.1
  check_recipe_status 65 'major admission rejects unsupported versions' gn_require_major v4.0.0 4
  check_recipe_status 65 'major admission rejects valid but foreign versions' gn_require_major v3.1.0 2

  printf '2.2\n' > "$dir/VERSION"
  cp "$dir/VERSION" "$dir/marker"
  printf 'GLOBNOTES_REVISION="%040d"\n' 0 > "$dir/release.env"
  check "$(gn_installed_version "$dir/VERSION" "$dir/marker" "$dir/release.env")" 2.2 'matching installed identity retains exact VERSION'
  check_recipe_status 65 'missing marker refuses installed identity' gn_installed_version "$dir/VERSION" "$dir/absent" "$dir/release.env"
  check_recipe_status 0 'archive admission accepts same-major exact VERSION' gn_admit_archive "$dir/VERSION" v2.2 2
  check_recipe_status 250 'same-major archive with a different numeric version is refused' gn_admit_archive "$dir/VERSION" v2.2.0 2
  check_recipe_status 250 'archive carrying a different major is refused' gn_admit_archive "$dir/VERSION" v2.2 3

  jq -nc 'def release($id;$tag): {id:$id,tag_name:$tag,draft:false,prerelease:false,published_at:"2026-10-01T00:00:00Z",url:("https://api.github.com/repos/alexindigo/globnotes/releases/"+($id|tostring))};
    [release(2;"v2.9.9"), release(3;"2.10.0"), release(4;"v3.0.0"), (release(5;"v3.99.0")|.prerelease=true), release(6;"v3.100.0\n")]' > "$dir/list"
  check "$(gn_release_tags "$dir/list")" $'v3.0.0\n2.10.0\nv2.9.9' 'published Release ordering is numeric and ignores the optional v prefix'
  jq '.[2]' "$dir/list" > "$dir/release"
  check_recipe_status 0 'Release admission accepts selected raw tag and major' gn_release "$dir/release" v3.0.0 3
  check_recipe_status 250 'Release admission refuses a foreign major' gn_release "$dir/release" v3.0.0 2
  check_recipe_status 250 'Release admission refuses different raw tag' gn_release "$dir/release" 3.0.0 3
  actual=$(
    _github_release_list() { cp "$dir/list" "$2"; }
    local selected held_back
    gn_select_release latest 2 "$dir" selected held_back && printf '%s:%s' "$selected" "$held_back"
  ) || actual='selection failed'
  check "$actual" '2.10.0:v3.0.0' 'selection stays on v2 and reports the highest eligible v3'

  (
    # Scoped stdout only; errors from this stub never hit a real framework.
    msg_error() { printf '%s\n' "$*" >&2; }
    export UPDATE_FORCE=0
    gn_update_due latest 2.9.9 2.10.0 && printf 'newer\n'
    ! gn_update_due latest 2.9.9 v2.9.9 && printf 'current\n'
    gn_update_due v2.2 2.9.9 v2.2 && printf 'pinned\n'
    export UPDATE_FORCE=1
    gn_update_due latest 2.9.9 v2.9.9 && printf 'forced\n'
    gn_update_due latest 2.9.9 v2.2 || printf 'older:%s\n' "$?"
  ) > "$dir/due" 2> "$dir/due-errors"
  check "$(< "$dir/due")" $'newer\ncurrent\npinned\nforced\nolder:65' 'update policy distinguishes supported pins, force and automatic downgrades'
  actual=$(
    msg_warn() { printf '%s\n' "$*"; }
    gn_report_hold_back ''
    gn_report_hold_back v3.0.0
  )
  check "$actual" 'Globnotes v3.0.0 requires migration and is held back; this installation stays on v2.' 'hold-back is a persistent warning only when an eligible v3 was seen'

  # gn_config_contract sets these locally scoped keys; gn_install_env reads them.
  # shellcheck disable=SC2034
  local gn_notes_key gn_state_key gn_host_key gn_port_key
  local gn_health_path gn_cache_entries
  local notes=/notes state=/state cache=/cache index_path=/state metadata_path=''
  gn_config_contract 2
  actual=$(gn_install_env 2 "$index_path" | grep '^GLOBNOTES_')
  check "$actual" $'GLOBNOTES_HOST="0.0.0.0"\nGLOBNOTES_PORT="80"\nGLOBNOTES_PATH="/notes"\nGLOBNOTES_INDEX_PATH="/state"' 'fresh v2 writes only its own configuration keys'
  check_recipe_status 0 'recipe recognizes the v3 configuration contract' gn_config_contract 3
  actual=$(gn_install_env 3 "$index_path" | grep '^GLOBNOTES_')
  check "$actual" $'GLOBNOTES__SERVER_HOST="0.0.0.0"\nGLOBNOTES__SERVER_PORT="80"\nGLOBNOTES_GLOBNOTES_PATH="/notes"\nGLOBNOTES__METADATA_PATH="/state"' 'fresh v3 writes only its own configuration keys'
  check "${gn_health_path-}:${gn_cache_entries[*]-}" '/_/api/health:server/main.ts server/config/cli.ts server/auth/cli.ts' 'v3 contract binds health and build graph'
  check "$(gn_install_state 3 "$notes" "$index_path" "$metadata_path" 2> /dev/null || true)" /var/lib/globnotes/state 'v3 install-state default ignores v2 input'
  metadata_path='/vault/custom state'
  check "$(gn_install_state 3 "$notes" "$index_path" "$metadata_path" 2> /dev/null || true)" '/vault/custom state' 'v3 install-state chooses metadata override'
  check "$(gn_install_state 2 "$notes" "$index_path" "$metadata_path" 2> /dev/null || true)" /state 'v2 install-state ignores v3 metadata override'

  local -A launch=()
  cat > "$dir/launch" << 'LAUNCH_RECORDS'
LAUNCH_NOTES='/test/a '\''quoted'\'' $literal'
LAUNCH_VAULT_METADATA='/state/vault'
LAUNCH_INSTANCE_METADATA='/state/_'
LAUNCH_HOST='::'
LAUNCH_PORT='8181'
LAUNCH_PREFIX='/notes'
LAUNCH_HEALTH_HOST=''
LAUNCH_RECORDS
  check_recipe_status 0 'tagged parser accepts seven records with literal escapes' gn_parse_launch "$dir/launch" launch
  check "${launch[LAUNCH_NOTES]:-missing}" "/test/a 'quoted' \$literal" 'tagged parser decodes only the literal apostrophe escape'
  check "${launch[LAUNCH_HEALTH_HOST]-missing}" '' 'tagged parser distinguishes an empty value from an absent record'
  head -c -1 "$dir/launch" > "$dir/no-newline"
  check_recipe_status 65 'tagged parser refuses an unterminated last record' gn_parse_launch "$dir/no-newline" launch
  printf '\0' >> "$dir/launch"
  check_recipe_status 65 'tagged parser refuses bytes Bash read would discard' gn_parse_launch "$dir/launch" launch

  local metadata_dirs="'/state/globnotes' '/state/second vault'"
  fixture_v31_projection "$dir/launch-31" '' "$metadata_dirs" /state/_
  check_recipe_status 0 '3.1 parser accepts eight upstream fields and an unavailable notes root' gn_parse_launch "$dir/launch-31" launch
  check "${launch[LAUNCH_VAULT_METADATA_DIRS]-missing}" "$metadata_dirs" '3.1 metadata directory list remains an opaque quoted value'
  fixture_v31_projection "$dir/launch-31-empty" '' '' /state/_
  check_recipe_status 0 '3.1 parser accepts no available notes or metadata directories' gn_parse_launch "$dir/launch-31-empty" launch
  sed 's/^LAUNCH_HEALTH_HOST=/LAUNCH_VAULT_METADATA=/' "$dir/launch-31" > "$dir/launch-31-mixed"
  check_recipe_status 65 '3.1 parser rejects an equal-count hybrid schema' gn_parse_launch "$dir/launch-31-mixed" launch
  sed '$d' "$dir/launch-31" > "$dir/launch-31-incomplete"
  check_recipe_status 65 '3.1 parser rejects a missing field' gn_parse_launch "$dir/launch-31-incomplete" launch
  cat "$dir/launch-31" <(head -n 1 "$dir/launch-31") > "$dir/launch-31-duplicate"
  check_recipe_status 65 '3.1 parser rejects a repeated field' gn_parse_launch "$dir/launch-31-duplicate" launch

  local projection="$dir/launch-31-paths" cache_path="$dir/cache-path"
  mkdir -p "$cache_path"
  ln -s "$cache_path" "$dir/cache-alias"
  fixture_v31_projection "$projection" "$cache_path" '' /state/_
  check_recipe_status 65 '3.1 projection refuses cache equal to notes' gn_v3_paths "$projection" multi "$cache_path"
  fixture_v31_projection "$projection" "$dir/cache-alias/child" '' /state/_
  check_recipe_status 65 '3.1 projection refuses cache containing a notes alias' gn_v3_paths "$projection" multi "$cache_path"
  fixture_v31_projection "$projection" "$dir" '' /state/_
  check_recipe_status 65 '3.1 projection refuses cache inside notes' gn_v3_paths "$projection" multi "$cache_path"
  fixture_v31_projection "$projection" '' '' "$cache_path"
  check_recipe_status 65 '3.1 projection refuses cache equal to instance metadata' gn_v3_paths "$projection" multi "$cache_path"
  fixture_v31_projection "$projection" '' "'/state/first vault' '$dir/cache-alias/second vault'" /state/_
  check_recipe_status 65 '3.1 projection refuses overlap in a later metadata word' gn_v3_paths "$projection" multi "$cache_path"
  fixture_v31_projection "$projection" '' "'/state/first vault' '/state/O'\\''Brien vault'" /state/_
  check_recipe_status 65 '3.1 projection checks a decoded apostrophe and space literally' gn_v3_paths "$projection" multi "/state/O'Brien vault"
  check_recipe_status 0 '3.1 projection accepts disjoint quoted metadata paths' gn_v3_paths "$projection" multi "$cache_path"
  check_recipe_status 0 '3.1 projection accepts empty notes and metadata list' gn_v3_paths "$dir/launch-31-empty" multi "$cache_path"
  fixture_v31_projection "$projection" /opt/globnotes/node_modules '' /state/_
  check_recipe_status 65 '3.1 projection refuses notes inside code' gn_v3_paths "$projection" multi "$cache_path"
  fixture_v31_projection "$projection" /opt '' /state/_
  check_recipe_status 65 '3.1 projection refuses notes containing code' gn_v3_paths "$projection" multi "$cache_path"
  local fixed_root
  for fixed_root in /opt/globnotes-builds /etc/globnotes /var/lib/globnotes/tmp; do
    fixture_v31_projection "$projection" '' '' "$fixed_root/instance"
    check_recipe_status 65 "3.1 projection refuses instance metadata inside $fixed_root" gn_v3_paths "$projection" multi "$cache_path"
  done
  fixture_v31_projection "$projection" '' "'/state/first vault' '/opt/globnotes/second vault'" /state/_
  check_recipe_status 65 '3.1 projection refuses a later quoted metadata path inside code' gn_v3_paths "$projection" multi "$cache_path"
  fixture_v31_projection "$projection" '' "'/state/unterminated" /state/_
  check_recipe_status 65 '3.1 projection refuses an unterminated metadata word' gn_v3_paths "$projection" multi "$cache_path"
  fixture_v31_projection "$projection" '' "'/state/one'  '/state/two'" /state/_
  check_recipe_status 65 '3.1 projection refuses an extra metadata separator' gn_v3_paths "$projection" multi "$cache_path"
  fixture_v31_projection "$projection" '' "'/state/one' " /state/_
  check_recipe_status 65 '3.1 projection refuses a trailing metadata separator' gn_v3_paths "$projection" multi "$cache_path"
  fixture_v31_projection "$projection" '' "'/state/one'; '/state/two'" /state/_
  check_recipe_status 65 '3.1 projection refuses syntax outside metadata quotes' gn_v3_paths "$projection" multi "$cache_path"
  fixture_v31_projection "$projection" '' "'/state/\$(touch $dir/projection-command)'" /state/_
  check_recipe_status 0 '3.1 projection accepts command-like text inside a metadata word' gn_v3_paths "$projection" multi "$cache_path"
  check "$(test ! -e "$dir/projection-command" && printf untouched)" untouched '3.1 projection never executes metadata text'

  local digest
  digest=$(gn_v3_root_digest /notes /state/vault /state/_ /cache)
  check "$digest" "$(printf '/notes\0/state/vault\0/state/_\0/cache\0' | sha256sum | cut -d ' ' -f1)" 'root digest hashes four ordered NUL-terminated paths'
  check "$(test "$digest" != "$(gn_v3_root_digest /notes /state/_ /state/vault /cache)" && printf distinct)" distinct 'root digest distinguishes metadata roles'
  check "$(test "$(gn_v3_root_digest /a /bc /state/_ /cache)" != "$(gn_v3_root_digest /ab /c /state/_ /cache)" && printf distinct)" distinct 'root digest distinguishes path boundaries'
  printf 'UNRELATED=value\0SU_GLOBNOTES_ROOTS_SHA256=%s\0' "$digest" > "$dir/environ"
  check "$(gn_v3_read_root_digest "$dir/environ")" "$digest" 'startup digest uses the exact env record'
  printf 'SU_GLOBNOTES_ROOTS_SHA256=%s\0' "$digest" >> "$dir/environ"
  check_recipe_status 65 'startup digest rejects duplicate records even when equal' gn_v3_read_root_digest "$dir/environ"
  printf 'SU_GLOBNOTES_ROOTS_SHA256=%s' "$digest" > "$dir/environ"
  check_recipe_status 65 'startup digest rejects a record missing its NUL terminator' gn_v3_read_root_digest "$dir/environ"
  printf 'SU_GLOBNOTES_ROOTS_SHA256=bad\0' > "$dir/environ"
  check_recipe_status 65 'startup digest rejects malformed records' gn_v3_read_root_digest "$dir/environ"
  printf 'OTHER_SU_GLOBNOTES_ROOTS_SHA256=%s\0' "$digest" > "$dir/environ"
  check_recipe_status 65 'startup digest refuses an absent exact key' gn_v3_read_root_digest "$dir/environ"

  printf '/cache/../cache with spaces\0' > "$dir/cache"
  check "$(gn_read_cache "$dir/cache")" '/cache with spaces' 'cache reader canonicalizes one literal NUL-terminated path'
  printf '/cache\0/other\0' > "$dir/cache"
  check_recipe_status 65 'cache reader refuses extra records' gn_read_cache "$dir/cache"
  printf '/cache\0trailing bytes' > "$dir/cache"
  check_recipe_status 65 'cache reader refuses unterminated trailing bytes' gn_read_cache "$dir/cache"
  printf '/cache' > "$dir/cache"
  check_recipe_status 65 'cache reader requires a NUL terminator' gn_read_cache "$dir/cache"
  printf 'UNRELATED=hidden\0DENO_DIR=/var/../cache with spaces\0' > "$dir/process-env"
  check_recipe_status 0 '3.1 checks only the canonical Deno cache in an otherwise secret process environment' gn_v3_check_process_cache "$dir/process-env" '/cache with spaces'
  actual=$( (
    set -x
    gn_v3_check_process_cache "$dir/process-env" '/cache with spaces'
  ) 2>&1)
  check "$(grep -c 'UNRELATED=hidden' <<< "$actual" || true)" 0 '3.1 cache comparison never prints private environment values under tracing'
  check_recipe_status 65 '3.1 detects a running cache different from the configured path' gn_v3_check_process_cache "$dir/process-env" /another-cache
  printf 'DENO_DIR=/another-cache\0' >> "$dir/process-env"
  check_recipe_status 65 '3.1 cache check refuses duplicate process environment entries' gn_v3_check_process_cache "$dir/process-env" '/cache with spaces'
  printf 'NOT_DENO_DIR=/cache with spaces\0DENO_DIR=/cache with spaces' > "$dir/process-env"
  check_recipe_status 65 '3.1 cache check requires a complete exact process environment record' gn_v3_check_process_cache "$dir/process-env" '/cache with spaces'
  check_recipe_status 65 '3.1 cache cannot contain the code and installer scratch paths' gn_cache_root /opt
  check_recipe_status 0 '3.1 accepts the ordinary cache path independently of vault availability' gn_cache_root /var/cache/globnotes
  printf '3.0.9\n' > "$dir/VERSION"
  check "$(gn_v3_layout "$dir/VERSION")" legacy '3.0 generation uses its legacy launch proof'
  printf '3.1.1\n' > "$dir/VERSION"
  check "$(gn_v3_layout "$dir/VERSION")" multi '3.1 generation uses a cache-only process check'
  check_recipe_status 0 'v3 accepts four disjoint canonical roots' gn_v3_roots /notes /state/vault /state/_ /cache
  check_recipe_status 65 'v3 refuses nested metadata roots' gn_v3_roots /notes /state /state/_ /cache
  check_recipe_status 65 'v3 checks the second metadata root against the cache' gn_v3_roots /notes /state/vault /cache/_ /cache
  mkdir -p "$dir/state"
  ln -s "$dir/notes" "$dir/state/_"
  check_recipe_status 65 'v3 fresh roots refuse a metadata child alias' gn_v3_install_roots "$dir/notes" "$dir/state" "$dir/cache-path"
  check_recipe_status 0 'health accepts IPv6, path prefix and literal allowed Host' gn_health_authority :: 8181 /notes 'globnotes.home:8181'
  check_recipe_status 65 'health refuses an out-of-range port' gn_health_authority :: 65536 /notes ''
  check_recipe_status 65 'health refuses URL authority injection' gn_health_authority example@localhost 80 '' ''
  check_recipe_status 65 'health refuses query delimiters in prefix' gn_health_authority localhost 80 '/notes?x' ''
  check_recipe_status 65 'health refuses newline in allowed Host' gn_health_authority localhost 80 '' $'globnotes.home\nX-Other: value'
  check "$(gn_offline_input account create --password-stdin --login 'recovery account')" password 'offline parser permits reordered password-stdin flags'
  check "$(gn_offline_input account disable-totp --login recovery)" none 'offline parser admits authenticator recovery without stdin'
  check "$(gn_offline_input vault grant-admin --login recovery --vault globnotes)" vault 'offline parser admits grant-admin for the supported vault'
  check_recipe_status 65 'offline parser rejects duplicate login' gn_offline_input account disable-totp --login recovery --login other
  check_recipe_status 65 'offline parser requires stdin for reset' gn_offline_input account reset-password --login recovery
  check_recipe_status 65 'offline parser rejects a value after password-stdin' gn_offline_input account reset-password --login recovery --password-stdin fixture-secret
  check_recipe_status 65 'offline parser rejects missing login value' gn_offline_input account disable-totp --login
  check_recipe_status 65 'offline parser rejects password input for a grant' gn_offline_input vault grant-admin --login recovery --vault globnotes --password-stdin
  check_recipe_status 65 'offline parser rejects other vaults' gn_offline_input vault grant-admin --login recovery --vault other
}

fixture_v31_projection() {
  local file=$1 notes=$2 metadata_dirs=$3 instance=$4 quote="'\\''"
  cat > "$file" << RECORDS
LAUNCH_BASE='/data'
LAUNCH_NOTES='${notes//\'/$quote}'
LAUNCH_INSTANCE_METADATA='$instance'
LAUNCH_VAULT_METADATA_DIRS='${metadata_dirs//\'/$quote}'
LAUNCH_HOST='${5:-::}'
LAUNCH_PORT='${6:-8181}'
LAUNCH_PREFIX='${7-/notes}'
LAUNCH_HEALTH_HOST='${8-globnotes.home:8181}'
RECORDS
}

if [[ "${1:-}" == --native ]]; then recipe_contract; fi

make_case() {
  c="$work/$1"
  mkdir -p "$c/root"/{usr,dev,proc,source,fixture,work/tmp,etc/systemd/system,etc/globnotes,opt,root,var/cache,var/lib,sys/fs/cgroup/fixture-writers} "$c/local/bin" "$c/root/fixture/archive/source"
  # The service boundary can retain a populated group even after reporting a
  # zero MainPID. This disk fixture models that kernel-facing interface only.
  printf '42\n' > "$c/root/sys/fs/cgroup/fixture-writers/cgroup.procs"
  ln -s usr/bin "$c/root/bin"
  ln -s usr/sbin "$c/root/sbin"
  ln -s usr/lib "$c/root/lib"
  ln -s usr/lib64 "$c/root/lib64"
  cp /etc/{passwd,group,nsswitch.conf} "$c/root/etc/"
  # The framework reads os-release (architecture and distro checks).
  cp -L /etc/os-release "$c/root/etc/os-release"
  cp -a /etc/alternatives "$c/root/etc/"
  cp -a /etc/pam.d "$c/root/etc/"
  cp /etc/login.defs "$c/root/etc/"
  printf 'globnotes:x:60123:60123::/var/lib/globnotes:/usr/sbin/nologin\n' >> "$c/root/etc/passwd"
  printf 'globnotes:x:60123:\n' >> "$c/root/etc/group"
  printf '2.4.0\n' > "$c/root/fixture/archive/source/VERSION"
  printf 'FROM --platform=$BUILDPLATFORM denoland/deno:2.9.6 AS build\nFROM denoland/deno:alpine-2.9.6\n' > "$c/root/fixture/archive/source/Dockerfile"
  printf '{"nodeModulesDir":"auto"}\n' > "$c/root/fixture/archive/source/deno.json"
  printf '{}\n' > "$c/root/fixture/archive/source/deno.lock"
  mkdir -p "$c/root/fixture/archive/source"/{client,server,shared,plugins}
  printf 'new endpoint\n' > "$c/root/fixture/archive/source/server/main.ts"
  printf 'notice\n' > "$c/root/fixture/archive/source/LICENSE"
  printf 'third party\n' > "$c/root/fixture/archive/source/THIRD-PARTY-NOTICES.md"
  cp "$subject" "$c/root/fixture/subject"
  printf 'none\n' > "$c/root/fixture/fault"
  printf 'v2.4.0\n' > "$c/root/fixture/invocation-pin"
  printf 'inactive\n' > "$c/root/fixture/state"
  printf 'install\n' > "$c/root/fixture/role"
  cat > "$c/root/fixture/start-running" << 'RUNNING'
if [[ -e /fixture/was-active ]]; then
  if [[ -e /fixture/v3-update ]]; then
    fixture_start_v3 || exit $?
  else
    [[ -p /fixture/hold ]] || mkfifo /fixture/hold
    exec 9<> /fixture/hold
    mapfile -d '' -t running < /fixture/running.env0
    env -i "${running[@]}" /opt/globnotes/runtime/deno -c 'read -rt 300 -u 9' &
    printf '%s\n' "$!" > /fixture/pid
  fi
  printf 'active\n' > /fixture/state
  if [[ -f /fixture/unapplied.toml ]]; then
    cp /fixture/unapplied.toml /etc/globnotes/operator.toml
    rm /fixture/unapplied.toml
  fi
  if [[ -f /fixture/unapplied-projection ]]; then
    mv /fixture/unapplied-projection /fixture/launch-projection
  fi
  if [[ -f /fixture/unapplied.env0 ]]; then
    mv /fixture/unapplied.env0 /fixture/configured.env0
  fi
fi
RUNNING
  cat > "$c/root/fixture/deno" << 'DENO'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == --version ]]; then printf 'deno %s (stable)\n' "$(cat /fixture/pin 2>/dev/null || printf 2.9.6)"; exit; fi
if [[ "$*" == *server/config/cli.ts* && "$1" == run ]]; then
  printf '%s|%s|%s|%s|%s\n' "$PWD" "$*" "$(id -u)" "${GLOBNOTES_CONFIG-}" "${GLOBNOTES_REVISION-}" >> /fixture/projected
  [[ "$(id -u)" == 60123 && "$PWD" == /opt/globnotes && "${*: -1}" == --shell ]] || exit 89
  [[ "$(cat /fixture/fault)" != projection-error ]] || exit 79
  if [[ "$(cat VERSION)" == 3.1.* ]]; then
    cat /fixture/launch-projection31
    exit
  fi
  if [[ -n "${GLOBNOTES_CONFIG:-}" ]] && grep -Fxq 'path = "/vault/edited"' "$GLOBNOTES_CONFIG"; then
    sed "s@^LAUNCH_NOTES=.*@LAUNCH_NOTES='/vault/edited'@" /fixture/launch-projection
  elif [[ $(cat /fixture/fault) == candidate-roots && $(cat VERSION) == 3.0.1 ]]; then
    sed "s@^LAUNCH_NOTES=.*@LAUNCH_NOTES='/vault/candidate-drift'@" /fixture/launch-projection
  else
    cat /fixture/launch-projection
  fi
  exit
fi
printf '%s|%s|%s|%s\n' "$PWD" "$*" "$DENO_DIR" "$(id -u)" >> /fixture/builds
[[ "$(id -u)" != 0 ]] || exit 89
[[ -d "$DENO_DIR" && -w "$DENO_DIR" ]] || exit 88
[[ ! -e /fixture/was-active || -e /fixture/stopped ]] || exit 87
case "$(cat /fixture/fault):$*" in dependency:install*) exit 71 ;; build:task*) exit 72 ;; esac
if [[ "$1" == task ]]; then mkdir -p client/dist; printf '<html>built</html>\n' > client/dist/index.html; fi
if [[ "$1" == task && $(cat /fixture/fault) == lock-mutate ]]; then printf 'changed dependency graph\n' >> deno.lock; fi
mkdir -p node_modules
printf 'candidate metadata\n' > "$DENO_DIR/meta"
DENO
  chmod 755 "$c/root/fixture/deno"
  chmod 777 "$c/root/fixture"
  cat > "$c/root/fixture/models" << 'MODELS'
msg_info() { printf '%s\n' "$*" >> /fixture/messages; }
msg_ok() { msg_info "$@"; }
msg_warn() { msg_info "$@"; }
msg_error() { printf '%s\n' "$*" >&2; }
render_header() { :; }
header_info() { :; }
check_container_storage() { :; }
stop_spinner() { :; }
cleanup_lxc() { :; }
getent() { if [[ "$1" == hosts ]]; then return 0; fi; command getent "$@"; }
ensure_dependencies() { :; }
setup_nodejs() { :; }
setup_uv() { :; }
clone_and_deploy_gh_commit() { return 92; }
apt() { printf '%s\n' "$*" >> /fixture/apt; }
sleep() { :; }
curl() {
  local out='' format='' url='' header='' x
  while (($#)); do
    case "$1" in -o|--output) out=$2; shift ;; -w|--write-out) format=$2; shift ;; -H|--header) header=$2; shift ;; http*) url=$1 ;; esac
    shift
  done
  local fault body tag revision release_id
  fault=$(cat /fixture/fault)
  [[ "$fault" != transport ]] || return 18
  if [[ "$url" == https://fixture.invalid/misc/* ]]; then
    case "${url##*/}" in
      *.func)
        if [[ -n "$out" ]]; then cp "/source/misc/${url##*/}" "$out"; else cat "/source/misc/${url##*/}"; fi
        ;;
      lxc) printf '%s\n' 'return 65' ;; # Refresh must not enter normal bootstrap.
      *) return 86 ;;
    esac
    return
  fi
  if [[ ( "$url" == */_/api/health || "$url" == */_/api/config ) && -e /fixture/expected-health-header ]]; then
    printf '%s|%s|%s\n' "$url" "$header" "$(cat /root/.globnotes)" >> /fixture/health-context
    [[ "$header" == "$(cat /fixture/expected-health-header)" ]] || return 7
  fi
  case "$url" in
    */git/ref/tags/*)
      [[ "$fault" != ref-transport ]] || return 18
      printf 'ref\n' >> /fixture/refs
      tag=${url##*/}
      x=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
      case "$tag" in v2.3.3 | v3.0.0) x=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee ;; esac
      body="{\"ref\":\"refs/tags/$tag\",\"object\":{\"type\":\"tag\",\"sha\":\"$x\"}}"
      ;;
    */git/tags/*)
      x=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
      [[ "${url##*/}" != eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee ]] || x=dddddddddddddddddddddddddddddddddddddddd
      if [[ "$fault" == retag && $(wc -l < /fixture/refs) -gt 1 ]]; then x=cccccccccccccccccccccccccccccccccccccccc; fi
      body="{\"object\":{\"type\":\"commit\",\"sha\":\"$x\"}}"
      [[ "$fault" != peel-cycle ]] || body='{"object":{"type":"tag","sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}'
      ;;
    *'/_/api/health')
      printf '%s\n' "$url" >> /fixture/health-urls
      [[ "$fault" != v3-health ]] || return 22
      body='"OK"'
      ;;
    *'/_/api/config')
      printf '%s\n' "$url" >> /fixture/health-urls
      [[ ! -e /fixture/expected-health-url || "$url" == "$(cat /fixture/expected-health-url)" ]] || return 7
      [[ "$fault" != health && "$fault" != incomplete-restore ]] || return 22
      # Model the HTTP boundary using the actually published identity files.
      # This is not native application acceptance; the compiler remains modeled.
      tag=$(cat /opt/globnotes/VERSION)
      [[ "$fault" != wrong-version ]] || tag=3.0.1
      revision=$(sed -n 's/^GLOBNOTES_REVISION="\([0-9a-f]*\)"$/\1/p' /opt/globnotes/runtime/release.env)
      [[ "$fault" != identity ]] || revision=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
      body=$(jq -cn --arg version "$tag" --arg revision "$revision" '{version:$version,revision:$revision}')
      ;;
    *denoland/deno/releases*)
      x=$(cat /fixture/pin 2>/dev/null || printf 2.9.6)
      body="{\"tag_name\":\"v$x\",\"draft\":false,\"prerelease\":false,\"assets\":[{\"browser_download_url\":\"https://fixture.invalid/v$x/deno-x86_64-unknown-linux-gnu.zip\"}]}"
      ;;
    *'alexindigo/globnotes/releases?per_page=100&page='*)
      printf '%s\n' "$url" >> /fixture/selections
      if [[ "$url" == *'&page=2' && -e /fixture/release-list-page2 ]]; then
        body=$(cat /fixture/release-list-page2)
      elif [[ -e /fixture/release-list ]]; then
        body=$(cat /fixture/release-list)
      else
        # Shuffled, mixed majors, not a GitHub `latest` object.
        body=$(jq -nc '["v3.0.0", "v2.4.0", "v2.2", "v2.3.3", "v2.99.0-rc.1"] | to_entries | map({id:(.key+1),tag_name:.value,draft:false,prerelease:false,published_at:"2026-10-01T00:00:00Z",url:("https://api.github.com/repos/alexindigo/globnotes/releases/"+((.key+1)|tostring))})')
      fi
      ;;
    *alexindigo/globnotes/releases*)
      tag=${url##*/}
      [[ "$tag" != latest ]] || tag=v2.4.0
      release_id=240
      [[ "$tag" != v2.3.3 ]] || release_id=233
      [[ "$tag" != v2.2 ]] || release_id=400760129
      printf '%s\n' "$url" >> /fixture/selections
      body="{\"id\":$release_id,\"published_at\":\"2026-10-01T00:00:00Z\",\"url\":\"https://api.github.com/repos/alexindigo/globnotes/releases/$release_id\",\"tag_name\":\"$tag\",\"draft\":false,\"prerelease\":false,\"assets\":[]}"
      [[ "$fault" != synthesized ]] || body="{\"tag_name\":\"$tag\",\"draft\":false,\"prerelease\":false,\"assets\":[]}"
      [[ "$fault" != prerelease ]] || body=${body/\"prerelease\":false/\"prerelease\":true}
      [[ "$fault" != bad-url ]] || body=${body/releases\/$release_id/releases\/999}
      [[ "$fault" != unpublished ]] || body=${body/2026-10-01T00:00:00Z/}
      [[ "$fault" != string-id ]] || body=${body/\"id\":$release_id/\"id\":\"$release_id\"}
      # The exact release changes between selection and the downloader's lookup.
      if [[ "$fault" == deployed-release-major && -e /fixture/refs ]]; then body=${body/\"tag_name\":\"$tag\"/\"tag_name\":\"v3.0.0\"}; fi
      ;;
    *) printf 'unexpected curl %s\n' "$url" >&2; return 97 ;;
  esac
  if [[ -n "$out" ]]; then printf '%s' "$body" > "$out"; else printf '%s' "$body"; fi
  [[ -z "$format" ]] || printf 200
  return 0
}
curl_download() {
  printf '%s|%s|%s\n' "$2" "$HOME" "${var_appversion:-}" >> /fixture/downloads
  [[ "$(cat /fixture/fault)" != download ]] || return 18
  if [[ "$2" == *.zip ]]; then
    cp /fixture/deno.zip "$1"
  else
    tar -czf "$1" -C /fixture/archive source
  fi
}
timeout() {
  if [[ "$1 $2 $3" == '--kill-after=2 45 systemd-run' ]]; then shift 2; "$@"; else command timeout "$@"; fi
}
systemd-run() {
  if [[ "$*" == *server/auth/cli.ts* ]]; then
    fixture_offline_auth "$@"
  elif [[ "$*" == *server/config/cli.ts* ]]; then
    printf '%s\n' "$@" > /fixture/projection-unit
    [[ "$*" == *User=globnotes*Group=globnotes* && "$*" == *WorkingDirectory=/opt/globnotes* && "$*" == *EnvironmentFile=/etc/globnotes/env*EnvironmentFile=/opt/globnotes/runtime/release.env* && "$*" == *'server/config/cli.ts --shell'* ]] || return 77
    local -a effective
    mapfile -d '' -t effective < /fixture/configured.env0
    while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
    [[ $# -gt 1 ]] || return 77
    shift
    (cd /opt/globnotes && runuser -u globnotes -- env -i PATH=/usr/bin:/bin "${effective[@]}" "$@")
  elif [[ "$*" == *'/usr/bin/printenv --null DENO_DIR' ]]; then
    local -a effective
    mapfile -d '' -t effective < /fixture/configured.env0
    env -i "${effective[@]}" /usr/bin/printenv --null DENO_DIR
  else
    [[ "$(cat /fixture/fault)" != env-probe ]] || return 79
    cat /fixture/configured.env0
  fi
}
fixture_offline_auth() {
  printf '%s\n' "$@" > /fixture/offline-unit
  while [[ $# != 0 && "$1" != server/auth/cli.ts ]]; do shift; done
  [[ $# != 0 ]] || return 77
  shift
  case "$*" in
    'account reset-password --login recovery --password-stdin')
      cmp -s - /fixture/standin-password || return 77
      printf 'stdin matched\n' > /fixture/offline-stdin
      ;;
    'vault grant-admin --vault globnotes --login recovery')
      cmp -s - /dev/null || return 77
      ;;
    *) return 77 ;;
  esac
  printf '{"result":"committed"}\n'
}
stat() { [[ "$(cat /fixture/fault)" != stat-producer ]] || return 81; command stat "$@"; }
fixture_start_v3() {
  local main revision pid i
  local -a effective start
  mapfile -d '' -t effective < /fixture/configured.env0
  revision=$(sed -n 's/^GLOBNOTES_REVISION="\([0-9a-f]\{40\}\)"$/\1/p' /opt/globnotes/runtime/release.env) || return $?
  [[ "$revision" =~ ^[0-9a-f]{40}$ ]] || return 77
  main=$(sed -n 's/^ExecStart=//p' /etc/systemd/system/globnotes.service) || return $?
  read -r -a start <<< "$main"
  if [[ $(cat /fixture/fault) == missing-proof ]]; then
    start=("${start[@]:1}")
    for i in "${!effective[@]}"; do
      if [[ "${effective[$i]}" == SU_GLOBNOTES_ROOTS_SHA256=* ]]; then unset 'effective[i]'; fi
    done
  fi
  if [[ $(cat /fixture/fault) == candidate-cache && $(cat /opt/globnotes/VERSION) == 3.1.1 ]]; then
    for i in "${!effective[@]}"; do
      if [[ "${effective[$i]}" == DENO_DIR=* ]]; then effective[i]=DENO_DIR=/var/cache/mismatched; fi
    done
  fi
  command rm -f /fixture/ready
  (cd /opt/globnotes && exec setpriv --reuid=60123 --regid=60123 --clear-groups -- \
    env -i PATH=/usr/bin:/bin "${effective[@]}" "GLOBNOTES_REVISION=$revision" "${start[@]}") &
  pid=$!
  for ((i = 0; i < 200; i++)); do
    if [[ -f /fixture/ready && "/proc/$pid/exe" -ef /opt/globnotes/runtime/deno ]]; then
      printf '%s\n' "$pid" > /fixture/pid
      return 0
    fi
    kill -0 "$pid" 2>/dev/null || break
    /usr/bin/sleep .025
  done
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  return 77
}
systemctl() {
  printf '%s\n' "$*" >> /fixture/services
  local fault state status
  fault=$(cat /fixture/fault)
  state=$(cat /fixture/state)
  case "$*" in
    *FragmentPath*) printf '/etc/systemd/system/globnotes.service\n' ;;
    *DropInPaths*) if [[ "$fault" == drop-in ]]; then printf '/etc/systemd/system/globnotes.service.d/local.conf\n'; fi ;;
    *NeedDaemonReload*) if [[ "$fault" == reload-required ]]; then printf 'yes\n'; else printf 'no\n'; fi ;;
    *MainPID*)
      if [[ "$fault" == stopped-pid && "$state" != active ]]; then printf '42\n'
      elif [[ "$state" == active && -f /fixture/pid ]]; then cat /fixture/pid; else printf '0\n'; fi ;;
    *ControlGroup*)
      if [[ "$state" == active && -f /fixture/pid ]]; then cut -d: -f3 "/proc/$(cat /fixture/pid)/cgroup"
      elif [[ "$fault" == remaining-writer ]]; then printf '/fixture-writers\n'
      else printf '\n'; fi ;;
    *ActiveState*) printf '%s\n' "$state" ;;
    *SubState*) if [[ "$state" == active ]]; then printf running; else printf dead; fi ;;
    *is-active*) [[ "$state" == active ]] ;;
    stop*)
      if [[ -f /fixture/pid ]]; then
        kill "$(cat /fixture/pid)" 2>/dev/null || true
        wait "$(cat /fixture/pid)" 2>/dev/null || true
        command rm -f /fixture/pid
      fi
      case "$fault" in still-active) printf 'active\n' ;; stopped-failed) printf 'failed\n' ;; *) printf 'inactive\n' ;; esac > /fixture/state
      touch /fixture/stopped ;;
    start*|*--now*)
      [[ "$fault" != start || -e /fixture/start-failed ]] || { touch /fixture/start-failed; return 73; }
      if [[ -e /fixture/v3-update ]]; then fixture_start_v3 || return $?; fi
      printf 'active\n' > /fixture/state
      {
        for path in /opt/globnotes/runtime/dependency-lock /opt/globnotes/runtime/dependency-lock/deno.lock /opt/globnotes /opt/globnotes/runtime /opt/globnotes/runtime/deno /opt/globnotes/runtime/release.env /opt/globnotes/deno.lock; do
          status=0; runuser -u globnotes -- test -w "$path" || status=$?
          printf '%s=%s\n' "$path" "$status"
        done
      } > /fixture/runtime-access
      ;;
    *) return 0 ;;
  esac
}
mv() {
  case "$(cat /fixture/fault):${*: -1}" in
    publish:/opt/globnotes) [[ -e /fixture/publish-failed ]] || { touch /fixture/publish-failed; return 74; } ;;
    cache-publish:/var/cache/globnotes) [[ -e /fixture/cache-publish-failed ]] || { touch /fixture/cache-publish-failed; return 78; } ;;
    marker:/root/.globnotes) return 75 ;;
    offline-publish:/usr/local/sbin/globnotes-offline) return 82 ;;
  esac
  if [[ "$(cat /fixture/fault)" == incomplete-restore && "$*" == *retired-code* && "${*: -1}" == /opt/globnotes ]]; then return 80; fi
  command mv "$@"
}
rm() {
  if [[ "$(cat /fixture/fault)" == cleanup && "$*" == *retired* ]]; then return 76; fi
  command rm "$@"
}
export STD=''
printf '%s\n' "${var_appversion-unset}" >> /fixture/invocations
MODELS
  cat > "$c/root/fixture/launch" << 'LAUNCH'
#!/usr/bin/env bash
set -euo pipefail
run_cold_bundle() {
  local invocation_env=() bundle=$1
  shift
  [[ ! -e /fixture/invocation-pin ]] || invocation_env+=("var_appversion=$(cat /fixture/invocation-pin)")
  env -i PATH="$PATH" HOME=/root TMPDIR=/work/tmp LOCAL_IP=192.0.2.1 BUILD_LOG=/fixture/framework.log \
    DEBUG_LOGFILE=/fixture/error.log "${invocation_env[@]}" bash "$bundle" "$@"
}
fixture_source_refresh() {
  local old_pid status=0
  if [[ -e /fixture/cold-refresh ]]; then
    # Instrument only the final pipeline entry, after the actual baked core
    # has loaded. The published bytes (and its real update lock) stay intact.
    local -a options=() invocation_env=()
    [[ ! -e /fixture/cold-clean ]] || options+=(--clean)
    [[ ! -e /fixture/invocation-pin ]] || invocation_env+=("var_appversion=$(cat /fixture/invocation-pin)")
    env -i BASH_ENV=/fixture/cold-models PATH="$PATH" HOME=/root TMPDIR=/work/tmp \
      BUILD_LOG=/fixture/framework.log DEBUG_LOGFILE=/fixture/error.log "${invocation_env[@]}" /usr/bin/update "${options[@]}"
    return $?
  fi
  [[ -L /usr/bin/update ]] || ln -s /usr/local/sbin/update /usr/bin/update
  if [[ -e /fixture/hold-old ]]; then
    /usr/bin/update hold &
    old_pid=$!
    until [[ -e /fixture/old-ready ]]; do /usr/bin/sleep .02; done
  fi
  source /fixture/models
  export -f curl systemctl
  REPO_BASE=https://fixture.invalid var_lxc_tmpdir=/work/tmp bash /fixture/subject --refresh-updater || status=$?
  if [[ -v old_pid ]]; then
    touch /fixture/old-release
    wait "$old_pid"
  fi
  return "$status"
}
if [[ -e /fixture/source-refresh ]]; then fixture_source_refresh; exit $?; fi
fixture_offline_invoke() {
  local lane tool args=()
  lane=$(cat /fixture/offline-command)
  # The emitted helper ignores environment-imported shell functions. Supply
  # executable service boundaries without changing the wrapper under test.
  for tool in systemctl systemd-run; do
    printf '#!/bin/bash\nsource /fixture/models\n%s "$@"\n' "$tool" > "/usr/local/bin/$tool"
    chmod 755 "/usr/local/bin/$tool"
  done
  case "$lane" in
    active | drop-in | grant | busy | remaining-writer) args=(vault grant-admin --vault globnotes --login recovery) ;;
    reset) args=(account reset-password --login recovery --password-stdin) ;;
    argv) args=(account reset-password --login recovery --password argv-not-permitted) ;;
    *) return 77 ;;
  esac
  if [[ "$lane" == busy ]]; then
    source /source/misc/core.func
    app_maintenance_begin globnotes || return $?
  fi
  /usr/local/sbin/globnotes-offline "${args[@]}" < /fixture/standin-password
}
if [[ -e /fixture/offline-command ]]; then fixture_offline_invoke; exit $?; fi
if [[ -e /fixture/execute-persistent-update ]]; then
  # Execute the actual bundle baked in the initial host context, not a newly
  # generated hook which could accidentally lose the initial install input.
  run_cold_bundle /fixture/persistent-update
  exit $?
fi
source /source/misc/bundle.func
sed '/^source <(curl/,$d' /fixture/subject > /fixture/hooks
[[ ! -e /fixture/host-install-pin ]] || var_appversion=$(cat /fixture/host-install-pin)
source /fixture/hooks
APP=Globnotes NSAPP=globnotes REPO_BASE=offline SESSION_ID=globnotes-proof
var_lxc_tmpdir=/work/tmp
var_lxc_globnotes_index_path=$(cat /fixture/index-input)
[[ ! -e /fixture/metadata-input ]] || var_lxc_globnotes_metadata_path=$(cat /fixture/metadata-input)
mkdir -p /fixture/libs
cp /source/misc/{core,error_handler,install,tools,github,ssh-access}.func /fixture/libs/
# Only hook execution, never the node's full container setup pipeline.
role=$(cat /fixture/role)
if [[ "$role" == update ]]; then
  pipeline='source /fixture/models; source /fixture/start-running; run_update_script --clean'
  [[ ! -e /fixture/no-force ]] || pipeline='source /fixture/models; source /fixture/start-running; run_update_script'
else
  pipeline='source /fixture/models; install_script'
  [[ ! -e /fixture/conditional ]] || pipeline='source /fixture/models; if install_script; then exit 0; else exit $?; fi'
fi
_write_bundle "$role" "${role}_script" /fixture/libs --requirements "${var_cpu-}" "${var_ram-}" -- "$pipeline" > /fixture/bundle
cp /fixture/bundle /fixture/baked-bundle
if [[ -e /fixture/persist-update ]]; then
  _write_bundle update update_script /fixture/libs --requirements "${var_cpu-}" "${var_ram-}" -- 'source /fixture/models; source /fixture/start-running; run_update_script' > /fixture/persistent-update
fi
# Inputs are baked, not inherited through the execution environment.
run_cold_bundle /fixture/bundle
LAUNCH
  printf '\n' > "$c/root/fixture/index-input"
  printf 'GLOBNOTES_HOST=0.0.0.0\0GLOBNOTES_PORT=80\0GLOBNOTES_PATH=/var/lib/globnotes/notes\0DENO_DIR=/var/cache/globnotes\0' > "$c/root/fixture/configured.env0"
  # ZIP construction is tooling, not a fake release/deployment helper.
  python3 - "$c/root/fixture" << 'PY'
import pathlib, sys, zipfile
p = pathlib.Path(sys.argv[1])
with zipfile.ZipFile(p / 'deno.zip', 'w') as z:
    z.write(p / 'deno', 'deno')
PY
}

run_case() {
  rc=0
  timeout --signal=TERM --kill-after=5 35 unshare --mount --pid --fork bash "$0" --namespace "$c" > "$c/output" 2>&1 || rc=$?
}

fixture_v3_runtime() {
  local fixture="$c/root/fixture" binary="$work/deno-process"
  # Other Deno operations still use the common shell model.
  if [[ -d "$c/root/opt/globnotes/runtime" ]]; then
    install -m 755 "$binary" "$c/root/opt/globnotes/runtime/deno"
  fi
  # Put the same executable into both installed and candidate generations.
  cp "$binary" "$fixture/deno-process"
  python3 - "$fixture" << 'PY'
import pathlib, sys, zipfile
p = pathlib.Path(sys.argv[1])
with zipfile.ZipFile(p / 'deno.zip', 'w') as z:
    z.write(p / 'deno-process', 'deno')
PY
}

fixture_installed_v233() {
  printf '2.3.3\n' | tee "$c/root/opt/globnotes/VERSION" > "$c/root/root/.globnotes"
  printf 'GLOBNOTES_REVISION="dddddddddddddddddddddddddddddddddddddddd"\n' > "$c/root/opt/globnotes/runtime/release.env"
}

runtime_lock_contract() {
  local label=$1 app="$c/root/opt/globnotes"
  check "$(test -f "$app/runtime/dependency-lock/deno.lock" && cmp -s "$app/deno.lock" "$app/runtime/dependency-lock/deno.lock" && printf same || printf missing-or-changed)" same "$label runtime lock is exact released seed"
  check "$(stat -c '%u:%a' "$app/runtime/dependency-lock" 2> /dev/null || true)" 60123:750 "$label private writable lock directory"
  check "$(stat -c '%u:%a' "$app/runtime/dependency-lock/deno.lock" 2> /dev/null || true)" 60123:600 "$label initial runtime lock permissions"
  check "$(grep -c -- '--lock=/opt/globnotes/runtime/dependency-lock/deno.lock' "$c/root/etc/systemd/system/globnotes.service" || true)" 1 "$label unit selects absolute runtime lock"
  check "$(cat "$c/root/fixture/runtime-access" 2> /dev/null || true)" $'/opt/globnotes/runtime/dependency-lock=0\n/opt/globnotes/runtime/dependency-lock/deno.lock=0\n/opt/globnotes=1\n/opt/globnotes/runtime=1\n/opt/globnotes/runtime/deno=1\n/opt/globnotes/runtime/release.env=1\n/opt/globnotes/deno.lock=1' "$label native nonroot access is narrowly bounded"
  check "$(sha256sum "$app/deno.lock" | cut -d ' ' -f1)" "$(cut -d ' ' -f1 "$app/runtime/released-lock.sha256" 2> /dev/null || true)" "$label released lock hash recorded"
}

if [[ "${1:-}" == --runtime-lock-only ]]; then
  make_case lock-install
  run_case
  check "$rc" 0 'runtime lock cold install status'
  runtime_lock_contract install
  seed=$c
  make_case lock-update
  cp -a "$seed/root/opt/globnotes" "$c/root/opt/"
  cp -a "$seed/root/var/lib/globnotes" "$c/root/var/lib/"
  cp -a "$seed/root/var/cache/globnotes" "$c/root/var/cache/"
  cp -a "$seed/root/etc/globnotes/env" "$c/root/etc/globnotes/"
  cp -a "$seed/root/etc/systemd/system/globnotes.service" "$c/root/etc/systemd/system/"
  mkdir -p "$c/root/opt/globnotes-builds"
  fixture_installed_v233
  printf 'update\n' > "$c/root/fixture/role"
  run_case
  check "$rc" 0 'runtime lock cold update status'
  runtime_lock_contract update
  for role in install update; do
    make_case "lock-mutate-$role"
    if [[ "$role" == update ]]; then
      cp -a "$seed/root/opt/globnotes" "$c/root/opt/"
      cp -a "$seed/root/var/lib/globnotes" "$c/root/var/lib/"
      cp -a "$seed/root/var/cache/globnotes" "$c/root/var/cache/"
      cp -a "$seed/root/etc/globnotes/env" "$c/root/etc/globnotes/"
      cp -a "$seed/root/etc/systemd/system/globnotes.service" "$c/root/etc/systemd/system/"
      mkdir -p "$c/root/opt/globnotes-builds"
      fixture_installed_v233
      printf 'update\n' > "$c/root/fixture/role"
    fi
    printf 'lock-mutate\n' > "$c/root/fixture/fault"
    run_case
    check "$rc" 250 "$role refuses changed released lock after build"
  done
  printf 'FAILURES %s\n' "$failures"
  [[ "$failures" == 0 ]]
  exit
fi

# Establish positive consumer contracts before negative fault assertions. The
# obsolete baseline must fail these, never be implemented as a legacy branch.
for flavor in default separate literals root-level; do
  make_case "install-$flavor"
  state=/var/lib/globnotes/notes/.globnotes
  if [[ "$flavor" == separate ]]; then state='/var/lib/globnotes/app state'; fi
  if [[ "$flavor" == literals ]]; then state='/var/lib/globnotes/a "quote" \ $dollar `tick` # %'; fi
  if [[ "$flavor" == root-level ]]; then state=/globnotes-state; fi
  [[ "$flavor" == default ]] || printf '%s\n' "$state" > "$c/root/fixture/index-input"
  run_case
  check "$rc" 0 "cold install/$flavor native-Deno hook status"
  check "$(test -x "$c/root/opt/globnotes/runtime/deno" && printf yes || printf no)" yes "$flavor source-pinned runtime is published"
  check "$(test -d "$c/root$state" && printf yes || printf no)" yes "$flavor persistent state directory reaches filesystem"
  if [[ "$rc" == 0 ]]; then
    # Native parser consumes exactly the bytes generated by the actual hook.
    systemd-run --quiet --wait --pipe --collect --property=User=nobody \
      --property="EnvironmentFile=$c/root/etc/globnotes/env" \
      --property="EnvironmentFile=$c/root/opt/globnotes/runtime/release.env" /usr/bin/env -0 > "$c/decoded.env0"
    decoded=$(tr '\0' '\n' < "$c/decoded.env0" | grep '^GLOBNOTES_INDEX_PATH=' || true)
    if [[ "$flavor" == default ]]; then check "$decoded" '' 'default leaves app-native state default unset'; else check "$decoded" "GLOBNOTES_INDEX_PATH=$state" "$flavor actual systemd literal decoding"; fi
    check "$(tr '\0' '\n' < "$c/decoded.env0" | grep '^GLOBNOTES_PATH=')" 'GLOBNOTES_PATH=/var/lib/globnotes/notes' "$flavor native probe retains first EnvironmentFile"
    check "$(tr '\0' '\n' < "$c/decoded.env0" | grep '^GLOBNOTES_PORT=')" 'GLOBNOTES_PORT=80' "$flavor fresh standard-port choice remains explicit"
    check "$(tr '\0' '\n' < "$c/decoded.env0" | grep '^GLOBNOTES_REVISION=')" 'GLOBNOTES_REVISION=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb' "$flavor native probe loads generated revision last"
    check "$(cat "$c/root/root/.globnotes")" 2.4.0 "$flavor installed marker follows health"
    check "$(stat -c %u "$c/root/opt/globnotes/server/main.ts")" 0 "$flavor service cannot own code"
    check "$(stat -c %u "$c/root/opt/globnotes/client/dist/index.html")" 60123 "$flavor HTML stamping permission"
    check "$(stat -c %u "$c/root/opt/globnotes/node_modules")" 60123 "$flavor automatic dependency materialization permission"
    check "$(stat -c %u "$c/root/var/cache/globnotes")" 60123 "$flavor cache ownership"
    runtime_lock_contract "$flavor"
    check "$(grep -c '^declare -- var_lxc_globnotes_index_path=' "$c/root/fixture/baked-bundle")" 1 "$flavor override declaration is baked into real bundle"
    check "$(grep -c 'v2.9.6/deno-' "$c/root/fixture/downloads")" 1 "$flavor app override does not override dependency pin"
    check "$(test -e "$c/root/root/.deno" && printf leaked || printf isolated)" isolated "$flavor Deno helper marker stays in private HOME"
    if [[ "${1:-}" == --native ]]; then
      check "$(test ! -e "$c/local/sbin/globnotes-offline" && printf absent)" absent "fresh v2/$flavor does not install recovery"
    fi
    [[ "$flavor" != default ]] || seed=$c
  fi
done

fixture_v3_archive() {
  local archive="$c/root/fixture/archive/source"
  printf '%s\n' "$1" > "$archive/VERSION"
  mkdir -p "$archive/server/"{config,auth}
  touch "$archive/server/"{config,auth}/cli.ts
}

offline_fresh_contract() {
  local lane expected=0 unit="$c/root/fixture/offline-unit"
  check "$(stat -c '%u:%g:%a' "$c/local/sbin/globnotes-offline" 2> /dev/null || printf missing)" 0:0:700 'fresh v3 installs a root-only offline recovery command'
  printf 'fixture-stdin-not-argv\n' > "$c/root/fixture/standin-password"
  chmod 600 "$c/root/fixture/standin-password"
  for lane in active drop-in argv reset grant busy remaining-writer; do
    rm -f "$unit" "$c/root/fixture/offline-stdin"
    printf '%s\n' "$lane" > "$c/root/fixture/offline-command"
    case "$lane" in
      active | busy | remaining-writer) expected=75 ;;
      drop-in | argv) expected=65 ;;
      reset | grant) expected=0 ;;
    esac
    [[ "$lane" == active ]] || printf 'inactive\n' > "$c/root/fixture/state"
    case "$lane" in drop-in | remaining-writer) printf '%s\n' "$lane" ;; *) printf 'none\n' ;; esac > "$c/root/fixture/fault"
    run_case
    check "$rc" "$expected" "offline recovery $lane status"
    if [[ "$expected" != 0 ]]; then
      check "$(test -e "$unit" && printf reached || printf untouched)" untouched "offline recovery $lane refuses before launching auth"
      if [[ "$lane" == argv ]]; then
        check "$(grep -F 'argv-not-permitted' "$c/output" || true)" '' 'offline usage does not echo the rejected argument'
      fi
    else
      check "$(grep -Fxc '{"result":"committed"}' "$c/output" || true)" 1 "offline recovery $lane returns the CLI result"
    fi
    if [[ "$lane" == reset ]]; then
      check "$(grep -E '^--property=(User=|Group=|WorkingDirectory=|EnvironmentFile=)' "$unit" 2> /dev/null || true)" \
        $'--property=User=globnotes\n--property=Group=globnotes\n--property=WorkingDirectory=/opt/globnotes\n--property=EnvironmentFile=/etc/globnotes/env\n--property=EnvironmentFile=/opt/globnotes/runtime/release.env' 'offline CLI uses the service identity, cwd, and ordered environment files'
      check "$(grep -E '^(/opt/globnotes/runtime/deno|--cached-only|--lock=|server/auth/cli\.ts)' "$unit" 2> /dev/null || true)" \
        $'/opt/globnotes/runtime/deno\n--cached-only\n--lock=/opt/globnotes/runtime/dependency-lock/deno.lock\nserver/auth/cli.ts' 'offline CLI uses the installed Deno, runtime lock and cached tagged entry point'
      check "$(cat "$c/root/fixture/offline-stdin" 2> /dev/null || true)" 'stdin matched' 'offline CLI receives password through stdin'
      check "$(grep -Fh 'fixture-stdin-not-argv' "$unit" "$c/output" 2> /dev/null || true)" '' 'offline stdin does not appear in transient argv or output'
    fi
  done
}

fresh_v3_contract() {
  local flavor expected state actual decoded
  for flavor in default override overlap v3-health wrong-version identity; do
    make_case "install-v3-$flavor"
    rm "$c/root/fixture/invocation-pin"
    fixture_v3_archive 3.0.0
    printf 'FROM --platform=$BUILDPLATFORM denoland/deno:2.9.7 AS build\nFROM denoland/deno:alpine-2.9.7\n' > "$c/root/fixture/archive/source/Dockerfile"
    printf '2.9.7\n' > "$c/root/fixture/pin"
    printf '/old-v2-path\n' > "$c/root/fixture/index-input"
    state=/var/lib/globnotes/state expected=0
    case "$flavor" in
      override) state="/var/lib/globnotes/a 'quote' \"double\" \\ \$dollar # %" ;;
      overlap) state=/var/lib/globnotes/notes/.globnotes expected=65 ;;
      v3-health | wrong-version | identity)
        expected=22
        printf '%s\n' "$flavor" > "$c/root/fixture/fault"
        ;;
    esac
    case "$flavor" in override | overlap) printf '%s\n' "$state" > "$c/root/fixture/metadata-input" ;; esac
    run_case
    check "$rc" "$expected" "fresh default v3/$flavor status"
    case "$expected" in
      0)
        check "$(cat "$c/root/root/.globnotes" 2> /dev/null || true)" 3.0.0 "v3/$flavor marker follows health and identity"
        check "$(stat -c %u "$c/root$state" 2> /dev/null || true)" 60123 "v3/$flavor distinct persistent metadata root reaches filesystem"
        check "$(test -e "$c/root/old-v2-path" && printf reached || printf ignored)" ignored "v3/$flavor never consumes v2 state input"
        actual=$(cut -d '|' -f2 "$c/root/fixture/builds" 2> /dev/null | grep '^cache ' || true)
        check "$actual" 'cache server/main.ts server/config/cli.ts server/auth/cli.ts' "v3/$flavor caches all three tagged entrypoints"
        check "$(grep -c 'v2.9.7/deno-' "$c/root/fixture/downloads" 2> /dev/null || true)" 1 "v3/$flavor downloads Deno pinned by the selected release"
        check "$(cat "$c/root/fixture/health-urls" 2> /dev/null || true)" $'http://127.0.0.1:80/_/api/health\nhttp://127.0.0.1:80/_/api/config' "v3/$flavor checks health and exact identity at port 80"
        if [[ -f "$c/root/etc/globnotes/env" ]]; then
          systemd-run --quiet --wait --pipe --collect --property=User=nobody \
            --property="EnvironmentFile=$c/root/etc/globnotes/env" /usr/bin/env -0 > "$c/decoded.env0"
          decoded=$(tr '\0' '\n' < "$c/decoded.env0" | grep '^GLOBNOTES_' | LC_ALL=C sort)
        else
          decoded=''
        fi
        check "$decoded" "$(printf '%s\n' 'GLOBNOTES_GLOBNOTES_PATH=/var/lib/globnotes/notes' "GLOBNOTES__METADATA_PATH=$state" 'GLOBNOTES__SERVER_HOST=0.0.0.0' 'GLOBNOTES__SERVER_PORT=80')" "v3/$flavor native parser sees only v3 configuration names"
        if [[ "$flavor" == default ]]; then offline_fresh_contract; fi
        ;;
      65) check "$(test -e "$c/root/fixture/apt" && printf reached || printf untouched)" untouched 'v3 rejects the v2 nested layout before effects' ;;
      22)
        check "$(test -e "$c/root/root/.globnotes" && printf published || printf absent)" absent "v3/$flavor never publishes an unhealthy marker"
        check "$(cat "$c/root/fixture/state")" inactive "v3/$flavor stops the failed service"
        ;;
    esac
  done
}

if [[ "${1:-}" == --native ]]; then fresh_v3_contract; fi

fresh_v31_contract() {
  make_case install-v31
  fixture_v3_archive 3.1.1
  printf 'v3.1.1\n' > "$c/root/fixture/invocation-pin"
  touch "$c/root/fixture/v3-update"
  fixture_v31_projection "$c/root/fixture/launch-projection31" /var/lib/globnotes/notes \
    "'/var/lib/globnotes/state/globnotes'" /var/lib/globnotes/state/_ 0.0.0.0 80 '' ''
  fixture_v3_runtime
  run_case
  check "$rc" 0 'fresh 3.1 starts through its real launcher and upstream projection interface'
  check "$(cat "$c/root/root/.globnotes" 2> /dev/null || true)" 3.1.1 'fresh 3.1 publishes its exact healthy marker'
  check "$(cat "$c/root/fixture/startup-proof" 2> /dev/null || true)" unset 'fresh 3.1 starts without a data-root digest'
  check "$(grep -E '^GLOBNOTES_' "$c/root/etc/globnotes/env" || true)" \
    $'GLOBNOTES__SERVER_HOST="0.0.0.0"\nGLOBNOTES__SERVER_PORT="80"\nGLOBNOTES_GLOBNOTES_PATH="/var/lib/globnotes/notes"\nGLOBNOTES__METADATA_PATH="/var/lib/globnotes/state"' \
    'fresh 3.1 preserves default port, notes and state without introducing operator settings'
}

if [[ "${1:-}" == --native ]]; then fresh_v31_contract; fi

make_case canonical-code-alias
ln -s /opt/globnotes "$c/root/alias"
printf '/alias/state\n' > "$c/root/fixture/index-input"
run_case
check "$rc" 65 'canonical existing-ancestor alias into replaceable code rejected'
check "$(test -e "$c/root/fixture/apt" && printf reached || printf untouched)" untouched 'canonical alias validation precedes effects'

if [[ "${1:-}" == --baseline && -z "${seed:-}" ]]; then
  saved_subject=$subject
  subject="$ROOT/scripts/lxc/globnotes.sh"
  make_case baseline-native-seed
  run_case
  check "$rc" 0 'native reference seed for obsolete update-hook RED controls'
  [[ "$rc" != 0 ]] || seed=$c
  subject=$saved_subject
fi

# Reject unsafe roots before account/package/configuration effects.
for invalid in relative / /var/lib/globnotes/notes /var/lib/globnotes/notes/visible /opt/globnotes/state /var/cache/globnotes/state /etc/globnotes/state /opt/globnotes-builds/state $'/var/lib/bad\npath'; do
  make_case "invalid-$RANDOM"
  printf '%s\n' "$invalid" > "$c/root/fixture/index-input"
  run_case
  check "$rc" 65 "invalid state <$invalid> fails before effects"
  check "$(test -e "$c/root/fixture/apt" && printf reached || printf untouched)" untouched 'invalid input never reaches package boundary'
done

for fault in synthesized prerelease bad-url unpublished string-id transport ref-transport peel-cycle retag download dependency build lock-mutate; do
  make_case "install-fault-$fault"
  printf '%s\n' "$fault" > "$c/root/fixture/fault"
  run_case
  expected=250
  case "$fault" in transport | ref-transport) expected=18 ;; dependency) expected=71 ;; build) expected=72 ;; esac
  check "$rc" "$expected" "fresh/$fault exact checked failure"
  check "$(test -e "$c/root/root/.globnotes" && printf advanced || printf absent)" absent "fresh/$fault never advances real installed marker"
  check "$(test -e "$c/root/opt/globnotes" && printf published || printf absent)" absent "fresh/$fault never publishes failed source"
done

if [[ -n "${seed:-}" ]]; then
  current_case() {
    make_case "$1"
    cp -a "$seed/root/opt/globnotes" "$c/root/opt/"
    cp -a "$seed/root/var/lib/globnotes" "$c/root/var/lib/"
    cp -a "$seed/root/var/cache/globnotes" "$c/root/var/cache/"
    cp -a "$seed/root/etc/globnotes/env" "$c/root/etc/globnotes/"
    cp -a "$seed/root/etc/systemd/system/globnotes.service" "$c/root/etc/systemd/system/"
    mkdir -p "$c/root/opt/globnotes-builds/unknown-prior" "$c/root/var/cache/globnotes.retired.unknown"
    printf 'unknown evidence\n' > "$c/root/opt/globnotes-builds/unknown-prior/proof"
    printf 'plugin-only import\n' > "$c/root/var/cache/globnotes/plugin-import"
    printf 'old mutable metadata\n' > "$c/root/var/cache/globnotes/meta"
    printf 'old hidden source\n' > "$c/root/opt/globnotes/.obsolete-hidden"
    printf 'old endpoint\n' > "$c/root/opt/globnotes/server/deleted-endpoint.ts"
    fixture_installed_v233
    printf '{"priorPluginIntegrity":"retained"}\n' > "$c/root/opt/globnotes/runtime/dependency-lock/deno.lock"
    printf 'update\n' > "$c/root/fixture/role"
    mkdir -p "$c/source-before" "$c/cache-before"
    cp -a "$c/root/opt/globnotes/." "$c/source-before/"
    cp -a "$c/root/var/cache/globnotes/." "$c/cache-before/"
    cp -a "$c/root/etc/globnotes/env" "$c/env-before"
    cp -a "$c/root/root/.globnotes" "$c/marker-before"
  }
  preserved() {
    check "$(diff -qr "$c/source-before" "$c/root/opt/globnotes" > /dev/null && printf same || printf changed)" same "$1 byte-correct complete old source/runtime/generated env"
    check "$(diff -qr "$c/cache-before" "$c/root/var/cache/globnotes" > /dev/null && printf same || printf changed)" same "$1 old cache is isolated from failed build"
    check "$(cmp -s "$c/marker-before" "$c/root/root/.globnotes" && printf same || printf changed)" same "$1 truthful old installed marker"
    check "$(cmp -s "$c/env-before" "$c/root/etc/globnotes/env" && printf same || printf changed)" same "$1 operator env byte preservation"
    check "$(cat "$c/root/opt/globnotes/runtime/dependency-lock/deno.lock")" '{"priorPluginIntegrity":"retained"}' "$1 rollback includes prior runtime lock"
  }

  v3_update_case() {
    current_case "update-v3-$1"
    fixture_v3_archive 3.0.1
    printf 'v3.0.1\n' > "$c/root/fixture/invocation-pin"
    printf '3.0.0\n' | tee "$c/root/opt/globnotes/VERSION" > "$c/root/root/.globnotes"
    mkdir -p "$c/root/opt/globnotes/server/"{config,auth}
    touch "$c/root/opt/globnotes/server/"{config,auth}/cli.ts
    touch "$c/root/fixture/v3-update"
    gn_unit 3 > "$c/root/etc/systemd/system/globnotes.service"
    gn_write_v3_launcher "$c/root/opt/globnotes/runtime/launch"
    fixture_v3_runtime
    install -d -o 60123 -g 60123 -m 700 "$c/root/var/lib/globnotes/tmp"
    local notes="/vault/notes 'local' \$literal"
    mkdir -p "$c/root$notes" "$c/root/state/globnotes" "$c/root/state/_"
    printf 'notes\n' > "$c/root$notes/note"
    printf 'private\n' > "$c/root/state/_/proof"
    printf 'vault\n' > "$c/root/state/globnotes/proof"
    printf '%s\n' '[server]' 'port = 8181' 'host = "::"' 'pathprefix = "/notes"' 'allowedhosts = ["globnotes.home:8181"]' > "$c/root/etc/globnotes/operator.toml"
    cat > "$c/root/etc/globnotes/env" << 'V3_ENV'
GLOBNOTES_CONFIG=/etc/globnotes/operator.toml
GLOBNOTES_PATH=/old-v2-name-must-not-be-read
DENO_DIR=/var/cache/globnotes
GLOBNOTES_REVISION=operator-value-must-not-win
SU_GLOBNOTES_ROOTS_SHA256=operator-value-must-not-win
V3_ENV
    # Let systemd itself resolve EnvironmentFile syntax and override order for the
    # model; the CLI stand-in has the post-merge (TOML + env) projection only.
    systemd-run --quiet --wait --pipe --collect --property=User=nobody \
      --property="EnvironmentFile=$c/root/etc/globnotes/env" \
      --property="EnvironmentFile=$c/root/opt/globnotes/runtime/release.env" /usr/bin/env -0 > "$c/root/fixture/configured.env0"
    cat > "$c/root/fixture/launch-projection" << 'V3_PROJECTION'
LAUNCH_NOTES='/vault/notes '\''local'\'' $literal'
LAUNCH_VAULT_METADATA='/state/globnotes'
LAUNCH_INSTANCE_METADATA='/state/_'
LAUNCH_HOST='::'
LAUNCH_PORT='8181'
LAUNCH_PREFIX='/notes'
LAUNCH_HEALTH_HOST='globnotes.home:8181'
V3_PROJECTION
    printf '%s\n' 'Host: globnotes.home:8181' > "$c/root/fixture/expected-health-header"
    printf '%s\n' 'http://[::1]:8181/notes/_/api/config' > "$c/root/fixture/expected-health-url"
    cp -a "$c/root/opt/globnotes/." "$c/source-before/"
    cp -a "$c/root/etc/globnotes/env" "$c/env-before"
    cp -a "$c/root/root/.globnotes" "$c/marker-before"
  }

  frozen_refresh_contract() {
    local major installed expected
    for major in 2 3; do
      if [[ "$major" == 2 ]]; then
        current_case refresh-v2
        installed=2.3.3
      else
        v3_update_case refresh-v3
        installed=3.0.0
      fi
      rm "$c/root/fixture/invocation-pin"
      jq -nc --arg installed "v$installed" '[$installed,"v3.9.9","v2.2.0"] | unique | to_entries | map({id:(.key+1),tag_name:.value,draft:false,prerelease:false,published_at:"2026-10-01T00:00:00Z",url:("https://api.github.com/repos/alexindigo/globnotes/releases/"+((.key+1)|tostring))})' > "$c/root/fixture/release-list"
      if [[ "$major" == 3 ]]; then
        jq '[.[] | select(.tag_name != "v3.9.9")]' "$c/root/fixture/release-list" > "$c/list"
        mv "$c/list" "$c/root/fixture/release-list"
      fi
      mkdir -p "$c/local/sbin" "$c/bin-upper" "$c/bin-work"
      printf 'operator notes\n' > "$c/root/var/lib/globnotes/refresh-proof"
      cp -a "$c/root/var/lib/globnotes" "$c/data-before"
      cp -a "$c/root/etc/systemd/system/globnotes.service" "$c/unit-before"
      cat > "$c/old-update" << 'OLD_UPDATE'
#!/usr/bin/env bash
[[ ${1:-} == hold ]] || exit 66
touch /fixture/old-ready
until [[ -e /fixture/old-release ]]; do /usr/bin/sleep .02; done
OLD_UPDATE
      install -m 700 "$c/old-update" "$c/local/sbin/update"
      cat > "$c/root/fixture/cold-models" << 'COLD_MODELS'
trap 'if [[ $BASH_COMMAND == '\''run_update_script "$@"'\'' ]]; then trap - DEBUG; source /fixture/models; fi' DEBUG
COLD_MODELS
      touch "$c/root/fixture/source-refresh" "$c/root/fixture/hold-old"
      run_case
      check "$rc" 75 "v$major source refresh refuses a running legacy updater"
      check "$(grep -cF 'Pause manual and scheduled updates until updater refresh succeeds.' "$c/output" || true)" 1 "v$major source refresh explains how to drain legacy starts"
      check "$(cmp -s "$c/old-update" "$c/local/sbin/update" && printf same || printf replaced)" same "v$major busy refresh leaves old bundle intact"
      rm "$c/root/fixture/hold-old"
      run_case
      check "$rc" 0 "v$major source refresh succeeds after draining old updater"
      check "$(cmp -s "$c/old-update" "$c/local/sbin/update" && printf same || printf replaced)" replaced "v$major source refresh publishes new bytes"
      check "$(stat -c '%u:%a' "$c/local/sbin/update")" '0:700' "v$major published updater is root-only"
      check "$(readlink "$c/bin-upper/update" || true)" /usr/local/sbin/update "v$major alias resolves to published bundle"
      check "$(test ! -e "$c/root/fixture/services" && printf untouched)" untouched "v$major source refresh makes no service calls"
      check "$(test ! -e "$c/root/fixture/downloads" && printf untouched)" untouched "v$major source refresh does not download a release"
      preserved "v$major source refresh"
      check "$(diff -qr "$c/data-before" "$c/root/var/lib/globnotes" > /dev/null && printf same || printf changed)" same "v$major source refresh preserves data"
      check "$(cmp -s "$c/unit-before" "$c/root/etc/systemd/system/globnotes.service" && printf same || printf changed)" same "v$major source refresh preserves unit"
      check "$(test ! -e "$c/local/sbin/globnotes-offline" && printf absent)" absent "v$major source refresh does not install recovery"

      # The no-op and cross-major clean refusal exercise both actual cold role
      # invocations, without restoring the old shell functions or initial pin.
      touch "$c/root/fixture/cold-refresh"
      run_case
      check "$rc" 0 "refreshed cold v$major update stays on its installed line"
      if [[ "$major" == 2 ]]; then
        check "$(grep -cF 'v3.9.9 requires migration' "$c/root/fixture/messages" || true)" 1 'refreshed cold update reports v3 held back'
        check "$(test ! -e "$c/local/sbin/globnotes-offline" && printf absent)" absent 'v2 no-op does not install recovery'
      else
        check "$(stat -c '%u:%g:%a' "$c/local/sbin/globnotes-offline" 2> /dev/null || printf missing)" 0:0:700 'v3 cold no-op installs missing root-only recovery command'
      fi
      expected=v3.9.9
      [[ "$major" != 3 ]] || expected=v2.2.0
      printf '%s\n' "$expected" > "$c/root/fixture/invocation-pin"
      touch "$c/root/fixture/cold-clean"
      run_case
      check "$rc" 65 "refreshed cold v$major update --clean refuses a cross-major pin"
      check "$(grep -cF 'changing major versions requires migration' "$c/output" || true)" 1 "refreshed v$major refusal comes from major policy"
      check "$(cat "$c/root/root/.globnotes")" "$installed" "refreshed v$major cold updates preserve installed major"
      if [[ "$major" == 2 ]]; then
        rm "$c/root/fixture/invocation-pin"
        printf '%s\n' "$installed" > "$c/root/fixture/archive/source/VERSION"
        run_case
        check "$rc" 0 'refreshed cold v2 update --clean rebuilds in-line with v3 visible'
        check "$(cat "$c/root/root/.globnotes")" "$installed" 'refreshed cold v2 clean rebuild publishes v2 marker'
        check "$(tail -n 2 "$c/root/fixture/selections")" $'https://api.github.com/repos/alexindigo/globnotes/releases?per_page=100&page=1\nhttps://api.github.com/repos/alexindigo/globnotes/releases/tags/v2.3.3' 'refreshed cold v2 clean rebuild selects from the list then validates the exact Release'
      fi
    done
  }

  if [[ "${1:-}" == --native ]]; then
    frozen_refresh_contract
    documented_refresh_contract || failures=$((failures + $?))
    (
      failures=0
      refresh_source_contract
    ) || failures=$((failures + $?))
  fi

  v3_update_contract() {
    local outcome expected health_trace
    health_trace=$'http://[::1]:8181/notes/_/api/health|Host: globnotes.home:8181|3.0.0\nhttp://[::1]:8181/notes/_/api/config|Host: globnotes.home:8181|3.0.0'
    for outcome in success health still-active candidate-roots offline-publish; do
      v3_update_case "$outcome"
      expected=0
      case "$outcome" in health) expected=22 ;; still-active) expected=75 ;; candidate-roots) expected=65 ;; offline-publish) expected=82 ;; esac
      if [[ "$outcome" == offline-publish ]]; then
        mkdir -p "$c/local/sbin"
        printf 'prior helper\n' > "$c/local/sbin/globnotes-offline"
        chmod 700 "$c/local/sbin/globnotes-offline"
      fi
      printf '%s\n' "$outcome" > "$c/root/fixture/fault"
      run_case
      check "$rc" "$expected" "v3 update/$outcome gives the actual transaction status"
      check "$(test -s "$c/root/fixture/projected" && printf invoked || printf absent)" invoked "v3 update/$outcome uses installed tagged CLI as service user"
      case "$outcome" in
        success)
          check "$(cat "$c/root/root/.globnotes")" 3.0.1 'v3 successful update publishes the candidate marker'
          check "$(cat "$c/root/opt/globnotes/VERSION")" 3.0.1 'v3 successful update publishes the candidate source'
          check "$(cat "$c/root/fixture/health-context" 2> /dev/null || true)" "$health_trace" 'v3 health uses projected IPv6/prefix/Host and observes the old marker on both requests'
          check "$(cut -d '|' -f1,3-5 "$c/root/fixture/projected" 2> /dev/null | head -n 1 || true)" '/opt/globnotes|60123|/etc/globnotes/operator.toml|dddddddddddddddddddddddddddddddddddddddd' 'v3 CLI sees working directory, service uid, TOML and the generated revision last'
          check "$(cut -d '|' -f2 "$c/root/fixture/builds" 2> /dev/null | grep '^cache ' || true)" 'cache server/main.ts server/config/cli.ts server/auth/cli.ts' 'v3 candidate caches all tagged entrypoints'
          check "$(stat -c '%u:%g:%a' "$c/local/sbin/globnotes-offline" 2> /dev/null || printf missing)" 0:0:700 'v3 upgrade installs missing root-only recovery command'
          ;;
        health)
          check "$(head -n 2 "$c/root/fixture/health-context" 2> /dev/null || true)" "$health_trace" 'v3 rollback follows actual health/identity checks, not an earlier refusal'
          preserved v3-health-rollback
          check "$(test ! -e "$c/local/sbin/globnotes-offline" && printf absent)" absent 'failed v3 update does not install recovery'
          ;;
        candidate-roots)
          check "$(head -n 2 "$c/root/fixture/health-context" 2> /dev/null || true)" "$health_trace" 'v3 candidate roots mismatch is checked after both HTTP checks'
          preserved v3-candidate-roots-rollback
          ;;
        offline-publish)
          check "$(cat "$c/root/fixture/health-context" 2> /dev/null || true)" "$health_trace" 'v3 offline publication failure follows successful candidate HTTP checks'
          preserved v3-offline-publication-rollback
          check "$(cat "$c/local/sbin/globnotes-offline")" 'prior helper' 'v3 helper publication failure preserves the prior command'
          check "$(find "$c/local/sbin" -maxdepth 1 -name 'globnotes-offline.*' -print)" '' 'v3 helper publication failure removes its staging file'
          ;;
        still-active)
          check "$(test -e "$c/root/fixture/stopped" && printf attempted || printf absent)" attempted 'v3 quiescence checks the actual stop attempt'
          check "$(test -e "$c/root/fixture/builds" && printf built || printf untouched)" untouched 'v3 failed quiescence does not build or publish'
          preserved v3-quiescence
          ;;
      esac
      check "$(cat "$c/root/state/_/proof" "$c/root/state/globnotes/proof" "$c/root/vault/notes 'local' \$literal/note")" $'private\nvault\nnotes' "v3 update/$outcome leaves the persistent roots alone"
      if [[ "$outcome" != still-active ]]; then check "$(cat "$c/root/fixture/state")" inactive "v3 update/$outcome restores initially stopped service"; fi
    done

    for outcome in unknown duplicate incomplete unquoted nul oversized overlap projection-error; do
      v3_update_case "$outcome"
      case "$outcome" in
        unknown) printf "UNEXPECTED='fixture value'\n" >> "$c/root/fixture/launch-projection" ;;
        duplicate) printf "LAUNCH_PORT='8181'\n" >> "$c/root/fixture/launch-projection" ;;
        incomplete) sed -i '$d' "$c/root/fixture/launch-projection" ;;
        unquoted) sed -i "s/^LAUNCH_PORT=.*/LAUNCH_PORT=8181/" "$c/root/fixture/launch-projection" ;;
        nul) printf '\0\n' >> "$c/root/fixture/launch-projection" ;;
        oversized) printf '%65536s\n' '' >> "$c/root/fixture/launch-projection" ;;
        overlap) sed -i "s@^LAUNCH_INSTANCE_METADATA=.*@LAUNCH_INSTANCE_METADATA='/opt/globnotes/state'@" "$c/root/fixture/launch-projection" ;;
        projection-error) printf 'projection-error\n' > "$c/root/fixture/fault" ;;
      esac
      run_case
      check "$(test -s "$c/root/fixture/projected" && printf invoked || printf absent)" invoked "v3 invalid projection/$outcome exercises the CLI boundary"
      check "$(test "$rc" -ne 0 && test ! -e "$c/root/fixture/stopped" && test ! -e "$c/root/fixture/downloads" && printf refused || printf affected)" refused "v3 invalid projection/$outcome is refused before release download or stop"
    done
  }

  if [[ "${1:-}" == --native ]]; then v3_update_contract; fi

  v31_update_contract() {
    local lane expected start_version target_version marker
    for lane in transition no-op forced configured-cache candidate-cache cache-overlap reverse-pin \
      notes-in-code notes-around-code instance-in-staging instance-in-config instance-in-scratch metadata-in-code; do
      v3_update_case "$lane"
      touch "$c/root/fixture/was-active"
      start_version=3.0.0 target_version=3.1.1 expected=0
      fixture_v31_projection "$c/root/fixture/launch-projection31" '' '' /state/_
      case "$lane" in
        no-op | forced | configured-cache | cache-overlap | reverse-pin | notes-* | instance-* | metadata-in-code)
          start_version=3.1.1
          printf '%s\n' "$start_version" | tee "$c/root/opt/globnotes/VERSION" > "$c/root/root/.globnotes"
          printf 'GLOBNOTES_REVISION="%s"\n' bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb > "$c/root/opt/globnotes/runtime/release.env"
          ;;
      esac
      case "$lane" in
        no-op) touch "$c/root/fixture/no-force" ;;
        configured-cache | cache-overlap)
          local changed=/var/cache/edited
          if [[ "$lane" == cache-overlap ]]; then changed=/opt/globnotes/runtime; fi
          mkdir -p "$c/root$changed"
          sed -z "s@DENO_DIR=/var/cache/globnotes@DENO_DIR=$changed@" "$c/root/fixture/configured.env0" > "$c/root/fixture/unapplied.env0"
          expected=65
          ;;
        candidate-cache)
          printf '%s\n' "$lane" > "$c/root/fixture/fault"
          expected=65
          ;;
        reverse-pin) target_version=3.0.1 ;;
        notes-* | instance-* | metadata-in-code)
          local notes_path='' metadata_list='' instance_path=/state/_
          case "$lane" in
            notes-in-code) notes_path=/opt/globnotes/node_modules ;;
            notes-around-code) notes_path=/opt ;;
            instance-in-staging) instance_path=/opt/globnotes-builds/instance ;;
            instance-in-config) instance_path=/etc/globnotes/instance ;;
            instance-in-scratch) instance_path=/var/lib/globnotes/tmp/instance ;;
            metadata-in-code) metadata_list="'/state/first vault' '/opt/globnotes/second vault'" ;;
          esac
          fixture_v31_projection "$c/root/fixture/launch-projection31" "$notes_path" "$metadata_list" "$instance_path"
          expected=65
          ;;
      esac
      fixture_v3_archive "$target_version"
      printf 'v%s\n' "$target_version" > "$c/root/fixture/invocation-pin"
      marker=$target_version
      if [[ "$expected" != 0 ]]; then marker=$start_version; fi
      run_case
      check "$rc" "$expected" "3.1 cold update/$lane status"
      check "$(cat "$c/root/root/.globnotes")" "$marker" "3.1 cold update/$lane truthful marker"
      check "$(cat "$c/root/fixture/state")" active "3.1 cold update/$lane leaves active service running"
      check "$(cmp -s "$c/env-before" "$c/root/etc/globnotes/env" && printf same)" same "3.1 cold update/$lane preserves operator env"
      check "$(cat "$c/root/vault/notes 'local' \$literal/note" "$c/root/state/_/proof" "$c/root/state/globnotes/proof")" $'notes\nprivate\nvault' \
        "3.1 cold update/$lane preserves fixture notes and state"
      case "$lane" in
        transition | forced)
          check "$(cat "$c/root/fixture/startup-proof" 2> /dev/null || true)" unset "3.1 $lane validates a running candidate without legacy digest"
          check "$(cat "$c/root/var/cache/globnotes/plugin-import")" 'plugin-only import' "3.1 $lane carries existing cache into the candidate"
          ;;
        no-op | configured-cache | cache-overlap | notes-* | instance-* | metadata-in-code)
          check "$(test ! -e "$c/root/fixture/downloads" && test ! -e "$c/root/fixture/stopped" && printf untouched)" untouched "3.1 $lane never downloads or stops the service"
          ;;
        candidate-cache)
          preserved '3.1 wrong candidate cache rolls back earlier code, cache and marker'
          check "$(grep -cF 'candidate started with the expected paths' "$c/output" || true)" 1 '3.1 cache mismatch is checked after candidate start'
          ;;
        reverse-pin)
          check "$(cat "$c/root/fixture/startup-proof" 2> /dev/null || true)" set 'explicit 3.0 pin still requires the published legacy proof'
          ;;
      esac
    done
  }

  if [[ "${1:-}" == --native ]]; then v31_update_contract; fi

  v3_active_contract() {
    local outcome
    for outcome in unchanged edited; do
      v3_update_case "active-$outcome"
      touch "$c/root/fixture/was-active"
      if [[ "$outcome" == edited ]]; then
        mkdir -p "$c/root/vault/edited"
        cp "$c/root/etc/globnotes/operator.toml" "$c/root/fixture/unapplied.toml"
        printf '%s\n' '[globnotes]' 'path = "/vault/edited"' >> "$c/root/fixture/unapplied.toml"
      fi
      run_case
      if [[ "$outcome" == edited ]]; then
        check "$rc" 65 'v3 running with an unapplied TOML root edit refuses the update'
        check "$(grep -cF 'systemctl restart globnotes' "$c/output" || true)" 1 'v3 root drift tells the operator how to apply the edit'
        check "$(test ! -e "$c/root/fixture/stopped" && test ! -e "$c/root/fixture/downloads" && printf untouched)" untouched 'v3 root drift refuses before stop or download'
        check "$(cat "$c/root/root/.globnotes")" 3.0.0 'v3 root drift leaves the old marker'
        # A new namespace launches a new MainPID from the now-edited config.
        run_case
      fi
      check "$rc" 0 "v3 running with $outcome config applied updates"
      check "$(cat "$c/root/root/.globnotes")" 3.0.1 "v3 running/$outcome publishes the healthy marker"
      check "$(cat "$c/root/fixture/state")" active "v3 running/$outcome remains active"
    done

    local key edited
    for outcome in missing-proof vault-drift instance-drift cache-drift drop-in reload-required modified-fragment; do
      v3_update_case "active-$outcome"
      touch "$c/root/fixture/was-active"
      printf '%s\n' "$outcome" > "$c/root/fixture/fault"
      case "$outcome" in
        vault-drift | instance-drift)
          key=LAUNCH_VAULT_METADATA
          if [[ "$outcome" == instance-drift ]]; then key=LAUNCH_INSTANCE_METADATA; fi
          edited="/state/$outcome"
          mkdir -p "$c/root$edited"
          sed "s@^$key=.*@$key='$edited'@" "$c/root/fixture/launch-projection" > "$c/root/fixture/unapplied-projection"
          ;;
        cache-drift)
          mkdir -p "$c/root/var/cache/edited"
          sed -z 's@^DENO_DIR=.*@DENO_DIR=/var/cache/edited@' "$c/root/fixture/configured.env0" > "$c/root/fixture/unapplied.env0"
          ;;
        modified-fragment) printf '\n# Operator edit\n' >> "$c/root/etc/systemd/system/globnotes.service" ;;
      esac
      run_case
      check "$rc" 65 "v3 running/$outcome refuses the update"
      check "$(test -s "$c/root/fixture/pid" && printf running)" running "v3 running/$outcome reached a real MainPID"
      check "$(test ! -e "$c/root/fixture/stopped" && test ! -e "$c/root/fixture/selections" && test ! -e "$c/root/fixture/downloads" && printf untouched)" untouched "v3 running/$outcome refuses before any release lookup or stop"
      check "$(cat "$c/root/root/.globnotes")" 3.0.0 "v3 running/$outcome leaves the old marker"
    done
  }

  if [[ "${1:-}" == --native ]]; then v3_active_contract; fi

  release_line_contract() {
    current_case cross-major-pin
    printf 'v3.0.0\n' > "$c/root/fixture/invocation-pin"
    printf '3.0.0\n' > "$c/root/fixture/archive/source/VERSION"
    run_case
    check "$rc" 65 'explicit cross-major pin refused even with --clean'
    preserved cross-major-pin
    check "$(test -e "$c/root/fixture/stopped" || test -e "$c/root/fixture/downloads" || printf untouched)" untouched 'cross-major pin never stops or downloads'
    check "$(test -e "$c/root/fixture/services" || test -e "$c/root/fixture/selections" || printf untouched)" untouched 'cross-major pin never reaches systemd or GitHub'

    current_case installed-identity-mismatch
    printf '3.0.0\n' > "$c/root/opt/globnotes/VERSION"
    run_case
    check "$rc" 65 'installed VERSION and healthy marker must agree'
    check "$(test -e "$c/root/fixture/stopped" || test -e "$c/root/fixture/selections" || printf untouched)" untouched 'bad installed identity never stops or selects a release'

    current_case installed-revision-malformed
    printf 'GLOBNOTES_REVISION="bad"\n' > "$c/root/opt/globnotes/runtime/release.env"
    run_case
    check "$rc" 65 'installed identity requires a generated full commit revision'
    check "$(test -e "$c/root/fixture/services" || test -e "$c/root/fixture/selections" || printf untouched)" untouched 'malformed revision rejected before systemd or GitHub'

    for mismatch in deployed-release-major archive-version-major; do
      current_case "$mismatch"
      if [[ "$mismatch" == deployed-release-major ]]; then
        printf '%s\n' "$mismatch" > "$c/root/fixture/fault"
      else
        printf '3.0.0\n' > "$c/root/fixture/archive/source/VERSION"
      fi
      run_case
      check "$rc" 250 "$mismatch rejected at download admission"
      check "$(test -e "$c/root/fixture/stopped" || printf untouched)" untouched "$mismatch never stops the service"
      preserved "$mismatch"
    done

    current_case no-implicit-downgrade
    rm "$c/root/fixture/invocation-pin"
    jq -nc '[{id:1,tag_name:"v2.2",draft:false,prerelease:false,published_at:"2026-10-01T00:00:00Z",url:"https://api.github.com/repos/alexindigo/globnotes/releases/1"}]' > "$c/root/fixture/release-list"
    printf '2.2\n' > "$c/root/fixture/archive/source/VERSION"
    run_case
    check "$rc" 65 'default update refuses an older release list even with --clean'
    preserved no-implicit-downgrade

    current_case v2-current
    rm "$c/root/fixture/invocation-pin"
    touch "$c/root/fixture/no-force"
    jq -nc '["v3.0.0","v2.3.3"] | to_entries | map({id:(.key+1),tag_name:.value,draft:false,prerelease:false,published_at:"2026-10-01T00:00:00Z",url:("https://api.github.com/repos/alexindigo/globnotes/releases/"+((.key+1)|tostring))})' > "$c/root/fixture/release-list"
    run_case
    check "$rc" 0 'current v2 is a successful no-op with v3 available'
    check "$(grep -cF 'v3.0.0 requires migration' "$c/root/fixture/messages" || true)" 1 'current v2 explains why v3 is held back'
    check "$(test -e "$c/root/fixture/stopped" || test -e "$c/root/fixture/downloads" || printf untouched)" untouched 'v2 no-op neither stops nor downloads'
    preserved v2-current
  }
  release_line_contract
  make_case initial-choice-lifetime
  printf 'v2.3.3\n' > "$c/root/fixture/host-install-pin"
  rm "$c/root/fixture/invocation-pin"
  printf '2.3.3\n' > "$c/root/fixture/archive/source/VERSION"
  touch "$c/root/fixture/persist-update"
  run_case
  check "$rc" 0 'cold initial install honors host var_appversion v2.3.3'
  check "$(cat "$c/root/root/.globnotes")" 2.3.3 'initial version is installed, not a rewritten marker fixture'
  check "$(grep -c '^declare -- var_lxc_globnotes_initial_release=v2.3.3$' "$c/root/fixture/persistent-update")" 1 'initial-only release choice has an explicit baked name'
  update_bundle_before=$(sha256sum "$c/root/fixture/persistent-update")
  touch "$c/root/fixture/execute-persistent-update"
  printf '2.4.0\n' > "$c/root/fixture/archive/source/VERSION"
  # Page 1 is full and contains misleading higher entries; newest v2 is on page 2.
  jq -nc 'def release($id;$tag): {id:$id,tag_name:$tag,draft:false,prerelease:false,published_at:"2026-10-01T00:00:00Z",url:("https://api.github.com/repos/alexindigo/globnotes/releases/"+($id|tostring))};
    [release(300;"v3.0.0"), release(233;"v2.3.3"), (release(1;"v2.50.0")|.draft=true), (release(2;"v2.51.0")|.prerelease=true), release(3;"v2.99.0-rc.1"), (release(4;"v2.52.0")|del(.url)), (range(5;99)|release(.;"v2"))]' > "$c/root/fixture/release-list"
  printf '%s\n' '[{"id":240,"tag_name":"v2.4.0","draft":false,"prerelease":false,"published_at":"2026-10-01T00:00:00Z","url":"https://api.github.com/repos/alexindigo/globnotes/releases/240"}]' > "$c/root/fixture/release-list-page2"
  # This lifetime control uses a stopped service between invocations; running
  # process validation has its own real-exec-environment controls below.
  printf 'inactive\n' > "$c/root/fixture/state"
  run_case
  check "$rc" 0 'plain cold update succeeds without a current invocation pin'
  check "$(cat "$c/root/root/.globnotes")" 2.4.0 'initial v2.3.3 choice does not pin later latest v2.4.0 update'
  check "$(cat "$c/root/opt/globnotes/VERSION")" 2.4.0 'plain update publishes actual latest source bytes'
  check "$(grep -cF 'releases?per_page=100&page=1' "$c/root/fixture/selections" || true)" 1 'plain update resolves the complete mixed-major list'
  check "$(grep -cF 'releases?per_page=100&page=2' "$c/root/fixture/selections" || true)" 1 'plain update reaches the page with the highest stable v2'
  check "$(grep -cF 'v3.0.0 requires migration' "$c/root/fixture/messages" || true)" 1 'v2 update also reports v3 hold-back'
  mapfile -t invocation_values < "$c/root/fixture/invocations"
  check "${invocation_values[-1]}" unset 'plain update env-i contains no var_appversion override'
  printf 'v2.3.3\n' > "$c/root/fixture/invocation-pin"
  printf '2.3.3\n' > "$c/root/fixture/archive/source/VERSION"
  printf 'inactive\n' > "$c/root/fixture/state"
  run_case
  check "$rc" 0 'current invocation can explicitly select v2.3.3'
  check "$(cat "$c/root/opt/globnotes/VERSION")" 2.3.3 'explicit invocation selects the requested source version'
  check "$(grep -c 'v2.9.6/deno-' "$c/root/fixture/downloads")" 3 'initial, latest and explicit app choices keep the independent Deno pin'
  rm "$c/root/fixture/invocation-pin"
  printf '2.4.0\n' > "$c/root/fixture/archive/source/VERSION"
  printf 'inactive\n' > "$c/root/fixture/state"
  run_case
  check "$rc" 0 'subsequent unpinned invocation returns to latest'
  check "$(cat "$c/root/root/.globnotes")" 2.4.0 'explicit prior invocation does not become a permanent update pin'
  check "$(sha256sum "$c/root/fixture/persistent-update")" "$update_bundle_before" 'all update invocations use identical originally baked bundle bytes'

  # v2.2 is a genuine published stable two-part tag. These are version-shape
  # controls with a native-layout source fixture, not historical v2.2 install
  # compatibility: that old payload does not contain the current VERSION file.
  for role in install update; do
    for version_contract in exact mismatch prerelease; do
      if [[ "$role" == install ]]; then make_case "$role-two-part-$version_contract"; else current_case "$role-two-part-$version_contract"; fi
      printf 'v2.2\n' > "$c/root/fixture/invocation-pin"
      printf '2.2\n' > "$c/root/fixture/archive/source/VERSION"
      [[ "$version_contract" != mismatch ]] || printf '2.2.0\n' > "$c/root/fixture/archive/source/VERSION"
      [[ "$version_contract" != prerelease ]] || printf 'prerelease\n' > "$c/root/fixture/fault"
      run_case
      if [[ "$version_contract" == exact ]]; then
        check "$rc" 0 "$role accepts genuinely stable v2.2 tag shape with exact VERSION2.2"
        check "$(cat "$c/root/root/.globnotes" 2> /dev/null || true)" 2.2 "$role two-part release reaches installed marker consumer"
        check "$(cat "$c/root/opt/globnotes/VERSION" 2> /dev/null || true)" 2.2 "$role preserves exact two-part source VERSION"
      else
        check "$rc" 250 "$role two-part $version_contract remains rejected"
        [[ "$role" != update ]] || preserved "two-part $version_contract"
      fi
    done
  done

  current_case absent-effective-port
  sed -i '/^GLOBNOTES_PORT=/d' "$c/root/etc/globnotes/env"
  cp "$c/root/etc/globnotes/env" "$c/env-before"
  systemd-run --quiet --wait --pipe --collect --property=User=nobody \
    --property="EnvironmentFile=$c/root/etc/globnotes/env" /usr/bin/env -0 > "$c/root/fixture/configured.env0"
  check "$(tr '\0' '\n' < "$c/root/fixture/configured.env0" | grep -c '^GLOBNOTES_PORT=' || true)" 0 'native effective configuration really omits PORT'
  printf 'http://127.0.0.1:8080/_/api/config\n' > "$c/root/fixture/expected-health-url"
  run_case
  check "$rc" 0 'absent effective PORT health uses the app8080 default'
  check "$(sort -u "$c/root/fixture/health-urls")" 'http://127.0.0.1:8080/_/api/config' 'health probes only actual default8080 listener when PORT is absent'
  check "$(cat "$c/root/root/.globnotes")" 2.4.0 'app-default listener health permits truthful marker advancement'
  check "$(cmp -s "$c/env-before" "$c/root/etc/globnotes/env" && printf same || printf changed)" same 'updater does not inject fresh-install PORT80 into operator config'

  for quiescence in remaining-writer stopped-pid still-active stopped-failed; do
    current_case "quiescence-$quiescence"
    printf '%s\n' "$quiescence" > "$c/root/fixture/fault"
    run_case
    if [[ "$quiescence" == stopped-failed ]]; then
      check "$rc" 0 'failed unit with MainPID0 and empty group is quiescent'
      check "$(cat "$c/root/root/.globnotes")" 2.4.0 'empty failed-unit group permits validated publication'
    else
      check "$rc" 75 "$quiescence blocks publication after stop"
      check "$(test -e "$c/root/fixture/builds" && printf built || printf untouched)" untouched "$quiescence never starts cache-writing build"
      preserved "$quiescence"
    fi
  done
  for fault in none dependency build lock-mutate publish cache-publish start health identity marker cleanup retag synthesized bad-url unpublished string-id transport ref-transport peel-cycle env-probe stat-producer; do
    current_case "update-$fault"
    printf '%s\n' "$fault" > "$c/root/fixture/fault"
    run_case
    expected=0
    case "$fault" in dependency) expected=71 ;; build) expected=72 ;; publish) expected=74 ;; cache-publish) expected=78 ;; start) expected=73 ;; health | identity) expected=22 ;; marker) expected=75 ;; cleanup) expected=76 ;; retag | synthesized | bad-url | unpublished | string-id | peel-cycle | lock-mutate) expected=250 ;; transport | ref-transport) expected=18 ;; env-probe) expected=79 ;; stat-producer) expected=81 ;; esac
    check "$rc" "$expected" "cold update/$fault exact status"
    if [[ "$fault" == none || "$fault" == cleanup ]]; then
      runtime_lock_contract "update-$fault"
      check "$(cat "$c/root/root/.globnotes")" 2.4.0 "$fault successful publication advances marker"
      check "$(cat "$c/root/var/cache/globnotes/plugin-import")" 'plugin-only import' "$fault complete old plugin import cache survives build/publication"
      check "$(test -e "$c/root/opt/globnotes/.obsolete-hidden" && printf stale || printf absent)" absent "$fault hidden obsolete source removed"
      check "$(test -e "$c/root/opt/globnotes/server/deleted-endpoint.ts" && printf stale || printf absent)" absent "$fault deleted endpoint removed"
      check "$(cat "$c/root/fixture/state")" inactive "$fault prior stopped service restored after health"
      if [[ "$fault" == none ]]; then
        check "$(find "$c/root/opt/globnotes-builds" -mindepth 1 -maxdepth 1 -type d | wc -l)" 1 'health+marker immediately retire only this operation code/stage'
        check "$(find "$c/root/var/cache" -maxdepth 1 -name 'globnotes.retired.*' | wc -l)" 1 'health+marker immediately retire only this operation cache'
      else
        check "$(test -e "$c/root/var/lib/scripts-underground/update-pending/globnotes" && printf pending || printf cleared)" pending 'cleanup failure remains pending after healthy marker publication'
      fi
    else
      preserved "$fault"
      check "$(test -e "$c/root/var/lib/scripts-underground/update-pending/globnotes" && printf pending || printf cleared)" pending "$fault failed hook retains real framework pending flag"
    fi
    check "$(cat "$c/root/opt/globnotes-builds/unknown-prior/proof")" 'unknown evidence' "$fault unknown prior stages preserved"
  done

  current_case incomplete-restore
  printf 'incomplete-restore\n' > "$c/root/fixture/fault"
  run_case
  check "$rc" 22 'incomplete restore retains original health failure status'
  recovery=$(find "$c/root/opt/globnotes-builds" -mindepth 2 -maxdepth 2 -type d -name retired-code)
  check "$(test -n "$recovery" && diff -qr "$c/source-before" "$recovery" > /dev/null && printf same || printf lost)" same 'incomplete restore retains byte-correct old code/runtime recovery tree'
  [[ -z "$recovery" ]] || check "$(stat -c %a "${recovery%/*}/configured.env0")" 600 'retained complete environment probe is root-private after builder traversal'
  check "$(grep -c 'recovery incomplete (80)' "$c/output")" 1 'incomplete restore reports concrete failure and recovery locations'
  check "$(test -e "$c/root/var/lib/scripts-underground/update-pending/globnotes" && printf pending || printf cleared)" pending 'incomplete recovery is never success'

  for invalid in /var/lib/globnotes/notes /var/lib/globnotes/notes/visible /opt/globnotes/state /var/cache/globnotes/state /etc/globnotes/state /opt/globnotes-builds/state; do
    current_case "update-invalid-$RANDOM"
    printf 'GLOBNOTES_INDEX_PATH=%s\0' "$invalid" >> "$c/root/fixture/configured.env0"
    run_case
    check "$rc" 65 "cold update rejects overlapping state <$invalid>"
    check "$(test -e "$c/root/fixture/stopped" && printf stopped || printf untouched)" untouched 'invalid update roots never stop service'
    preserved 'update root validation'
  done

  for role in install update; do
    for source_fault in version pin-mismatch pin-ambiguous runtime-collision; do
      if [[ "$role" == update ]]; then current_case "$role-source-$source_fault"; else make_case "$role-source-$source_fault"; fi
      case "$source_fault" in
        version) printf '9.9.9\n' > "$c/root/fixture/archive/source/VERSION" ;;
        pin-mismatch) sed -i s/alpine-2.9.6/alpine-2.9.7/ "$c/root/fixture/archive/source/Dockerfile" ;;
        pin-ambiguous) printf 'FROM denoland/deno:latest\n' >> "$c/root/fixture/archive/source/Dockerfile" ;;
        runtime-collision) mkdir "$c/root/fixture/archive/source/runtime" ;;
      esac
      run_case
      expected=65
      [[ "$source_fault" != version ]] || expected=250
      check "$rc" "$expected" "$role/$source_fault selected-source contract fails closed"
      check "$(test -e "$c/root/fixture/stopped" && printf stopped || printf untouched)" untouched "$role/$source_fault validation before service stop"
      [[ "$role" != update ]] || preserved "$source_fault"
    done
  done

  # A real exec environment supplies the prior roots; only service control is
  # modeled. The old process and cache writer must be gone before cache copy.
  for running_fault in none health mismatch; do
    current_case "running-$running_fault"
    cp /usr/bin/bash "$c/root/opt/globnotes/runtime/deno"
    cp /usr/bin/bash "$c/source-before/runtime/deno"
    touch "$c/root/fixture/was-active"
    cp "$c/root/fixture/configured.env0" "$c/root/fixture/running.env0"
    if [[ "$running_fault" == mismatch ]]; then
      printf 'GLOBNOTES_INDEX_PATH=/var/lib/globnotes/unapplied\0' >> "$c/root/fixture/configured.env0"
    else printf '%s\n' "$running_fault" > "$c/root/fixture/fault"; fi
    run_case
    expected=0
    [[ "$running_fault" != health ]] || expected=22
    [[ "$running_fault" != mismatch ]] || expected=65
    check "$rc" "$expected" "prior-running/$running_fault status"
    if [[ "$running_fault" == mismatch ]]; then
      check "$(test -e "$c/root/fixture/stopped" && printf stopped || printf untouched)" untouched 'unapplied roots report before stopping'
      preserved mismatch
    else
      check "$(cat "$c/root/fixture/state")" active "$running_fault prior running state restored"
      [[ "$running_fault" != health ]] || preserved running-health
    fi
  done

  for mode in noop pending; do
    current_case "$mode"
    printf '2.4.0\n' > "$c/root/opt/globnotes/VERSION"
    printf '2.4.0\n' > "$c/root/root/.globnotes"
    printf 'GLOBNOTES_REVISION="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"\n' > "$c/root/opt/globnotes/runtime/release.env"
    cp -a "$c/root/opt/globnotes/." "$c/source-before/"
    cp -a "$c/root/root/.globnotes" "$c/marker-before"
    touch "$c/root/fixture/no-force"
    if [[ "$mode" == pending ]]; then
      mkdir -p "$c/root/var/lib/scripts-underground/update-pending"
      touch "$c/root/var/lib/scripts-underground/update-pending/globnotes"
    fi
    run_case
    check "$rc" 0 "$mode real framework update status"
    if [[ "$mode" == noop ]]; then
      check "$(test -e "$c/root/fixture/stopped" && printf stopped || printf untouched)" untouched 'no-op never stops service'
      check "$(test -e "$c/root/fixture/builds" && printf built || printf untouched)" untouched 'no-op never rebuilds'
      preserved noop
    else
      check "$(test -e "$c/root/fixture/builds" && printf built || printf untouched)" built 'real pending retry forces redeploy of same version'
    fi
    check "$(test -e "$c/root/var/lib/scripts-underground/update-pending/globnotes" && printf pending || printf cleared)" cleared "$mode success clears pending"
  done

  for pin_fault in none build; do
    current_case "pin-transition-$pin_fault"
    printf '%s\n' "$pin_fault" > "$c/root/fixture/fault"
    printf '2.9.7\n' > "$c/root/fixture/pin"
    sed -i s/2.9.6/2.9.7/g "$c/root/fixture/archive/source/Dockerfile"
    run_case
    if [[ "$pin_fault" == none ]]; then
      check "$rc" 0 'selected-source changed Deno pin publishes new runtime'
      check "$(grep -c 'v2.9.7/deno-' "$c/root/fixture/downloads")" 1 'runtime request follows changed source pin'
    else
      check "$rc" 72 'changed Deno pin build failure status'
      preserved pin-transition
    fi
  done

  current_case custom-effective-environment
  state='/var/lib/globnotes/state "quote" \ $dollar `tick` # %'
  cache='/var/cache/globnotes effective cache'
  mkdir -p "$c/root$state"
  printf 'protected state\n' > "$c/root$state/config.json"
  mv "$c/root/var/cache/globnotes" "$c/root$cache"
  # This fixture file is an operator input, written in systemd syntax. The
  # actual parser, not the focused systemd-run model, produces the consumed env.
  printf '%s\n' 'GLOBNOTES_HOST="0.0.0.0"' 'GLOBNOTES_PORT="8088"' 'GLOBNOTES_PATH_PREFIX="/my-notes"' \
    'GLOBNOTES_PATH="/var/lib/globnotes/notes"' 'DENO_DIR="/var/cache/globnotes effective cache"' \
    'GLOBNOTES_INDEX_PATH="/var/lib/globnotes/state \"quote\" \\ \$dollar \`tick\` # %"' > "$c/root/etc/globnotes/env"
  cp "$c/root/etc/globnotes/env" "$c/env-before"
  systemd-run --quiet --wait --pipe --collect --property=User=nobody \
    --property="EnvironmentFile=$c/root/etc/globnotes/env" /usr/bin/env -0 > "$c/root/fixture/configured.env0"
  run_case
  check "$rc" 0 'custom env update consumes native systemd parsed roots'
  check "$(cat "$c/root$cache/plugin-import")" 'plugin-only import' 'effective custom cache is copied, not assumed default'
  check "$(cat "$c/root$state/config.json")" 'protected state' 'literal custom persistent state untouched by publication'
  check "$(cat "$c/root/fixture/health-urls")" 'http://127.0.0.1:8088/my-notes/_/api/config' 'health uses effective host port and prefix'
  check "$(cmp -s "$c/env-before" "$c/root/etc/globnotes/env" && printf same || printf changed)" same 'update never rewrites literal operator environment'
fi

for permission in usable denied; do
  make_case "existing-$permission"
  mkdir -p "$c/root/var/lib/globnotes/notes"
  printf 'existing notes\n' > "$c/root/var/lib/globnotes/notes/existing.md"
  chmod 755 "$c/root/var/lib/globnotes" "$c/root/var/lib/globnotes/notes"
  if [[ "$permission" == usable ]]; then chown 60123:60123 "$c/root/var/lib/globnotes/notes"; fi
  before=$(stat -c '%u:%g:%a' "$c/root/var/lib/globnotes/notes")
  run_case
  if [[ "$permission" == usable ]]; then check "$rc" 0 'existing writable notes accepted'; else check "$rc" 77 'existing unwritable notes rejected with access diagnostic'; fi
  check "$(stat -c '%u:%g:%a' "$c/root/var/lib/globnotes/notes")" "$before" "$permission existing notes directory mode/owner preserved"
  check "$(stat -c %u "$c/root/var/lib/globnotes/notes/existing.md")" 0 "$permission existing note owner never recursively changed"
done
make_case conditional-unit-write
touch "$c/root/fixture/conditional"
ln -s /dev/full "$c/root/etc/systemd/system/globnotes.service"
run_case
check "$rc" 1 'conditional cold install propagates actual ENOSPC unit-file write'
check "$(test -e "$c/root/root/.globnotes" && printf advanced || printf absent)" absent 'unit write failure never advances marker'
check "$(test -e "$c/root/fixture/services" && printf reached || printf untouched)" untouched 'failed unit producer never starts service'
printf '%s failure(s); real cold bundles/release helpers/filesystem; compiler and services modeled\n' "$failures"
[[ "$failures" == 0 ]]
