#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"
app=podman-homeassistant
hook_paths=(/var/lib/containers/storage/volumes/hass_config/_data hass)
source "$ROOT/tests/lib/runtime-hooks/homeassistant-transport.sh"

# A8 is a separate cold pass. A5/A6 retain their scoped nondefault menu model;
# these default updates use core's actual msg_menu and ordinary public grammar.
podman_update_models() {
  export PHS_SILENT=1 INSTALL_LOG="$BUILD_LOG"
  msg_info() { :; }
  msg_ok() { printf 'ok %s\n' "$*"; }
  msg_warn() { :; }
  msg_error() { printf 'error %s\n' "$*" >&2; }
  apt() { printf '%s\n' "$*" >> "$c/packages"; }
  chown() { command chown "$@"; }
  podman() {
    python3 "$c/podman-model.py" "$c" podman "$@" || return $?
    # Kill only this fixture's frozen shell, after its synchronous model exited.
    if [[ "$APP_FAULT" == interrupt-after-intent && "$1" == pull ]]; then kill -KILL "$BASHPID"; fi
  }
  systemctl() { python3 "$c/podman-model.py" "$c" systemctl "$@"; }
  jq() {
    if [[ "$APP_FAULT" == intent-read && "${!#}" == "$c/podman-state/podman-homeassistant-update.json" ]]; then return 2; fi
    command jq "$@"
  }
  printf() {
    local writer=$BASHPID destination
    if [[ "$APP_FAULT" == intent-write ]]; then
      destination=$(readlink "/proc/$writer/fd/1") || return $?
      if [[ "$destination" == "$c/podman-state/.podman-homeassistant-update."* ]]; then
        builtin printf '{"schema":'
        return 41
      fi
    fi
    builtin printf "$@"
  }
  mv() {
    local publishes=false
    if [[ "${!#}" == "$c/podman-state/podman-homeassistant-update.json" ]]; then
      publishes=true
      [[ "$APP_FAULT" != intent-rename ]] || return 42
      if [[ "$APP_FAULT" == intent-retire-rename ]]; then
        local before after
        before=$(jq '.workloads | length' "$c/podman-state/podman-homeassistant-update.json") || return $?
        after=$(jq '.workloads | length' "${@: -2:1}") || return $?
        [[ "$after" -ge "$before" ]] || return 44
      fi
      jq -c '.workloads | map(.name)' "${@: -2:1}" >> "$c/intent-publications" || return $?
    fi
    command mv "$@" || return $?
    if [[ "$publishes" == true ]]; then
      command cp -- "$c/podman-state/podman-homeassistant-update.json" "$c/intent-last-complete"
    fi
  }
  rm() {
    if [[ "${!#}" == "$c/podman-state/podman-homeassistant-update.json" ]]; then
      [[ "$APP_FAULT" != intent-unlink ]] || return 47
      printf '[]\n' >> "$c/intent-publications"
    fi
    command rm "$@"
  }
}

