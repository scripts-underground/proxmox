"""Cold Bash production settings and option construction; host commands modeled."""
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
BUILD = (ROOT / 'misc/build.func').read_text()


def function(name):
    match = re.search(r'^' + re.escape(name) + r'\(\) \{\n.*?^\}', BUILD, re.M | re.S)
    if not match:
        raise AssertionError('missing production function ' + name)
    return match[0]


def through_create_call(source):
    calls = list(re.finditer(r'^[ \t]+create_lxc_container(?=[ \t]|$)[^\n]*$', source, re.M))
    if len(calls) != 1:
        raise AssertionError('expected one create_lxc_container call inside build_container')
    return source[:calls[0].end()] + '\n}\n'


class FrameworkDeploy(unittest.TestCase):
    def setUp(self):
        self.work = tempfile.TemporaryDirectory(prefix='framework-deploy-', dir=os.environ['TMPDIR'])
        self.addCleanup(self.work.cleanup)
        self.path = Path(self.work.name)
        names = ['preflight_network_bridge', 'validate_bridge', 'base_settings',
                 'load_vars_file', 'default_var_settings', 'advanced_settings',
                 'echo_default', 'setup_script', '_sanitize_value',
                 '_is_whitelisted_key', '_load_vars_file_to_map', '_build_vars_diff',
                 '_build_current_app_vars_tmp', 'validate_hostname', 'validate_timezone',
                 'validate_mtu', 'validate_mac_address', 'validate_vlan_tag', 'validate_tags',
                 'check_storage_support', 'resolve_storage_preselect', 'preflight_template_available']
        # Optional on old source so negative controls reach the actual old owner.
        names += [n for n in ['network_bridge_inventory', 'validate_onboot',
                              'storage_row', 'template_volume_matches']
                  if re.search(r'^' + n + r'\(\)', BUILD, re.M)]
        whitelist = re.search(r'^if ! declare -p VAR_WHITELIST.*?^fi', BUILD, re.M | re.S)[0]
        # Stop at the real create call: all production admission and serialization
        # run unchanged. The recording boundary exits before post-create effects.
        construction = through_create_call(function('build_container'))
        source = '\n'.join(function(n) for n in names) + '\n' + whitelist
        source += '\n' + construction
        # Filesystem-only mapping of the defaults owner, never production logic.
        source = source.replace('/usr/local/scripts-underground', str(self.path / 'defaults-root'))
        (self.path / 'owners.sh').write_text(source)
        (self.path / 'default.vars').write_text('var_onboot=0\nvar_brg=backbone\n')
        (self.path / 'app.vars').write_text('var_onboot=0\nvar_brg=backbone\n')
        self.set_storage_inventory([('local', 'dir'), ('rootdir', 'dir')], [('archives', 'dir')])

    def set_storage_inventory(self, rootdir, vztmpl):
        for name, rows in [('rootdir', rootdir), ('vztmpl', vztmpl),
                           ('all', rootdir + vztmpl)]:
            (self.path / f'status-{name}').write_text(
                'Name Type Status Total Used Available %\n' + ''.join(
                    f'{storage} {kind} active 16777216 0 16777216 0%\n'
                    for storage, kind in rows))
        (self.path / 'storage.cfg').write_text(''.join(
            f'{kind}: {storage}\n' for storage, kind in rootdir + vztmpl))

    def run_storage_case(self, body, expected=0):
        # Real build-to-create call; stop after storage validation, before
        # cluster and archive work. Map only the native config file for main.
        creator = function('create_lxc_container').split('  # Cluster quorum (if cluster)', 1)[0]
        (self.path / 'storage-owner.sh').write_text(
            creator.replace('/etc/pve/storage.cfg', '"$CASE_ROOT/storage.cfg"') + '\n}\n')
        (self.path / 'storage-space.sh').write_text(function('validate_storage_space'))
        return self.run_case(r'''
source storage-owner.sh
source storage-space.sh
var_brg=backbone
msg_debug() { :; }
qm() { return 1; }; pct() { return 1; }
select_storage() {
  printf '%s\n' "$1" >> "$CASE_ROOT/prompts"
  case "$1" in
    template) STORAGE_RESULT=archives ;;
    container) STORAGE_RESULT=local ;;
    *) return 97 ;;
  esac
  STORAGE_INFO=fixture
}
''' + body, expected)

    def run_case(self, body, expected=0):
        (self.path / 'confirm').unlink(missing_ok=True)
        prelude = r'''
set -eo pipefail
cd "$CASE_ROOT"
source owners.sh
APP=Probe NSAPP=probe NEXTID=19091 timezone=host var_os=debian var_version=13
PVEHOST_NAME=fixture PVEVERSION=9 KERNEL_VERSION=fixture SESSION_ID=fixture
BUILD_LOG="$CASE_ROOT/build.log" REPO_BASE=https://fixture.invalid
GENERATED_OPTION=generated SSH_KEYS_FILE='' SSH_AUTHORIZED_KEY=''
LINUX_BRIDGES=backbone OVS_BRIDGES='' LINKS='backbone vmbr0 ovs-main eth0'
msg_error() { printf 'ERROR %s\n' "$*" >&2; }
msg_warn() { printf 'WARN %s\n' "$*" >&2; }
msg_info() { :; }; msg_ok() { printf 'OK %s\n' "$*"; }
preflight_pass() { printf 'INVENTORY %s\n' "$*"; }
preflight_warn() { printf 'WARN %s\n' "$*"; }
preflight_fail() { printf 'FAIL %s\n' "$*"; }
log_msg() { printf '%s\n' "$*" >> "$CASE_ROOT/settings.log"; }
log_section() { :; }; header_info_fallback() { :; }
validate_container_id() { return 0; }; is_ip_range() { return 1; }
configure_ssh_settings() { SSH=no; }
pve_check() { :; }; shell_check() { :; }; root_check() { :; }
arch_check() { :; }; ssh_check() { :; }; run_preflight() { preflight_network_bridge; }
systemctl() { return 1; }; timedatectl() { printf 'host\n'; }
pvesh() { printf '19091\n'; }; tput() { :; }
get_app_defaults_path() { printf '%s/app.vars\n' "$CASE_ROOT"; }
ensure_global_default_vars_file() { printf '%s/default.vars\n' "$CASE_ROOT"; }
choose_and_set_storage_for_file() { :; }
ensure_storage_selection_for_vars_file() { :; }; maybe_offer_save_app_defaults() { :; }
validate_storage_space() { printf '%s\n' "$*" > "$CASE_ROOT/storage-check"; }
pvesm() {
  printf '%s\n' "$*" >> "$CASE_ROOT/pvesm-calls"
  case "$*" in
    status) cat "$CASE_ROOT/status-all" ;;
    'status -content rootdir') cat "$CASE_ROOT/status-rootdir" ;;
    'status -content vztmpl') cat "$CASE_ROOT/status-vztmpl" ;;
    'status -storage '*) return 0 ;;
    *) return 97 ;;
  esac
}
ip() {
  local b
  case "$*" in
    '-o link show type bridge')
      for b in $LINUX_BRIDGES; do printf '2: %s: <BROADCAST> mtu 1500\n' "$b"; done ;;
    'link show dev '*) [[ " $LINKS " == *" $4 "* ]] ;;
    'link show '*) [[ " $LINKS " == *" $3 "* ]] ;;
    '-o link show dev '*' type bridge')
      [[ " $LINUX_BRIDGES " != *" $5 "* ]] || printf '2: %s: <BROADCAST>\n' "$5" ;;
    *) printf 'Unexpected ip: %s\n' "$*" >&2; return 97 ;;
  esac
}
ovs-vsctl() {
  case "$1" in
    list-br) for b in $OVS_BRIDGES; do printf '%s\n' "$b"; done ;;
    br-exists) [[ " $OVS_BRIDGES " == *" $2 "* ]] ;;
    *) return 97 ;;
  esac
}
execute_optional_hook() { if declare -F "$1" >/dev/null; then "$1"; fi; }
_validate_lxc_tmpdir() { :; }
create_lxc_container() {
  printf '%s\n' "$PCT_OPTIONS" > "$CASE_ROOT/options"
  printf '%s\n' "$BRG:$ONBOOT" > "$CASE_ROOT/effective"
  printf '%s\n' "$CONTAINER_STORAGE:$TEMPLATE_STORAGE" > "$CASE_ROOT/storage"
  exit 0
}
whiptail() {
  local title='' arg last='' prev='' defaultno=0
  for arg in "$@"; do
    [[ "$prev" != --title ]] || title="$arg"
    [[ "$arg" != --defaultno ]] || defaultno=1
    prev=$arg; last=$arg
  done
  printf '%s\n' "$title" >> "$CASE_ROOT/dialogs"
  case "$title" in
    'CONTAINER TYPE') printf '1' >&2 ;;
    'NETWORK BRIDGE') printf '%s' "${WIZARD_BRIDGE:-backbone}" >&2 ;;
    'IPv4 CONFIGURATION')
      if [[ "${IPV4_BACK:-0}" == 1 && ! -f "$CASE_ROOT/ipv4-back" ]]; then
        touch "$CASE_ROOT/ipv4-back"; return 1
      fi
      printf dhcp >&2 ;;
    'IPv6 CONFIGURATION') printf none >&2 ;;
    'CONTAINER AUTOSTART')
      printf '%s\n' "$*" >> "$CASE_ROOT/autostart-dialogs"
      if [[ "${WIZARD_BACK:-0}" == 1 && ! -f "$CASE_ROOT/back" ]]; then
        touch "$CASE_ROOT/back"; return 255
      fi
      if [[ "${WIZARD_VALUE:-default}" == default ]]; then return "$defaultno"; fi
      [[ "$WIZARD_VALUE" == 1 ]] ;;
    'CONFIRM SETTINGS')
      printf '%s\n' "$*" > "$CASE_ROOT/confirm"
      if [[ "${CONFIRM_BACK:-0}" == 1 && ! -f "$CASE_ROOT/confirm-back" ]]; then
        touch "$CASE_ROOT/confirm-back"; return 1
      fi ;;
    *)
      if [[ " $* " == *' --yesno '* ]]; then return "$defaultno"; fi
      if [[ " $* " == *' --inputbox '* ]]; then printf '%s' "$last" >&2; fi ;;
  esac
}
'''
        result = subprocess.run(['bash', '-c', prelude + '\n' + body],
                                env={**os.environ, 'CASE_ROOT': str(self.path)},
                                text=True, capture_output=True, timeout=30)
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def assert_options(self, onboot, bridge='backbone'):
        args = shlex.split((self.path / 'options').read_text())
        self.assertEqual(args.count('-onboot'), 1)
        self.assertEqual(args[args.index('-onboot') + 1], onboot)
        self.assertIn('bridge=' + bridge, args[args.index('-net0') + 1].split(','))

    def test_create_boundary_keeps_the_original_call(self):
        for call in ['  create_lxc_container', '  create_lxc_container || exit $?']:
            with self.subTest(call=call):
                source = f'build_container() {{\n  # create_lxc_container\n{call}\n  pct start\n}}'
                self.assertEqual(through_create_call(source), source.split('\n  pct start')[0] + '\n}\n')
        with self.assertRaises(AssertionError):
            through_create_call('build_container() {\n  # create_lxc_container\n}')

    def test_framework_guard_only_does_not_run_cases(self):
        result = subprocess.run(['bash', '-c', r'''
python3() { return 77; }
export -f python3
export SU_TEST_GUARD_ONLY=1
bash "$1"
''', 'guard-only', str(ROOT / 'tests/framework-deploy.test.sh')],
                                text=True, capture_output=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_explicit_storage_admission_preserves_effective_options(self):
        self.run_case('var_brg=backbone; var_onboot=0; var_container_storage=rootdir; '
                      'var_template_storage=archives; base_settings; build_container')
        self.assertEqual((self.path / 'storage-check').read_text().strip(), 'rootdir 4 no')
        self.assertEqual((self.path / 'storage').read_text().strip(), 'rootdir:archives')
        self.assert_options('0')

    def run_template_discovery(self, os_type, version, listing, list_status=0):
        # Run the production discovery block up to the point it selects the
        # archive, without calling PVE commands or entering the create path.
        creator = function('create_lxc_container')
        begin = creator.index('  TEMPLATE_SEARCH=')
        end = creator.index('  msg_debug "Resolved TEMPLATE_PATH=', begin)
        owners = function('_template_catalog_names') + '\n'
        if re.search(r'^template_names_matching\(\)', BUILD, re.M):
            owners += function('template_names_matching') + '\n'
        (self.path / 'discovery.sh').write_text(
            owners + 'discover_template() {\n' + creator[begin:end] + '}\n')
        (self.path / 'template-list').write_text(listing)
        pveam = self.path / 'pveam'
        pveam.write_text('''#!/usr/bin/env bash
case "$*" in
  'list archives') cat "$CASE_ROOT/template-list"; exit "$LIST_STATUS" ;;
  update) : ;;
  'available -section system') printf 'system alpine-3-default_3.1-1_amd64.tar.xz\n' ;;
  *) exit 97 ;;
esac
''')
        pveam.chmod(0o700)
        output = self.run_case(f'PCT_OSTYPE={shlex.quote(os_type)} PCT_OSVERSION={shlex.quote(version)}\n'
                               f'export LIST_STATUS={list_status}\n'
                               f'source {shlex.quote(str(ROOT / "misc/error_handler.func"))}\n' + r'''
source discovery.sh
export PATH="$CASE_ROOT:$PATH"
TEMPLATE_STORAGE=archives
pvesm() { printf '%s\n' "$2"; }
unset CTID INSTALL_LOG CONTAINER_INSTALLING DEBUG_LOGFILE _UPDATE_CLEANUP _UPDATE_PENDING_FLAG
SILENT_LOGFILE=$BUILD_LOG
printf 'synthetic template log record\n' > "$SILENT_LOGFILE"
catch_errors
discover_template 2> "$CASE_ROOT/discovery.stderr"
for template in "${LOCAL_TEMPLATES[@]}"; do printf 'local row=%s\n' "$template"; done
''')
        return output, (self.path / 'discovery.stderr').read_text()

    def test_template_cache_miss_falls_back_without_err_trap_output(self):
        for listing in ['', 'NAME SIZE\n', 'NAME SIZE\narchives:vztmpl/debian-13-standard_13-1.tar.zst 2M\n']:
            with self.subTest(listing=listing):
                output, stderr = self.run_template_discovery('alpine', '3', listing)
                self.assertEqual(output.splitlines(), [
                    'OK Template search completed',
                    'OK Template alpine-3-default_3.1-1_amd64.tar.xz [online]',
                ])
                self.assertEqual(stderr, '')

    def test_template_cache_matches_literally_and_selects_latest(self):
        output, stderr = self.run_template_discovery('debian', '1.3', '''NAME SIZE
archives:vztmpl/debian-1.3-standard_1.3-10_amd64.tar.zst 2M
archives:vztmpl/debian-13-standard_13-1_amd64.tar.zst 2M
archives:vztmpl/debian-1x3-standard_1.3-20_amd64.tar.zst 2M
archives:vztmpl/debian-1.3-default_1.3-20_amd64.tar.zst 2M
archives:vztmpl/debian-1.3-standard_1.3-2_amd64.tar.zst 2M
''')
        self.assertEqual(output.splitlines(), [
            'OK Template search completed',
            'OK Template debian-1.3-standard_1.3-10_amd64.tar.zst [local]',
            'local row=debian-1.3-standard_1.3-2_amd64.tar.zst',
            'local row=debian-1.3-standard_1.3-10_amd64.tar.zst',
        ])
        self.assertEqual(stderr, '')

    def test_template_cache_list_failure_keeps_only_partial_rows(self):
        name = 'debian-13-standard_13-1_amd64.tar.zst'
        output, stderr = self.run_template_discovery('debian', '13',
                                                     f'NAME SIZE\narchives:vztmpl/{name} 2M\n', 2)
        self.assertEqual(output.splitlines(), [
            'OK Template search completed',
            f'OK Template {name} [local]',
            f'local row={name}',
        ])
        self.assertIn('exit code 2 (', stderr)
        self.assertIn('synthetic template log record', stderr)
        self.assertIn('Full log:', stderr)

    def test_literal_storage_id_selects_its_own_type(self):
        for storage, decoy in [('local.ssd', 'localXssd'), ('a+b', 'aab')]:
            with self.subTest(storage=storage):
                self.set_storage_inventory([(decoy, 'iscsi'), (storage, 'nfs')],
                                           [('archives', 'dir')])
                calls = self.path / 'pvesm-calls'
                calls.unlink(missing_ok=True)
                output = self.run_storage_case(
                    f'var_container_storage={shlex.quote(storage)}; var_template_storage=archives; '
                    'base_settings; build_container')
                self.assertIn(f"Storage '{storage}' (nfs) validated", output)
                self.assertIn(f'status -storage {storage}', calls.read_text().splitlines())
                self.assertFalse((self.path / 'prompts').exists())

    def test_missing_explicit_storage_reports_only_eligible_ids(self):
        for kind, content, storage, available in [
            ('container', 'rootdir', 'local.ssd', 'localXssd'),
            ('container', 'rootdir', 'nope', 'local'),
            ('template', 'vztmpl', 'nope', 'local'),
        ]:
            with self.subTest(kind=kind, storage=storage):
                self.set_storage_inventory(
                    [(available if kind == 'container' else 'rootdir', 'dir')],
                    [(available if kind == 'template' else 'archives', 'dir')])
                output = self.run_storage_case(
                    f'var_{kind}_storage={shlex.quote(storage)}; base_settings; build_container', 1)
                error, = [line for line in output.splitlines() if line.startswith('ERROR ')]
                self.assertIn(f"'{storage}'", error)
                self.assertIn(f"'{content}'", error)
                self.assertTrue(error.endswith(': ' + available), error)
                self.assertFalse((self.path / 'prompts').exists())

    def test_empty_storage_requests_still_prompt(self):
        self.run_storage_case('var_container_storage=; var_template_storage=; base_settings; build_container')
        self.assertEqual((self.path / 'prompts').read_text().splitlines(), ['template', 'container'])

    def test_preflight_matches_template_storage_and_version_literally(self):
        self.set_storage_inventory([('local', 'dir')], [('tpl.a', 'dir'), ('tplXa', 'dir')])
        model = r'''
_template_catalog_names() { :; }; _template_catalog_versions() { :; }
pveam() {
  [[ "$1" == list ]] || return 97
  printf '%s\n' "$2" >> "$CASE_ROOT/template-queries"
  cat "$CASE_ROOT/volumes-$2"
}
'''
        (self.path / 'volumes-tpl.a').write_text(
            'tpl.a:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst 2M\n'
            'tpl.a:vztmpl/debian-1x3-standard_1_amd64.tar.zst 2M\n')
        (self.path / 'volumes-tplXa').write_text('tplXa:vztmpl/debian-12-standard_12_amd64.tar.zst 2M\n')
        output = self.run_case(model + 'var_version=13; preflight_template_available')
        self.assertIn('Template available locally for debian 13', output)
        self.assertEqual((self.path / 'template-queries').read_text().splitlines(), ['tpl.a'])
        with self.subTest(mismatch='version'):
            output = self.run_case(model + 'var_version=1.3; preflight_template_available')
            self.assertIn('FAIL No template found', output)
        with self.subTest(mismatch='storage'):
            (self.path / 'volumes-tpl.a').write_text('tplXa:vztmpl/debian-13-standard_13_amd64.tar.zst 2M\n')
            output = self.run_case(model + 'var_version=13; preflight_template_available')
            self.assertIn('FAIL No template found', output)

    def test_default_empty_and_explicit(self):
        for assignment, expected in [('', '1'), ('var_onboot=""', '1'),
                                     ('var_onboot=0', '0'), ('var_onboot=1', '1')]:
            with self.subTest(assignment=assignment):
                self.run_case(assignment + '\nvar_brg=backbone; base_settings; build_container')
                self.assert_options(expected)

    def test_invalid_env_stops_before_create(self):
        for value in ['2', 'yes', '01', '-1', 'false', ' 0']:
            with self.subTest(value=value):
                output = self.run_case('var_onboot=' + shlex.quote(value) +
                                       '; base_settings; build_container', 65)
                self.assertIn('var_onboot', output)
                self.assertIn('0 or 1', output)
                self.assertFalse((self.path / 'options').exists())

    def test_settings_modes_and_precedence(self):
        for mode, initial, expected in [('default', '0', '0'), ('generated', '0', '0'),
                                        ('mydefaults', '', '0'), ('mydefaults', '1', '1'),
                                        ('appdefaults', '1', '0')]:
            with self.subTest(mode=mode, initial=initial):
                assignment = 'unset var_onboot' if not initial else 'export var_onboot=' + initial
                self.run_case(assignment + '; var_brg=backbone; mode=' + mode +
                              '; setup_script; build_container')
                self.assert_options(expected)

    def test_advanced_accept_off_and_back(self):
        for initial, answer, back, expected in [('1', 'default', '0', '1'),
                                                ('0', 'default', '0', '0'),
                                                ('1', '0', '1', '0')]:
            with self.subTest(initial=initial, answer=answer):
                self.run_case(f'var_onboot={initial}; var_brg=backbone; WIZARD_VALUE={answer}; '
                              f'WIZARD_BACK={back}; CONFIRM_BACK={back}; '
                              'mode=advanced; setup_script; [[ "$var_onboot" == "$ONBOOT" ]]; build_container')
                self.assert_options(expected)
                description = 'Enabled' if expected == '1' else 'Disabled'
                self.assertIn('Autostart: ' + description, (self.path / 'confirm').read_text())
                self.assertIn('Autostart: ' + description, (self.path / 'settings.log').read_text())

    def test_run_case_records_only_latest_confirmation(self):
        self.run_case("whiptail --title 'CONFIRM SETTINGS' 'Autostart: Disabled'; "
                      "whiptail --title 'CONFIRM SETTINGS' 'Autostart: Enabled'")
        confirm = self.path / 'confirm'
        self.assertEqual(confirm.read_text(), '--title CONFIRM SETTINGS Autostart: Enabled\n')
        self.run_case(':')
        self.assertFalse(confirm.exists())

    def test_saved_zero_roundtrip_diff_and_summary(self):
        output = self.run_case(r'''
var_onboot=0 var_brg=backbone; base_settings; echo_default
saved=$(_build_current_app_vars_tmp)
grep -qx 'var_onboot=0' "$saved"
printf 'var_onboot=1\n' > old.vars
declare -A _VARS_IN
_build_vars_diff old.vars "$saved" > diff
unset var_onboot var_brg
load_vars_file "$saved" yes; base_settings; build_container
''')
        self.assertIn('Autostart: Disabled', output)
        self.assertIn('~ var_onboot', (self.path / 'diff').read_text())
        self.assert_options('0')

    def test_initial_user_defaults_include_onboot(self):
        self.run_case(r'''
rm default.vars
default_var_settings
grep -Eq '^var_onboot=1([[:space:]]|$)' "$CASE_ROOT/defaults-root/default.vars"
[[ "$ONBOOT" == 1 ]]
''')

    def test_invalid_file_warn_ignore(self):
        output = self.run_case(r'''
printf 'var_onboot=2\nvar_brg=missing\n' > invalid.vars
var_onboot=0 var_brg=backbone
load_vars_file invalid.vars yes
base_settings; build_container
''')
        self.assert_options('0')
        self.assertIn('ignoring', output)
        self.run_case("printf 'var_onboot=invalid\\n' > invalid.vars; "
                      'unset var_onboot; var_brg=backbone; load_vars_file invalid.vars; '
                      'base_settings; build_container')
        self.assert_options('1')

    def test_inventory_any_name_linux_and_ovs(self):
        output = self.run_case('OVS_BRIDGES=ovs-main; var_brg=missing; preflight_network_bridge')
        self.assertIn('backbone', output)
        self.assertIn('ovs-main', output)
        self.assertNotIn('vmbr0', output)
        self.assertNotIn('FAIL', output)
        output = self.run_case("LINUX_BRIDGES=''; OVS_BRIDGES=''; preflight_network_bridge")
        self.assertIn('inventory', output)
        self.assertNotIn('FAIL', output)

    def test_advanced_selects_ovs_without_default_substitution(self):
        self.run_case('OVS_BRIDGES=ovs-main; WIZARD_BRIDGE=ovs-main; '
                      'var_brg=backbone; mode=advanced; setup_script; build_container')
        self.assert_options('1', 'ovs-main')

    def test_advanced_empty_inventory_defers_admission_until_after_hook(self):
        settings = 'LINUX_BRIDGES=""; var_brg=backbone; mode=advanced; setup_script; '
        output = self.run_case(settings + 'build_container', 116)
        self.assertIn('Selected network bridge \'backbone\'', output)
        self.assertFalse((self.path / 'options').exists())
        self.run_case(settings + 'pre_build_script() { LINUX_BRIDGES=backbone; }; build_container')
        self.assert_options('1')

    def test_advanced_empty_inventory_back_reaches_ram(self):
        self.run_case('LINUX_BRIDGES=""; var_brg=backbone; IPV4_BACK=1; '
                      'mode=advanced; setup_script; '
                      'pre_build_script() { LINUX_BRIDGES=backbone; }; build_container')
        dialogs = (self.path / 'dialogs').read_text().splitlines()
        network = [title for title in dialogs if title in ('RAM SIZE', 'NETWORK BRIDGE', 'IPv4 CONFIGURATION')]
        self.assertEqual(network, ['RAM SIZE', 'IPv4 CONFIGURATION', 'RAM SIZE', 'IPv4 CONFIGURATION'])
        self.assert_options('1')

    def test_file_bridge_selection_and_environment_precedence(self):
        for mode, initial, bridge in [('mydefaults', '', 'backbone'),
                                      ('mydefaults', 'vmbr0', 'vmbr0'),
                                      ('appdefaults', 'vmbr0', 'backbone')]:
            with self.subTest(mode=mode, initial=initial):
                assignment = 'unset var_brg' if not initial else 'export var_brg=' + initial
                self.run_case('LINUX_BRIDGES="backbone vmbr0"; ' + assignment +
                              '; mode=' + mode + '; setup_script; build_container')
                self.assert_options('0', bridge)

    def test_creation_retries_reuse_composed_options(self):
        creator = function('create_lxc_container')
        helpers = creator[creator.index('  pkg_ver()'):creator.index('  # Required input variables')]
        retries = creator[creator.index('  # PCT_OPTIONS is now a string'):creator.index('  # Verify container exists')]
        (self.path / 'retry.sh').write_text('retry_creation() {\n' + helpers + retries + '\n}\n')
        # Actual option builder output, not a manually supplied option fixture.
        for onboot in ['0', '1']:
            self.run_case('var_onboot=' + onboot + '; var_brg=backbone; base_settings; build_container')
            for storage, route, count, status in [('remote', 'initial', 1, 0),
                                                   ('remote', 'repair', 2, 0),
                                                   ('remote', 'fallback', 3, 0),
                                                   ('remote', 'stack', 4, 0),
                                                   ('remote', 'debug', 4, 209),
                                                   ('local', 'stack', 3, 0),
                                                   ('local', 'debug', 3, 209)]:
                with self.subTest(onboot=onboot, storage=storage, route=route):
                    self.run_case(r'''
source retry.sh
msg_debug() { :; }
dpkg-query() { printf '1\n'; }
apt-cache() { printf 'Candidate: 2\n'; }
apt-get() { printf '%s\n' "$*" >> "$CASE_ROOT/package-model"; }
prompt_confirm() { return 0; }
_template_prepare_archive() { printf '%s\n' "$1" >> "$CASE_ROOT/template-model"; }
pct() {
  [[ "$1" == create ]] || return 97
  printf '%s\0' "$@" >> "$CASE_ROOT/create-argv"
  printf '\0' >> "$CASE_ROOT/create-argv"
  local attempt=0
  [[ ! -f "$CASE_ROOT/count" ]] || read -r attempt < "$CASE_ROOT/count"
  attempt=$((attempt + 1)); printf '%s\n' "$attempt" > "$CASE_ROOT/count"
  if [[ "$attempt" -lt "$SUCCEED_AT" ]]; then
    case "$RETRY_ROUTE" in
      repair) printf 'invalid template\n' ;;
      stack) printf 'unsupported template version\n' ;;
      *) printf 'fixture create failure\n' ;;
    esac
    return 1
  fi
}
rm -f "$CASE_ROOT/count" "$CASE_ROOT/create-argv"
PCT_OPTIONS=$(cat "$CASE_ROOT/options")
CTID=19091 CONTAINER_STORAGE=rootdir PCT_DISK_SIZE=4 TEMPLATE=fixture.tar.zst STD=''
''' + f'\nTEMPLATE_STORAGE={storage}; RETRY_ROUTE={route}; SUCCEED_AT={count}; retry_creation', status)
                    attempts = (self.path / 'create-argv').read_bytes().split(b'\0\0')[:-1]
                    self.assertEqual(len(attempts), count)
                    for attempt in attempts:
                        args = attempt.decode().split('\0')
                        self.assertEqual(args.count('-onboot'), 1)
                        self.assertEqual(args[args.index('-onboot') + 1], onboot)
                        self.assertIn('bridge=backbone', args[args.index('-net0') + 1].split(','))

    def test_bridge_exact_admission_and_hooks(self):
        for bridge, expected in [('backbone', 0), ('ovs-main', 0), ('missing', 116), ('eth0', 116)]:
            with self.subTest(bridge=bridge):
                options = self.path / 'options'
                options.unlink(missing_ok=True)
                output = self.run_case('LINUX_BRIDGES="backbone vmbr0"; OVS_BRIDGES=ovs-main; '
                                       'var_brg=' + bridge + '; base_settings; build_container', expected)
                self.assertIn(bridge, output)
                if expected:
                    self.assertFalse(options.exists())
                else:
                    self.assert_options('1', bridge)
        self.run_case('var_brg=vmbr0; base_settings; '
                      'pre_build_script() { BRG=backbone; ONBOOT=0; }; build_container')
        self.assert_options('0')
        (self.path / 'options').unlink()
        output = self.run_case('base_settings; pre_build_script() { BRG=missing; }; build_container', 116)
        self.assertIn('missing', output)
        self.assertFalse((self.path / 'options').exists())
        output = self.run_case('var_brg=backbone; base_settings; '
                               'pre_build_script() { ONBOOT=2; }; build_container', 65)
        self.assertIn('0 or 1', output)
        self.assertFalse((self.path / 'options').exists())


if __name__ == '__main__':
    unittest.main(verbosity=2)