podman_update_model_source() {
  cat > "$c/podman-model.py" << 'PY'
import copy
import json
import os
import pathlib
import sys

c = pathlib.Path(sys.argv[1])
command, *args = sys.argv[2:]
state_path = c / 'podman.json'
intent_path = c / 'podman-state/podman-homeassistant-update.json'
old, new = '1' * 64, '2' * 64


def save(state):
    state_path.write_text(json.dumps(state))


def emit(value):
    print(json.dumps(value))


def row(name, reference, unit, index, pod='', infra=False):
    return dict(name=name, reference=reference, unit=unit, image=old,
                id=f'{index:064x}', running=True, pod=pod, infra=infra)


def setup(case):
    state = dict(containers={}, definitions={}, units={}, local={}, registry={},
                 pods={}, generation=100, case=case, effects=[], effect_runs=[],
                 pull_runs=[], admission_member='')
    names = ['homeassistant']
    if case == 'portainer':
        names = ['portainer']
    elif case == 'agent':
        names = ['portainer_agent']
    elif case in ('multiple', 'independent-pull-failure', 'two-failures', 'intent-partial-retirement', 'intent-retire-rename', 'intent-inconsistent'):
        names = ['homeassistant', 'portainer', 'portainer_agent']
    admission_case = case.startswith('admission-')
    pod_case = admission_case or case.startswith('pod-') or case in ('member-start', 'stale-member')
    if pod_case:
        names = ['member-a', 'member-b']
    if admission_case:
        names.append('independent-c')
    pod = 'a' * 64 if pod_case else ''
    owner = 'group-pod.service'
    for index, name in enumerate(names, 1):
        unit = 'portainer-agent.service' if name == 'portainer_agent' else name + '.service'
        if case == 'escaped-unit':
            unit = r'app@one\x2dtwo.service'
        reference = 'registry.invalid/' + name + ':current'
        if case == 'pod-same-reference':
            reference = 'registry.invalid/shared:current'
        item = row(name, reference, unit, index, '' if name == 'independent-c' else pod)
        if case in ('pod-owner-only', 'pod-old-objects'):
            item['unit'] = ''
        state['containers'][name] = copy.deepcopy(item)
        state['definitions'][name] = copy.deepcopy(item)
        state['local'][reference] = old
        state['registry'][reference] = old if case in ('unchanged', 'pod-unchanged') else new
        state['units'][unit] = dict(load='loaded', active='active', names=[name], pod='')
    if pod_case:
        infra = row('aaaaaaaaaaaa-infra', 'localhost/podman-pause:5.4.2', owner, 99, pod, True)
        state['containers'][infra['name']] = infra
        state['pods'][pod] = infra['id']
        members = [name for name in names if state['definitions'][name]['pod']]
        state['units'][owner] = dict(load='loaded', active='active', names=members, pod=pod)
        if case in ('admission-other-pod', 'admission-known-multi-pod'):
            # Two observed pods can share one exact owner. B's observation must
            # not establish ownership of A's otherwise unresolved pod.
            second_pod = 'b' * 64
            for source in ('containers', 'definitions'):
                state[source]['member-b']['pod'] = second_pod
            second_infra = row('bbbbbbbbbbbb-infra', 'localhost/podman-pause:5.4.2',
                               owner, 96, second_pod, True)
            state['containers'][second_infra['name']] = second_infra
            state['pods'][second_pod] = second_infra['id']
            state['units'][owner]['pods'] = [pod, second_pod]
    unrelated = row('never-selected', 'registry.invalid/unrelated:current', 'unrelated.service', 98)
    unrelated['running'] = False
    state['containers'][unrelated['name']] = unrelated
    state['units']['unrelated.service'] = dict(load='loaded', active='inactive', names=['never-selected'], pod='')
    state['local'][unrelated['reference']] = old
    state['registry'][unrelated['reference']] = new
    unchanged = row('unchanged-other', 'registry.invalid/unchanged:current', 'unchanged.service', 97)
    unchanged['running'] = case not in ('empty', 'restart-removes', 'missing-replacement')
    state['containers'][unchanged['name']] = unchanged
    state['units']['unchanged.service'] = dict(load='loaded', active='active' if unchanged['running'] else 'inactive', names=['unchanged-other'], pod='')
    state['local'][unchanged['reference']] = old
    state['registry'][unchanged['reference']] = old
    if case == 'empty':
        state['containers']['homeassistant']['running'] = False
    if case == 'saved-current' or case.startswith('intent-') or (admission_case and case.endswith('-saved')):
        if case == 'saved-current':
            state['containers']['homeassistant']['image'] = new
            state['local']['registry.invalid/homeassistant:current'] = new
        intent_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        saved_names = ['member-a', 'member-b'] if admission_case else names
        workloads = [dict(name=name, reference=state['definitions'][name]['reference'],
                          owner=owner if admission_case else state['definitions'][name]['unit'],
                          member=state['definitions'][name]['unit'] if admission_case else '')
                     for name in saved_names]
        intent = dict(schema=1, workloads=workloads)
        if case == 'intent-schema':
            intent['schema'] = 2
        elif case == 'intent-duplicate':
            intent['workloads'].append(copy.deepcopy(workloads[0]))
        elif case == 'intent-empty-array':
            intent['workloads'] = []
        elif case == 'intent-invalid-unit':
            workloads[0]['owner'] = 'a.service b.service'
        elif case == 'intent-inconsistent':
            workloads[0]['member'] = workloads[1]['member'] = 'shared-member.service'
        elif case == 'intent-conflict-reference':
            state['containers']['homeassistant']['reference'] = 'registry.invalid/changed:current'
        elif case == 'intent-conflict-owner':
            state['containers']['homeassistant']['unit'] = 'foreign.service'
            state['units']['foreign.service'] = dict(load='loaded', active='active', names=['homeassistant'], pod='')
        contents = json.dumps(intent, indent=2) if admission_case else json.dumps(intent)
        if case == 'intent-malformed':
            contents = '{"schema":'
        elif case == 'intent-empty-file':
            contents = ''
        elif case == 'intent-multiple':
            contents += '\n' + contents
        elif case == 'intent-nul':
            contents = contents.replace('homeassistant', 'home\x00assistant')
        intent_path.write_text(contents)
        intent_path.chmod(0o600)
        (c / 'intent-before').write_bytes(intent_path.read_bytes())
        if case == 'intent-symlink':
            target = c / 'foreign-intent'
            intent_path.rename(target)
            intent_path.symlink_to(target)
        elif case == 'intent-mode':
            intent_path.chmod(0o644)
        elif case == 'intent-owner':
            os.chown(intent_path, 65534, 65534)
        elif case == 'intent-parent':
            intent_path.parent.chmod(0o777)
    save(state)


def find_container(state, key):
    for item in state['containers'].values():
        if key in (item['id'], item['name']):
            return item
    return None


def recreate(state, name, fault):
    item = copy.deepcopy(state['definitions'][name])
    state['generation'] += 1
    item['id'] = f'{state["generation"]:064x}'
    item['image'] = state['local'][item['reference']]
    if fault in ('old-image', 'pod-old-objects'):
        item['image'] = old
    if fault == 'stopped-replacement':
        item['running'] = False
    state['containers'][name] = item


def podman(state, argv, fault):
    if argv == ['ps', '-q']:
        items = [item for item in state['containers'].values() if item['running']]
        if state['case'] == 'pod-infra-first':
            items.sort(key=lambda item: not item['infra'])
        elif state['case'] == 'pod-infra-middle':
            items.sort(key=lambda item: 1 if item['infra'] else (0 if item['name'] == 'member-a' else 2))
        if state['case'].startswith('admission-'):
            if state['case'].endswith('-late'):
                items.sort(key=lambda item: item['name'] == 'member-a')
            if state['case'].startswith('admission-unknown-owner') or state['case'] == 'admission-other-pod':
                # No enumerated infra observation supplies A's missing owner.
                items = [item for item in items if not (item['infra'] and item['pod'] == 'a' * 64)]
        print('\n'.join(item['id'] for item in items))
        return 17 if fault == 'enumeration' else 0
    if argv[:3] == ['container', 'exists', '--'] and len(argv) == 4:
        if fault == 'exists-query':
            return 125
        return 0 if find_container(state, argv[3]) else 1
    if argv[:3] == ['pod', 'inspect', '--format']:
        assert argv[3:5] == ['{{json .InfraContainerID}}', '--'] and len(argv) == 6
        if fault == 'pod-query':
            return 21
        if ((fault in ('admission-owner', 'admission-owner-saved', 'admission-owner-late', 'admission-known-multi-pod')
             and state['admission_member'] == 'member-a')
                or fault in ('admission-infra-owner', 'admission-unknown-owner', 'admission-unknown-owner-saved')
                or (fault == 'admission-other-pod' and argv[5] == 'a' * 64)):
            return 21
        emit('' if fault == 'pod-missing-infra' else state['pods'].get(argv[5], ''))
        return 0
    if argv[:2] == ['pull', '--'] and len(argv) == 3:
        reference = argv[2]
        state['pull_runs'].append([fault, reference])
        assert reference in state['registry'], 'infra/unselected image pull'
        intent = json.loads(intent_path.read_text())
        assert any(item['reference'] == reference for item in intent['workloads'])
        assert intent_path.stat().st_uid == 0 and intent_path.stat().st_mode & 0o777 == 0o600
        if fault == 'interrupt-after-intent':
            return 0
        if fault == 'pull' or (fault in ('independent-pull-failure', 'two-failures') and '/homeassistant:' in reference):
            return 23
        state['local'][reference] = state['registry'][reference]
        return 0
    if argv[:2] == ['inspect', '--type'] and len(argv) == 7 and argv[3] == '--format' and argv[5] == '--':
        kind, template, key = argv[2], argv[4], argv[6]
        if kind == 'image':
            assert template == '{{json .Id}}'
            if fault == 'image-query':
                return 29
            emit('invalid' if fault == 'image-malformed' else 'sha256:' + state['local'][key])
            return 0
        assert kind == 'container'
        assert '.Config.Image' in template and '.IsInfra' in template and 'PODMAN_SYSTEMD_UNIT' in template
        assert '.Config.Env' not in template and '{{json .}}' not in template
        item = find_container(state, key)
        if item is None:
            return 125
        if not item['infra']:
            state['admission_member'] = item['name'] if key == item['id'] else ''
        if fault.startswith('admission-inspection') and item['name'] == 'member-a' and key == item['id']:
            return 19
        if fault == 'inspection' or (fault == 'readback-query' and state['effects']):
            return 19
        projection = {key: value for key, value in item.items() if key != 'id'}
        if fault.startswith('admission-malformed') and item['name'] == 'member-a' and key == item['id']:
            projection['infra'] = 'false'
        if item['infra'] and ((fault == 'admission-contradiction' and state['admission_member'] == 'member-b')
                              or (fault == 'admission-contradiction-late' and state['admission_member'] == 'member-a')):
            projection['unit'] = 'contradictory-pod.service'
        if fault == 'admission-nonpod-owner' and item['name'] == 'independent-c':
            projection['unit'] = ''
        if not item['infra']:
            if fault == 'absent-label':
                projection['unit'] = ''
            elif fault == 'glob-label':
                projection['unit'] = '*.service'
            elif fault == 'newline-label':
                projection['unit'] += '\n'
            elif fault == 'malformed-boolean':
                projection['infra'] = 'false'
            elif fault == 'container-name-empty':
                projection['name'] = ''
            elif fault == 'container-reference-empty':
                projection['reference'] = ''
            elif fault == 'container-image-invalid':
                projection['image'] = 'not-an-image-id'
            elif fault == 'changed-owner' and state['effects']:
                projection['unit'] = 'foreign.service'
            elif fault == 'pre-restart-change' and state['local'][item['reference']] == new:
                projection['reference'] = 'registry.invalid/changed:current'
        emit(projection)
        return 0
    raise AssertionError(('unexpected Podman argv', argv))


def systemctl(state, argv, fault):
    if argv[:1] == ['show']:
        assert len(argv) == 5 and argv[2:4] == ['--value', '--']
        if fault == 'unit-query':
            return 31
        property_name = argv[1].removeprefix('--property=')
        assert property_name in ('LoadState', 'ActiveState')
        unit = state['units'].get(argv[4], dict(load='not-found', active='inactive'))
        if property_name == 'LoadState':
            print('not-found' if fault == 'unloaded-owner' else unit['load'])
        else:
            inactive = (fault == 'stale-member' and argv[4] == 'member-a.service') or (fault == 'active-readback' and state['effects'])
            print('inactive' if inactive else unit['active'])
        return 0
    assert len(argv) == 3 and argv[1] == '--' and argv[0] in ('restart', 'start')
    action, _, unit_name = argv
    unit = state['units'][unit_name]
    state['effects'].append([action, unit_name])
    state['effect_runs'].append([fault, action, unit_name])
    if action == 'restart' and state['case'] == 'pod-old-objects' and unit_name == 'group-pod.service':
        # This custom unit only restarts existing objects, as native pod restart
        # does. Its successful job cannot consume the just-pulled image.
        return 0
    if action == 'restart':
        for name in unit['names']:
            state['containers'].pop(name, None)
            member = state['definitions'][name]['unit']
            if member:
                state['units'][member]['active'] = 'inactive'
        unit['active'] = 'inactive'
        if fault == 'restart-removes' or (fault == 'two-failures' and unit_name == 'portainer.service'):
            return 37
        if unit['pod']:
            replacements = []
            for old_pod in unit.get('pods', [unit['pod']]):
                for name, item in list(state['containers'].items()):
                    if item['infra'] and item['pod'] == old_pod:
                        del state['containers'][name]
                state['pods'].pop(old_pod)
                state['generation'] += 1
                pod = f'{state["generation"]:012x}' + '0' * 52
                infra = row(pod[:12] + '-infra', 'localhost/podman-pause:5.4.2', unit_name,
                            state['generation'] + 1000, pod, True)
                state['containers'][infra['name']] = infra
                state['pods'][pod] = infra['id']
                replacements.append(pod)
                for name in unit['names']:
                    if state['definitions'][name]['pod'] == old_pod:
                        state['definitions'][name]['pod'] = pod
            unit['pod'] = replacements[0]
            if 'pods' in unit:
                unit['pods'] = replacements
        unit['active'] = 'active'
        for name in unit['names']:
            if fault == 'missing-replacement':
                continue
            # A pod job completes before its independent member start jobs.
            if unit['pod'] and state['definitions'][name]['unit']:
                continue
            recreate(state, name, fault)
    else:
        if fault == 'member-start' and unit_name == 'member-a.service':
            return 43
        for name in unit['names']:
            recreate(state, name, fault)
        unit['active'] = 'active'
    return 0


def assert_admission_outcome(state, successful):
    case = state['case']
    attributable = case in ('admission-owner', 'admission-owner-saved', 'admission-owner-late',
                           'admission-infra-owner', 'admission-known-multi-pod')
    first_pulls = [reference for fault, reference in state['pull_runs'] if fault == case]
    first_effects = [[action, unit] for fault, action, unit in state['effect_runs'] if fault == case]
    expected_pulls = ['registry.invalid/independent-c:current', 'registry.invalid/unchanged:current'] if attributable else []
    assert sorted(first_pulls) == sorted(expected_pulls)
    assert first_effects == ([['restart', 'independent-c.service']] if attributable else [])
    publications = [json.loads(line) for line in (c / 'intent-publications').read_text().splitlines()]
    if not successful:
        for name in ('member-a', 'member-b', 'independent-c'):
            item = state['containers'][name]
            assert item['running'] is True
            assert item['image'] == (new if attributable and name == 'independent-c' else old)
            assert state['units'][item['unit']]['active'] == 'active'
            assert state['local'][item['reference']] == item['image']
        assert state['units']['group-pod.service']['active'] == 'active'
        if case.endswith('-saved'):
            if attributable:
                assert json.loads(intent_path.read_text()) == json.loads((c / 'intent-before').read_text())
                assert publications and all(names[:2] == ['member-a', 'member-b'] for names in publications)
            else:
                assert intent_path.read_bytes() == (c / 'intent-before').read_bytes()
        else:
            assert not intent_path.exists()
            assert not any(name in ('member-a', 'member-b') for names in publications for name in names)
        if not attributable:
            assert not publications, 'unclassifiable selection must neither publish nor retire intent'
        (c / 'admission-first-publications').write_text(json.dumps(publications))
        return
    retry_pulls = [reference for fault, reference in state['pull_runs'] if fault == 'none']
    assert sorted(retry_pulls) == sorted(['registry.invalid/member-a:current', 'registry.invalid/member-b:current',
                                         'registry.invalid/independent-c:current', 'registry.invalid/unchanged:current'])
    retry_effects = [[action, unit] for fault, action, unit in state['effect_runs'] if fault == 'none']
    expected_effects = [['restart', 'group-pod.service'], ['start', 'member-a.service'], ['start', 'member-b.service']]
    if not attributable:
        expected_effects.append(['restart', 'independent-c.service'])
    assert sorted(retry_effects) == sorted(expected_effects)
    first_publications = json.loads((c / 'admission-first-publications').read_text())
    retry_publications = publications[len(first_publications):]
    assert any('member-a' in names and 'member-b' in names for names in retry_publications)
    assert all(('member-a' in names) == ('member-b' in names) for names in retry_publications)
    assert retry_publications[-1] == []


def assert_outcome(state, successful):
    assert state['containers']['never-selected']['image'] == old
    assert state['containers']['never-selected']['running'] is False
    assert state['units']['unrelated.service']['active'] == 'inactive'
    assert state['containers']['unchanged-other']['image'] == old
    other_running = state['case'] not in ('empty', 'restart-removes', 'missing-replacement')
    assert state['containers']['unchanged-other']['running'] == other_running
    assert state['units']['unchanged.service']['active'] == ('active' if other_running else 'inactive')
    assert not any(unit == 'unchanged.service' for _, unit in state['effects'])
    calls = [json.loads(line) for line in (c / 'podman-calls').read_text().splitlines()]
    pulls = [argv[2] for tool, argv in calls if tool == 'podman' and argv[:2] == ['pull', '--']]
    assert not any('unrelated' in ref or 'podman-pause' in ref for ref in pulls)
    if successful:
        assert not intent_path.exists()
        for name, definition in state['definitions'].items():
            if state['case'] == 'empty':
                continue
            item = state['containers'][name]
            assert item['running'] and item['image'] == state['registry'][definition['reference']]
        if state['case'] in ('unchanged', 'pod-unchanged', 'saved-current', 'empty'):
            assert not state['effects']
        if state['case'] == 'pod-same-reference':
            assert pulls.count('registry.invalid/shared:current') == 1
        if state['case'].startswith('pod-') and state['case'] != 'pod-unchanged':
            for fault in {effect[0] for effect in state['effect_runs']}:
                assert state['effect_runs'].count([fault, 'restart', 'group-pod.service']) == 1
        if state['case'] in ('intent-unlink', 'intent-retire-rename'):
            assert not any(fault == 'none' for fault, _, _ in state['effect_runs']), 'current retry must not restart'
        if state['case'] == 'intent-partial-retirement':
            publications = [json.loads(line) for line in (c / 'intent-publications').read_text().splitlines()]
            assert ['portainer', 'portainer_agent'] in publications
            assert ['portainer_agent'] in publications and publications[-1] == []
    elif state['case'] == 'independent-pull-failure':
        assert state['containers']['portainer']['image'] == new
        assert state['containers']['portainer_agent']['image'] == new
        assert [item['name'] for item in json.loads(intent_path.read_text())['workloads']] == ['homeassistant']
    elif state['case'] in ('restart-removes', 'missing-replacement'):
        assert 'homeassistant' not in state['containers']
        assert not any(item['running'] for item in state['containers'].values())
        assert json.loads(intent_path.read_text())['workloads'][0]['name'] == 'homeassistant'
    elif state['case'] == 'member-start':
        assert 'member-a' not in state['containers']
        assert state['containers']['member-b']['image'] == new
    if not successful and state['case'].startswith('intent-'):
        previous = c / 'intent-last-complete'
        if not previous.exists():
            previous = c / 'intent-before'
        assert intent_path.read_bytes() == previous.read_bytes()
        if state['case'] == 'intent-symlink':
            assert intent_path.is_symlink()
        if state['case'] not in ('intent-unlink', 'intent-retire-rename'):
            assert not state['effects']
        if state['case'] in ('intent-write', 'intent-rename'):
            assert not list(intent_path.parent.glob('.podman-homeassistant-update.*'))
    if state['case'].startswith('admission-'):
        assert_admission_outcome(state, successful)


if command == 'setup':
    setup(args[0])
elif command == 'assert':
    assert_outcome(json.loads(state_path.read_text()), args == ['success'])
elif command == 'assert-selection':
    state = json.loads(state_path.read_text())
    assert state['containers']['portainer']['image'] == new
    assert state['containers']['homeassistant']['image'] == old
    assert state['containers']['portainer_agent']['image'] == old
    assert state['effects'] == [['restart', 'portainer.service']]
    calls = [json.loads(line) for line in (c / 'podman-calls').read_text().splitlines()]
    assert ['podman', ['ps', '-q']] not in calls
    assert not intent_path.exists()
else:
    state = json.loads(state_path.read_text())
    with (c / 'podman-calls').open('a') as log:
        log.write(json.dumps([command, args]) + '\n')
    fault = os.environ['APP_FAULT']
    result = podman(state, args, fault) if command == 'podman' else systemctl(state, args, fault)
    save(state)
    sys.exit(result)
PY
}

podman_update_selection_child() {
  local route=$1
  shift
  c="$APP_FIXTURE"
  mount --bind "$c/opt" /opt
  mount --bind "$c/local" /usr/local
  mount --bind "$c/cache" /var/cache
  mount --bind "$c/state" /var/lib/scripts-underground/update-pending
  source "$c/hooks.sh"
  source "$ROOT/misc/bundle.func"
  NSAPP=$app REPO_BASE=https://runtime-hooks.invalid
  local -a pipeline=('run_update_script "$@"')
  if [[ "$route" == internal ]]; then
    # Focused hook-boundary proof only, explicitly not the public update route.
    pipeline=('app_maintenance_begin "$NSAPP" || exit $?' 'update_script "$@"')
  fi
  _bundle_contents lxc update update_script "$c/framework" --requirements 0 0 -- "${pipeline[@]}" > "$c/local/sbin/update"
  exec bash "$c/local/sbin/update" "$@"
}

podman_update_selection_cases() {
  local route selected_status assertion_status
  for route in public internal; do
    c="$work/podman-selection-$mode-$route" role=update
    mkdir -p "$c/"{opt,local/bin,local/sbin,cache,state,home,etc/containers/systemd,payload,podman-state}
    chmod 700 "$c/podman-state"
    : > "$c/etc/containers/systemd/homeassistant.container"
    : > "$c/podman-case"
    : > "$c/podman-calls"
    : > "$c/packages"
    : > "$c/intent-publications"
    podman_update_model_source
    python3 "$c/podman-model.py" "$c" setup multiple
    runtime_hooks_prepare
    selected_status=0
    env -i PATH="$PATH" HOME="$c/home" TMPDIR="$TMPDIR" APP_FIXTURE="$c" APP_CASE="$app" APP_ROLE=update APP_FAULT=none APP="$app" NSAPP="$app" LOCAL_IP=10.20.30.40 VERBOSE="$mode" BUILD_LOG="$c/build.log" DEBUG_LOGFILE="$c/errors.log" MAINTENANCE_REFERENCES="$MAINTENANCE_REFERENCES" \
      CASE_ROOT="$c" FAULT=none RUNTIME_HOOKS_CASE="$(realpath "$0")" unshare -m --propagation private -- bash "$0" --selection-child "$route" portainer < "$c/stdin" > "$c/output" 2>&1 || selected_status=$?
    if [[ "$route" == public ]]; then
      check "$selected_status" 65 "A8/$mode public updater rejects positional selection"
      check "$(stat -c %s "$c/podman-calls")" 0 "A8/$mode public selection rejection before Podman/service calls"
      check "$(stat -c %s "$c/packages")" 0 "A8/$mode public selection rejection before packages"
      check "$(test -e "$c/state/$app" && printf present || printf absent)" absent "A8/$mode rejected public options do not admit pending"
    else
      check "$selected_status" 0 "A8/$mode internal hook retains explicit selection"
      assertion_status=0
      python3 "$c/podman-model.py" "$c" assert-selection || assertion_status=$?
      check "$assertion_status" 0 "A8/$mode internal selection updates only its named consumer"
    fi
  done
}

podman_update_cases() {
  local specification case_expected first_status retry_status frozen assertion_status
  local -a specifications=(
    'homeassistant:0' 'portainer:0' 'agent:0' 'multiple:0' 'unchanged:0' 'empty:0' 'escaped-unit:0'
    'pod-infra-first:0' 'pod-infra-middle:0' 'pod-infra-last:0' 'pod-same-reference:0' 'pod-unchanged:0' 'pod-owner-only:0'
    'saved-current:0' 'enumeration:17' 'inspection:19' 'exists-query:125' 'absent-label:69' 'glob-label:69' 'newline-label:69'
    'malformed-boolean:69' 'container-name-empty:69' 'container-reference-empty:69' 'container-image-invalid:69'
    'pod-missing-infra:69' 'pod-query:21' 'unit-query:31' 'unloaded-owner:69' 'stale-member:69'
    'pull:23' 'image-query:29' 'image-malformed:69' 'restart-removes:37' 'readback-query:19' 'old-image:69'
    'missing-replacement:69' 'stopped-replacement:69' 'changed-owner:69' 'member-start:43' 'pod-old-objects:69'
    'independent-pull-failure:23' 'two-failures:23' 'interrupt-after-intent:137' 'pre-restart-change:69' 'active-readback:69'
    'intent-partial-retirement:0' 'intent-retire-rename:44' 'intent-write:41' 'intent-rename:42' 'intent-read:2' 'intent-unlink:47'
    'intent-malformed:69' 'intent-empty-file:69' 'intent-empty-array:69' 'intent-schema:69' 'intent-duplicate:69'
    'intent-invalid-unit:69' 'intent-symlink:69' 'intent-mode:69' 'intent-owner:69' 'intent-parent:69'
    'intent-conflict-reference:69' 'intent-conflict-owner:69' 'intent-inconsistent:69' 'intent-multiple:69' 'intent-nul:69'
    'admission-inspection:19' 'admission-inspection-saved:19' 'admission-inspection-late:19'
    'admission-malformed:69' 'admission-malformed-late:69'
    'admission-owner:21' 'admission-owner-saved:21' 'admission-owner-late:21' 'admission-infra-owner:21'
    'admission-unknown-owner:21' 'admission-unknown-owner-saved:21'
    'admission-contradiction:69' 'admission-contradiction-late:69' 'admission-other-pod:21' 'admission-nonpod-owner:69'
    'admission-known-multi-pod:21'
  )
  hook_paths=(/var/lib/containers/storage/volumes/hass_config/_data hass /var/lib/scripts-underground podman-state)
  for mode in no yes; do
    for specification in "${specifications[@]}"; do
      variant=${specification%:*} case_expected=${specification##*:}
      c="$work/podman-update-$mode-$variant" role=update
      mkdir -p "$c/"{opt,local/bin,local/sbin,cache,state,home,etc/containers/systemd,payload,podman-state}
      chmod 700 "$c/podman-state"
      : > "$c/etc/containers/systemd/homeassistant.container"
      : > "$c/podman-case"
      : > "$c/podman-calls"
      : > "$c/packages"
      : > "$c/intent-publications"
      podman_update_model_source
      python3 "$c/podman-model.py" "$c" setup "$variant"
      runtime_hooks_prepare
      first_status=0
      runtime_hooks_invoke update "$variant" "$c/output" "$c/build.log" "$c/errors.log" || first_status=$?
      check "$first_status" "$case_expected" "A8/$mode/$variant actual frozen status"
      check "$(test -e "$c/state/$app" && printf present || printf absent)" "$([[ "$case_expected" == 0 ]] && printf absent || printf present)" "A8/$mode/$variant actual pending owner"
      check "$(grep -Fc 'All containers updated.' "$c/output" || true)" "$([[ "$case_expected" == 0 ]] && printf 1 || printf 0)" "A8/$mode/$variant truthful summary"
      assertion_status=0
      if [[ "$case_expected" == 0 ]]; then
        python3 "$c/podman-model.py" "$c" assert success || assertion_status=$?
      else
        python3 "$c/podman-model.py" "$c" assert failure || assertion_status=$?
      fi
      check "$assertion_status" 0 "A8/$mode/$variant image consumer and unrelated state"
      case "$variant" in
        intent-malformed | intent-empty-file | intent-empty-array | intent-schema | intent-duplicate | intent-invalid-unit | intent-symlink | intent-mode | intent-owner | intent-parent | intent-inconsistent | intent-multiple | intent-nul)
          check "$(stat -c %s "$c/packages")" 0 "A8/$mode/$variant refuses before package mutation"
          continue
          ;;
        intent-conflict-reference | intent-conflict-owner | pod-old-objects) continue ;;
      esac
      if [[ "$case_expected" != 0 ]]; then
        frozen=$(sha256sum "$c/local/sbin/update")
        retry_status=0
        runtime_hooks_invoke update none "$c/retry-output" "$c/retry.log" "$c/retry-errors.log" || retry_status=$?
        check "$retry_status" 0 "A8/$mode/$variant fresh ordinary retry"
        check "$(sha256sum "$c/local/sbin/update")" "$frozen" "A8/$mode/$variant same frozen retry command"
        check "$(test -e "$c/state/$app" && printf present || printf absent)" absent "A8/$mode/$variant retry clears pending"
        check "$(grep -Fc 'All containers updated.' "$c/retry-output" || true)" 1 "A8/$mode/$variant retry summary follows consumption"
        assertion_status=0
        python3 "$c/podman-model.py" "$c" assert success || assertion_status=$?
        check "$assertion_status" 0 "A8/$mode/$variant retry restores selected image without manual start"
      fi
    done
    podman_update_selection_cases
  done
}

runtime_hooks_more_cases() { podman_update_cases; }
if [[ "${RUNTIME_HOOKS_MODELS_ONLY:-0}" == 1 && -f "$APP_FIXTURE/podman-case" ]]; then
  runtime_hooks_model() { podman_update_models; }
fi
if [[ "${1:-}" == --selection-child ]]; then
  systemd-detect-virt --vm --quiet || exit 1
  : "${TMPDIR:?disk-backed TMPDIR required}" "${MAINTENANCE_REFERENCES:?immutable source metadata required}"
  case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 1 ;; esac
  shift
  podman_update_selection_child "$@"
  exit
fi
runtime_hooks_main "$@"
