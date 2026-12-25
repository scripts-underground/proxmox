"""Actual PVE utility source paths, native children, tar and private filesystem.

Only PVE, package commands, dialog input and explicit external command failures
are modeled. Each cold consumer runs in a private mount/PID/network namespace
and chroot; its legacy absolute paths are disk-backed fixture paths, never the
VM's live temp, log, package or PVE roots. No lifecycle decision is modeled.
"""
import json
import os
from pathlib import Path
import re
import socket
import stat
import subprocess
import sys
import tempfile


SOURCE = Path(__file__).resolve().parents[2]
CHECKS = []


def check(name, expected, actual):
    passed = expected == actual
    CHECKS.append(dict(name=name, expected=expected, actual=actual, passed=passed))
    print(('PASS ' if passed else 'FAIL ') + name + ('' if passed else ' ' + repr((expected, actual))), flush=True)


def write(path, text, mode=0o644):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(mode)


def read_json(path):
    return json.loads(path.read_text())


def declarations(slug):
    # Top-level function declarations only; bodies are the exact source bytes.
    text = (SOURCE / 'scripts/pve' / (slug + '.sh')).read_text()
    bodies = re.findall(r'(?ms)^function \w+(?:\(\))?\s*(?:\{\n.*?^\}|\(\n.*?^\))', text)
    if not bodies:
        raise AssertionError('missing source declarations: ' + slug)
    return '\n'.join(bodies) + '\n'


MODEL = r'''#!/usr/bin/python3
import json,os,pathlib,subprocess,sys
d=pathlib.Path('/data'); a=sys.argv[1:]; tool=pathlib.Path(sys.argv[0]).name
state=json.loads((d/'state.json').read_text()); spec=json.loads((d/'spec.json').read_text())
key=tool
if tool=='pct': key+=':'+a[0]+(':'+a[1] if a[0]!='list' else '')
elif tool in ('apt','apk'): key+=':'+' '.join(a)
elif tool=='whiptail': key+=':'+next(x for x in ('--inputbox','--checklist','--yesno','--msgbox') if x in a)
count=state.setdefault('counts',{}).get(key,0)+1;state['counts'][key]=count
(d/'state.json').write_text(json.dumps(state))
fault=spec.get('faults',{}).get(key+'#'+str(count),spec.get('faults',{}).get(key,{}))
def event(phase,rc=None):
 with (d/'events.jsonl').open('a') as f:f.write(json.dumps(dict(tool=tool,argv=a,key=key,phase=phase,status=rc))+'\n')
def finish(rc=0,out='',err=False):
 if out: print(out,end='',file=sys.stderr if err else sys.stdout)
 event('end',rc);sys.exit(rc)
event('begin')
if tool=='tar':
 if '-czf' in a:
  partial=pathlib.Path(a[a.index('-czf')+1]);(d/'partial-path').write_text(str(partial))
  if spec.get('tar_fault')=='partial':partial.write_bytes(b'partial archive bytes');finish(42)
  if spec.get('tar_fault')=='collision':pathlib.Path(str(partial).removesuffix('.partial')).write_bytes(b'existing archive')
 os.execv('/usr/bin/tar',['tar',*a])
if fault:
 finish(fault.get('rc',0),fault.get('out',''),tool=='whiptail')
if tool=='curl':
 url=a[-1];base='https://raw.githubusercontent.com/scripts-underground/proxmox/main/'
 if not url.startswith(base):finish(86)
 rel=url[len(base):]
 if rel not in ('misc/bootstrap/pve','misc/core.func','misc/error_handler.func'):finish(86)
 finish(0,(pathlib.Path('/source')/rel).read_text())
if tool=='pveversion':finish(0,'pve-manager/9.1/fixture\n')
if tool=='lvs':finish(5)
if tool=='df':finish(0,'Filesystem Type Size Used Avail Use% Mounted\nfixture ext4 10G 1G 9G 10% /\n')
if tool=='hostname':finish(0,'maintenance-fixture\n')
if tool in ('apt','apk'):finish()
if tool=='whiptail':
 if '--yesno' in a:finish(0 if count==1 else 1)
 if '--msgbox' in a:finish()
 if '--inputbox' in a:finish(0,spec['inputs'][count-1],True)
 if '--checklist' in a:
  menu=a[a.index('--checklist')+5:];tags=menu[::3];descriptions=menu[1::3]
  if spec['utility']=='host-backup':
   names=spec.get('selected_names');chosen=[t for t,v in zip(tags,descriptions) if names is None or pathlib.Path(v).name in names]
  elif spec['utility']=='lxc-delete':chosen=spec.get('selected',['ALL'])
  else:chosen=spec.get('excluded',[])
  finish(0,'\n'.join(chosen),True)
 finish(86)
if tool!='pct':finish(86)
op=a[0];cts=state['containers']
if op=='list':finish(0,'VMID Status Lock Name\n'+''.join(k+' '+v.get('listed_state',v['state'])+'         ct'+k+'\n' for k,v in cts.items()))
ct=a[1]
if ct not in cts:finish(2)
row=cts[ct]
if op=='config':finish(0,'ostype: '+row.get('os','debian')+'\nprotection: '+str(row.get('protected',0))+'\ntemplate: '+str(row.get('template',0))+'\nhostname: ct'+ct+'\n'+('net0: '+row['net']+'\n' if 'net' in row else ''))
if op=='status':finish(0,'status: '+row['state']+'\n')
if op in ('start','stop','shutdown','destroy'):
 if op=='destroy':del cts[ct]
 else:row['state']='running' if op=='start' else 'stopped'
 (d/'state.json').write_text(json.dumps(state));finish()
if op=='exec':
 command=a[a.index('--')+1:];result=subprocess.run(command,timeout=20);finish(result.returncode)
if op=='fstrim':finish(0,'1 GiB trimmed\n')
finish(86)
'''

LAUNCH = r'''
set -euo pipefail
case_root=$1
mount --bind /usr "$case_root/root/usr"
mount -o remount,bind,ro "$case_root/root/usr"
mount --bind "$case_root/bin" "$case_root/root/usr/local/bin"
mount -o remount,bind,ro "$case_root/root/usr/local/bin"
mount --bind /dev/null "$case_root/root/dev/null"
mount -t proc proc "$case_root/root/proc"
mount --bind "$2" "$case_root/root/source"
mount -o remount,bind,ro "$case_root/root/source"
mount --bind "$case_root" "$case_root/root/data"
mount --bind "$case_root/foreign" "$case_root/root/tmp/nested"
exec chroot "$case_root/root" /usr/bin/env -i PATH=/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root TMPDIR=/data/scratch LC_ALL=C PYTHONDONTWRITEBYTECODE=1 BASH_ENV=/dev/null BUILD_LOG=/data/active.log DEBUG_LOGFILE=/data/error.log /usr/bin/python3 -B /source/tests/lib/pve_maintenance_fixture.py --worker
'''


def protected_snapshot():
    paths = ['/tmp/live.txt', '/tmp/live.sock', '/tmp/nested', '/tmp/nested/sentinel',
             '/var/log/live.log', '/var/cache/live.cache', '/var/lib/apt/lists/live.index']
    result = {}
    for name in paths:
        p = Path(name)
        if not p.exists():
            result[name] = None
            continue
        s = p.lstat()
        result[name] = dict(device=s.st_dev, inode=s.st_ino, mode=s.st_mode,
                            content=p.read_bytes().hex() if stat.S_ISREG(s.st_mode) else None)
    result['mounts'] = [line for line in Path('/proc/self/mountinfo').read_text().splitlines()
                        if ' /tmp/nested ' in line]
    return result


def worker():
    # This /tmp is the private chroot's disk directory, not the VM tmpfs.
    live_socket = socket.socket(socket.AF_UNIX)
    live_socket.bind('/tmp/live.sock')
    live_socket.listen(1)
    try:
        before = protected_snapshot()
        result = subprocess.run(['/bin/bash', '/data/driver'], input=Path('/data/stdin').read_bytes(),
                                capture_output=True, timeout=45)
        after = protected_snapshot()
        Path('/data/result.json').write_text(json.dumps(dict(status=result.returncode,
            stdout=result.stdout.decode(errors='replace'), stderr=result.stderr.decode(errors='replace'))))
        Path('/data/protection.json').write_text(json.dumps(dict(before=before, after=after)))
    finally:
        live_socket.close()


def fixture(work, name, utility, *, state='running', answer='', faults=None, extra=None, code=None):
    case = work / name
    case.mkdir()
    root = case / 'root'
    for directory in ('usr/local/bin', 'dev', 'proc', 'source', 'data', 'root', 'tmp/nested',
                      'etc', 'var/log', 'var/cache', 'var/lib/apt/lists'):
        (root / directory).mkdir(parents=True, exist_ok=True)
    for alias in ('bin', 'sbin', 'lib', 'lib64'):
        (root / alias).symlink_to('usr/' + alias)
    # Debian selects its awk through this directory.
    (root / 'etc/alternatives').mkdir()
    (root / 'etc/alternatives/awk').symlink_to(os.path.realpath('/usr/bin/awk'))
    (root / 'dev/null').touch()
    (root / 'dev/fd').symlink_to('/proc/self/fd')
    for alias, number in [('stdin', '0'), ('stdout', '1'), ('stderr', '2')]:
        (root / 'dev' / alias).symlink_to('/proc/self/fd/' + number)
    for name in ('tmp/live.txt', 'var/log/live.log', 'var/cache/live.cache', 'var/lib/apt/lists/live.index'):
        write(root / name, 'live bytes: ' + name, 0o640)
    write(root / 'etc/passwd', 'root:x:0:0:root:/root:/bin/bash\n')
    write(root / 'etc/group', 'root:x:0:\n')
    write(case / 'foreign/sentinel', 'foreign mounted bytes', 0o600)
    for name in ('scratch', 'bin', 'input tree', 'backups'):
        (case / name).mkdir()
    for command in ('pct', 'whiptail', 'curl', 'pveversion', 'apt', 'apk', 'tar', 'lvs', 'df', 'hostname'):
        write(case / 'bin' / command, MODEL, 0o755)
    spec = dict(utility=utility, faults=faults or {}, inputs=['/data/backups', '/data/input tree'])
    spec.update(extra or {})
    payload_os = spec.get('payload_os', spec.get('containers', {}).get('101', {}).get('os', 'debian'))
    if payload_os == 'alpine':
        write(root / 'etc/alpine-release', '3.23.0\n')
    write(case / 'spec.json', json.dumps(spec))
    write(case / 'state.json', json.dumps(dict(containers=spec.get('containers', {'101': dict(state=state)}))))
    write(case / 'stdin', answer)
    driver = ('set -Eeuo pipefail\nsource /source/scripts/pve/' + utility + '.sh\n') if code is None else (
        'set -Eeuo pipefail\n' + declarations(utility) + '\nterminal_clear() { :; }\n' + code)
    write(case / 'driver', driver)
    return case


def invoke(case):
    result = subprocess.run(['unshare', '--mount', '--pid', '--fork', '--net', '--propagation', 'private',
                             '/bin/bash', '-c', LAUNCH, '_', str(case), str(SOURCE)],
                            capture_output=True, text=True, timeout=60)
    write(case / 'namespace.json', json.dumps(dict(status=result.returncode, stdout=result.stdout, stderr=result.stderr)))
    if result.returncode:
        raise RuntimeError('namespace/worker failed: ' + str(case) + ': ' + result.stderr)
    return read_json(case / 'result.json')


def events(case, *, phase='begin', tool='pct'):
    path = case / 'events.jsonl'
    return [r for r in map(json.loads, path.read_text().splitlines()) if r['tool'] == tool and r['phase'] == phase] if path.exists() else []


def effects(case):
    return [(r['argv'][0], r['argv'][1]) for r in events(case)
            if r['argv'][0] in ('start', 'shutdown', 'stop', 'destroy', 'exec', 'fstrim')]


def outcome(case, expected, *, success=None):
    result = invoke(case)
    check(case.name + ' exact status', expected, result['status'])
    if success is not None:
        check(case.name + ' success message', expected == 0, success in result['stdout'])
    return result


def clean_cases(work):
    for os_name in ('debian', 'ubuntu', 'alpine'):
        for state in ('running', 'stopped'):
            case = fixture(work, 'clean-' + os_name + '-' + state, 'clean-lxcs',
                           extra=dict(containers={'101': dict(state=state, os=os_name)}))
            outcome(case, 0, success='Finished,')
            expected = [('exec', '101')]
            if state == 'stopped':
                expected = [('start', '101'), *expected, ('shutdown', '101')]
            check(case.name + ' owned effects', expected, effects(case))
            check(case.name + ' restored initial state', state, read_json(case / 'state.json')['containers']['101']['state'])
            tool = 'apk' if os_name == 'alpine' else 'apt'
            check(case.name + ' package cache only', [['cache', 'clean'], ['update']] if tool == 'apk' else [['-y', 'autoclean'], ['update']],
                  [r['argv'] for r in events(case, tool=tool)])
            protection = read_json(case / 'protection.json')
            check(case.name + ' live bytes/inodes/modes/socket/mount retained', protection['before'], protection['after'])
            check(case.name + ' native nested mount exists', True, bool(protection['before']['mounts']))
            check(case.name + ' same-device nested bind', protection['before']['/tmp/live.txt']['device'],
                  protection['before']['/tmp/nested/sentinel']['device'])
    rows = [
        ('list', 'running', {'pct:list': {'rc': 31}}, 31, []),
        ('config', 'running', {'pct:config:101': {'rc': 32}}, 32, []),
        ('query', 'running', {'pct:status:101': {'rc': 33}}, 33, []),
        ('unknown', 'running', {'pct:status:101': {'out': 'status: paused\n'}}, 69, []),
        ('start', 'stopped', {'pct:start:101': {'rc': 34}}, 34, [('start', '101')]),
        ('started-query', 'stopped', {'pct:status:101#2': {'rc': 35}}, 35, [('start', '101'), ('shutdown', '101')]),
        ('started-unknown', 'stopped', {'pct:status:101#2': {'out': 'status: unknown\n'}}, 69, [('start', '101'), ('shutdown', '101')]),
        ('clean-running', 'running', {'apt:-y autoclean': {'rc': 36}}, 36, [('exec', '101')]),
        ('clean', 'stopped', {'apt:-y autoclean': {'rc': 36}}, 36, [('start', '101'), ('exec', '101'), ('shutdown', '101')]),
        ('refresh', 'stopped', {'apt:update': {'rc': 37}}, 37, [('start', '101'), ('exec', '101'), ('shutdown', '101')]),
        ('shutdown', 'stopped', {'pct:shutdown:101': {'rc': 38}}, 38, [('start', '101'), ('exec', '101'), ('shutdown', '101')]),
        ('both', 'stopped', {'apt:-y autoclean': {'rc': 36}, 'pct:shutdown:101': {'rc': 38}}, 36, [('start', '101'), ('exec', '101'), ('shutdown', '101')]),
        ('shutdown-query', 'stopped', {'pct:status:101#3': {'rc': 39}}, 39, [('start', '101'), ('exec', '101'), ('shutdown', '101')]),
        ('shutdown-running', 'stopped', {'pct:status:101#3': {'out': 'status: running\n'}}, 69, [('start', '101'), ('exec', '101'), ('shutdown', '101')]),
    ]
    for name, state, faults, status, expected in rows:
        case = fixture(work, 'clean-fail-' + name, 'clean-lxcs', state=state, faults=faults)
        outcome(case, status, success='Finished,')
        check(case.name + ' effect order', expected, effects(case))
        if name in ('clean', 'clean-running', 'both'):
            check(case.name + ' failed clean prevents refresh', [['-y', 'autoclean']], [r['argv'] for r in events(case, tool='apt')])
        if name in ('clean', 'refresh', 'started-query', 'started-unknown'):
            check(case.name + ' failure still restores owned start', 'stopped', read_json(case / 'state.json')['containers']['101']['state'])
    # The first probe is IPv4, the second IPv6; package work starts after an address.
    network = 'name=lan0,bridge=vmbr0,hwaddr=BC:24:11:00:00:01,ip=dhcp,type=veth'
    probes = [['ip', '-4', 'addr', 'show', 'dev', 'lan0'], ['ip', '-6', 'addr', 'show', 'dev', 'lan0', 'scope', 'global']]
    ipv4 = {'out': '    inet 192.0.2.5/24 brd 192.0.2.255 scope global lan0\n'}
    ipv6 = {'out': '    inet6 2001:db8::5/64 scope global\n'}
    tentative = {'out': '    inet6 2001:db8::5/64 scope global tentative\n'}
    none = {'rc': 0}
    exec_key = 'pct:exec:101'
    manual = network.replace('ip=dhcp', 'ip=manual')
    route = ['ip', '-4', 'route', 'show', 'default']
    for label, state, faults, status, expected in [
        ('guest-managed', 'stopped', {exec_key + '#1': none, exec_key + '#2': none, exec_key + '#3': {'out': 'default via 192.0.2.1 dev br0\n'}},
         0, [*probes, route]),
        ('late-ipv4', 'stopped', {exec_key + '#1': none, exec_key + '#2': none, exec_key + '#3': ipv4}, 0, [*probes, probes[0]]),
        ('late-ipv6', 'stopped', {exec_key + '#1': none, exec_key + '#2': tentative, exec_key + '#3': none, exec_key + '#4': ipv6}, 0, probes * 2),
        ('never', 'stopped', {exec_key: {'rc': 1}}, 69, probes * 20),
        ('already-running', 'running', {}, 0, []),
    ]:
        case = fixture(work, 'clean-network-' + label, 'clean-lxcs', faults=faults,
                       extra=dict(containers={'101': dict(state=state, net=manual if label == 'guest-managed' else network)}))
        write(case / 'bin/sleep', '#!/bin/sh\n', 0o755)
        result = outcome(case, status, success='Finished,')
        commands = [r['argv'][r['argv'].index('--') + 1:] for r in events(case) if r['argv'][0] == 'exec']
        check(case.name + ' address probes', expected, [c for c in commands if c[0] == 'ip'])
        check(case.name + ' package work only with a network', [] if status else [['-y', 'autoclean'], ['update']],
              [r['argv'] for r in events(case, tool='apt')])
        check(case.name + ' restored initial state', state, read_json(case / 'state.json')['containers']['101']['state'])
        check(case.name + ' names the container without a network', bool(status),
              'Container 101 got no network address' in result['stderr'])
    for label, row in [('template', dict(state='running', template=1)), ('unsupported', dict(state='running', os='archlinux'))]:
        case = fixture(work, 'clean-skip-' + label, 'clean-lxcs', extra=dict(containers={'101': row}))
        outcome(case, 0)
        check(case.name + ' no effects', [], effects(case))
    case = fixture(work, 'clean-batch', 'clean-lxcs', faults={'pct:exec:101': {'rc': 36}},
                   extra=dict(containers={'101': dict(state='running'), '102': dict(state='running')}))
    outcome(case, 36, success='Finished,')
    check('clean independent CT continues', [('exec', '101'), ('exec', '102')], effects(case))
    for os_name, fault in [('debian', 'apt:update'), ('alpine', 'apk:cache clean'), ('alpine', 'apk:update')]:
        case = fixture(work, 'clean-payload-' + fault.replace(':', '-').replace(' ', '-'), 'clean-lxcs',
                       faults={fault: {'rc': 41}}, extra=dict(payload_os=os_name),
                       code='if clean_lxc_payload; then exit 0; else exit $?; fi\n')
        outcome(case, 41)
    case = fixture(work, 'clean-excluded', 'clean-lxcs', extra=dict(excluded=['101']))
    outcome(case, 0)
    check('clean exclusion has no effects', [], effects(case))


def delete_cases(work):
    for label, state, answer, protected in [
        ('decline', 'running', 'm\nn\n', 0), ('eof', 'running', '', 0),
        ('partial-eof', 'running', 'm\ny', 0), ('protected-decline', 'running', 'm\ny\nn\n', 1),
        ('protected-eof', 'running', 'm\ny\n', 1), ('protected-auto', 'running', 'a\n', 1),
    ]:
        case = fixture(work, 'delete-' + label, 'lxc-delete', answer=answer,
                       extra=dict(containers={'101': dict(state=state, protected=protected)}))
        outcome(case, 0)
        check(case.name + ' no stop/destroy', [], effects(case))
    for state, mode, protected in [('running', 'm', 0), ('stopped', 'm', 0), ('running', 'a', 0), ('running', 'm', 1)]:
        case = fixture(work, f'delete-accepted-{state}-{mode}-{protected}', 'lxc-delete', answer=mode + '\ny\ny\n',
                       extra=dict(containers={'101': dict(state=state, protected=protected)}))
        outcome(case, 0, success='Container 101 deleted.')
        check(case.name + ' actual absence', {}, read_json(case / 'state.json')['containers'])
        ordered = events(case) if state == 'stopped' else [r for r in map(json.loads, (case / 'events.jsonl').read_text().splitlines()) if r['tool'] == 'pct']
        if state == 'running':
            stop_end = next(i for i, r in enumerate(ordered) if r['argv'][0] == 'stop' and r['phase'] == 'end')
            destroy_begin = next(i for i, r in enumerate(ordered) if r['argv'][0] == 'destroy' and r['phase'] == 'begin')
            check(case.name + ' native stop completed before destroy', True, stop_end < destroy_begin)
        else:
            check(case.name + ' stopped CT is not stopped again', [('destroy', '101')], effects(case))
    for label, faults, status, expected in [
        ('state', {'pct:status:101': {'rc': 31}}, 31, []),
        ('config', {'pct:config:101#2': {'rc': 32}}, 32, []),
        ('unknown', {'pct:status:101': {'out': 'status: paused\n'}}, 69, []),
        ('stop', {'pct:stop:101': {'rc': 33}}, 33, [('stop', '101')]),
        ('stop-query', {'pct:status:101#2': {'rc': 34}}, 34, [('stop', '101')]),
        ('stop-running', {'pct:status:101#2': {'out': 'status: running\n'}}, 69, [('stop', '101')]),
        ('destroy', {'pct:destroy:101': {'rc': 35}}, 35, [('stop', '101'), ('destroy', '101')]),
        ('readback', {'pct:list#2': {'rc': 36}}, 36, [('stop', '101'), ('destroy', '101')]),
        ('remaining', {'pct:destroy:101': {'rc': 0}}, 69, [('stop', '101'), ('destroy', '101')]),
        ('dialog', {'pct:destroy:101': {'rc': 35}, 'whiptail:--msgbox': {'rc': 49}}, 35, [('stop', '101'), ('destroy', '101')]),
    ]:
        case = fixture(work, 'delete-fail-' + label, 'lxc-delete', answer='a\n', faults=faults)
        result = outcome(case, status, success='Container 101 deleted.')
        check(case.name + ' no completion summary', False, 'Deletion process completed.' in result['stdout'])
        check(case.name + ' effect order', expected, effects(case))
    for status in (0, 47):
        case = fixture(work, 'delete-wait-' + str(status), 'lxc-delete', code=f'''
spinner() {{ return 0; }}
/bin/bash -c 'printf child-ended > /data/child-ended; exit {status}' &
pid=$!
if wait_lxc_delete_child "$pid"; then result=0; else result=$?; fi
[[ -f /data/child-ended ]] || exit 90
exit "$result"
''')
        outcome(case, status)
    case = fixture(work, 'delete-batch', 'lxc-delete', answer='a\n', faults={'pct:destroy:101': {'rc': 35}},
                   extra=dict(containers={'101': dict(state='stopped'), '102': dict(state='stopped')}))
    outcome(case, 35)
    check('delete independent CT continues', [('destroy', '101'), ('destroy', '102')], effects(case))


def trim_cases(work):
    for label, state, answer, expected in [
        ('running', 'running', '', [('fstrim', '101')]),
        ('stopped', 'stopped', 'y\n\n', [('start', '101'), ('fstrim', '101'), ('stop', '101')]),
        ('restore-eof', 'stopped', 'y\n', [('start', '101'), ('fstrim', '101'), ('stop', '101')]),
        ('refuse', 'stopped', 'n\n', []), ('eof', 'stopped', '', []),
        ('partial-eof', 'stopped', 'y', []),
        ('leave', 'stopped', 'y\nn\n', [('start', '101'), ('fstrim', '101')]),
    ]:
        case = fixture(work, 'trim-' + label, 'fstrim', state=state, answer=answer)
        outcome(case, 0, success='Finished,')
        check(case.name + ' owned effects', expected, effects(case))
        check(case.name + ' resulting state', 'running' if label in ('running', 'leave') else 'stopped',
              read_json(case / 'state.json')['containers']['101']['state'])
    for label, faults, status, expected in [
        ('config', {'pct:config:101': {'rc': 31}}, 31, []),
        ('query', {'pct:status:101': {'rc': 32}}, 32, []),
        ('start', {'pct:start:101': {'rc': 33}}, 33, [('start', '101')]),
        ('started-query', {'pct:status:101#2': {'rc': 34}}, 34, [('start', '101'), ('stop', '101')]),
        ('started-unknown', {'pct:status:101#2': {'out': 'status: paused\n'}}, 69, [('start', '101'), ('stop', '101')]),
        ('trim', {'pct:fstrim:101': {'rc': 35, 'out': 'not supported\n'}}, 35, [('start', '101'), ('fstrim', '101'), ('stop', '101')]),
        ('stop', {'pct:stop:101': {'rc': 36}}, 36, [('start', '101'), ('fstrim', '101'), ('stop', '101')]),
        ('both', {'pct:fstrim:101': {'rc': 35}, 'pct:stop:101': {'rc': 36}}, 35, [('start', '101'), ('fstrim', '101'), ('stop', '101')]),
        ('stop-query', {'pct:status:101#3': {'rc': 37}}, 37, [('start', '101'), ('fstrim', '101'), ('stop', '101')]),
        ('stop-running', {'pct:status:101#3': {'out': 'status: running\n'}}, 69, [('start', '101'), ('fstrim', '101'), ('stop', '101')]),
    ]:
        case = fixture(work, 'trim-fail-' + label, 'fstrim', state='stopped', answer='y\n', faults=faults)
        outcome(case, status, success='Finished,')
        check(case.name + ' restoration/effect order', expected, effects(case))
        if label in ('trim', 'started-query', 'started-unknown'):
            check(case.name + ' failure still restores owned start', 'stopped', read_json(case / 'state.json')['containers']['101']['state'])
    case = fixture(work, 'trim-batch', 'fstrim', faults={'pct:fstrim:101': {'rc': 35}},
                   extra=dict(containers={'101': dict(state='running'), '102': dict(state='running')}))
    outcome(case, 35, success='Finished,')
    check('trim independent CT continues', [('fstrim', '101'), ('fstrim', '102')], effects(case))
    for status in (0, 41):
        case = fixture(work, 'trim-log-failure-' + str(status), 'fstrim', faults={'pct:fstrim:101': {'rc': status, 'out': 'native output\n'}},
                       code='BL= RD= GN= CL=; LOGFILE=/data/absent/log\nif trim_container 101 probe; then exit 0; else exit $?; fi\n')
        result = invoke(case)
        check(case.name + ' native trim wins over logging failure', status if status else 1, result['status'])
        check(case.name + ' output retained', True, 'native output' in result['stdout'])
    for label, row, answer, faults, expected, status in [
        ('became-running', dict(state='running', listed_state='stopped'), 'y\n', {}, [('fstrim', '101')], 0),
        ('became-stopped', dict(state='stopped', listed_state='running'), '', {}, [], 0),
        ('running-failure', dict(state='running'), '', {'pct:fstrim:101': {'rc': 43}}, [('fstrim', '101')], 43),
        ('failed-leave', dict(state='stopped'), 'y\nn\n', {'pct:fstrim:101': {'rc': 43}}, [('start', '101'), ('fstrim', '101')], 43),
        ('template', dict(state='running', template=1), '', {}, [], 0),
    ]:
        case = fixture(work, 'trim-' + label, 'fstrim', answer=answer, faults=faults, extra=dict(containers={'101': row}))
        outcome(case, status, success='Finished,')
        check(case.name + ' fresh state/explicit leave effects', expected, effects(case))
    case = fixture(work, 'trim-lvm-helper', 'fstrim', faults={'lvs': {'out': ' vm-101-disk-0 23.5%\n vm-102-disk-0 98%\n'}},
                   code='[[ $(trim_lvm_usage 101) == 23.5 ]]\n[[ -z $(trim_lvm_usage 999) ]]\n')
    outcome(case, 0)


def backup_cases(work):
    names = ['normal', 'with spaces', "single'quote", 'double"quote', 'back\\slash', 'tab\tname', '-leading', '.hidden']
    for source_slash in ('', '/'):
        for destination_slash in ('', '/'):
            case = fixture(work, 'backup-slashes-' + str(len(source_slash)) + str(len(destination_slash)), 'host-backup', answer='\n',
                           extra=dict(inputs=['/data/backups' + destination_slash, '/data/input tree' + source_slash]))
            for name in names:
                write(case / 'input tree' / name, 'bytes of ' + name)
            write(case / 'input tree/sub dir/child', 'nested bytes')
            result = outcome(case, 0, success='Finished')
            outputs = [line.removeprefix('Backup archive: ') for line in result['stdout'].splitlines() if line.startswith('Backup archive: ')]
            check(case.name + ' announced one output', 1, len(outputs))
            if not outputs:
                continue
            archive = case / Path(outputs[0]).relative_to('/data')
            check(case.name + ' announced archive exists', True, archive.is_file())
            check(case.name + ' partial retired', [], list(map(str, (case / 'backups').glob('*.partial'))))
            listing = subprocess.run(['/usr/bin/tar', '-tzf', str(archive), '--absolute-names'], capture_output=True, timeout=20)
            check(case.name + ' native tar can list archive', 0, listing.returncode)
            for name in [*names, 'sub dir/child']:
                extracted = subprocess.run(['/usr/bin/tar', '-xOzf', str(archive), '--absolute-names', '--', '/data/input tree/' + name], capture_output=True, timeout=20)
                check(case.name + ' exact archived bytes ' + repr(name), (case / 'input tree' / name).read_bytes().hex(), extracted.stdout.hex())
                check(case.name + ' native exact member status ' + repr(name), 0, extracted.returncode)
    for label, extra, answer, expected in [
        ('partial', dict(tar_fault='partial'), '\n', 42),
        ('collision', dict(tar_fault='collision'), '\n', 69),
        ('cancel-destination', dict(faults={'whiptail:--inputbox#1': {'rc': 1}}), '\n', 0),
        ('cancel-source', dict(faults={'whiptail:--inputbox#2': {'rc': 1}}), '\n', 0),
        ('cancel-selection', dict(faults={'whiptail:--checklist': {'rc': 1}}), '\n', 0),
        ('confirmation-eof', {}, '', 0),
        ('token-invalid', dict(faults={'whiptail:--checklist': {'out': '1;touch /data/escape'}}), '\n', 65),
        ('token-unknown', dict(faults={'whiptail:--checklist': {'out': '999999999999999999999999999999'}}), '\n', 65),
        ('destination-absent', dict(inputs=['/data/absent', '/data/input tree']), '\n', 69),
    ]:
        case = fixture(work, 'backup-' + label, 'host-backup', answer=answer, extra=extra)
        write(case / 'input tree/file', 'selected bytes')
        write(case / 'backups/previous.tar.gz', 'old archive bytes', 0o600)
        before = (case / 'backups/previous.tar.gz').stat()
        result = outcome(case, expected)
        check(case.name + ' no Finished', False, 'Finished' in result['stdout'])
        old = case / 'backups/previous.tar.gz'
        check(case.name + ' old archive bytes/inode/mode retained', ('old archive bytes', before.st_ino, before.st_mode), (old.read_text(), old.stat().st_ino, old.stat().st_mode))
        if label in ('partial', 'collision'):
            partial = (case / 'partial-path').read_text()
            real_partial = case / Path(partial).relative_to('/data')
            check(case.name + ' exact partial reported and retained', True, partial in result['stderr'] and real_partial.is_file())
            if label == 'collision':
                check(case.name + ' collision bytes retained', b'existing archive'.hex(), Path(str(real_partial).removesuffix('.partial')).read_bytes().hex())
        else:
            check(case.name + ' no archive creation', [], events(case, tool='tar'))
        check(case.name + ' no evaluated selection', False, (case / 'escape').exists())
    case = fixture(work, 'backup-helper-paths', 'host-backup', code='''
[[ $(backup_normalize_path /) == / ]]
[[ $(backup_normalize_path /data///) == /data ]]
[[ $(backup_join_path / leaf) == /leaf ]]
[[ $(backup_join_path /data/ 'with spaces') == '/data/with spaces' ]]
[[ $(backup_join_path /data '') == /data/ ]]
''')
    outcome(case, 0)
    case = fixture(work, 'backup-publish-collision', 'host-backup', code='''
printf original > /data/archive
printf candidate > /data/archive.partial
if publish_host_backup /data/archive.partial; then exit 0; else exit $?; fi
''')
    outcome(case, 69)
    check('publication helper retains both exact files', ('original', 'candidate'), ((case / 'archive').read_text(), (case / 'archive.partial').read_text()))
    case = fixture(work, 'backup-literal-subset', 'host-backup', answer='\n',
                   extra=dict(inputs=['/data/backups "quoted"\\path/', "/data/input 'quoted'\\path/"], selected_names=['-chosen']))
    (case / 'backups').rename(case / 'backups "quoted"\\path')
    (case / 'input tree').rename(case / "input 'quoted'\\path")
    write(case / "input 'quoted'\\path/-chosen", 'literal selected bytes')
    write(case / "input 'quoted'\\path/unchosen", 'must not be archived')
    result = outcome(case, 0, success='Finished')
    announced = next((line.removeprefix('Backup archive: ') for line in result['stdout'].splitlines() if line.startswith('Backup archive: ')), None)
    check('literal source/destination output announced', True, announced is not None)
    if announced:
        archive = case / Path(announced).relative_to('/data')
        selected = subprocess.run(['/usr/bin/tar', '-xOzf', str(archive), '--absolute-names', '--', "/data/input 'quoted'\\path/-chosen"], capture_output=True, timeout=20)
        check('literal selected member bytes', (0, b'literal selected bytes'.hex()), (selected.returncode, selected.stdout.hex()))
        unselected = subprocess.run(['/usr/bin/tar', '-xOzf', str(archive), '--absolute-names', '--', "/data/input 'quoted'\\path/unchosen"], capture_output=True, timeout=20)
        check('unselected file absent from native archive', True, unselected.returncode != 0 and not unselected.stdout)


def main():
    if sys.argv[1:] == ['--worker']:
        worker()
        return
    if sys.argv[1:]:
        raise SystemExit('unknown fixture arguments')
    work = Path(tempfile.mkdtemp(prefix='pve-maintenance.', dir=os.environ['TMPDIR']))
    print('PVE maintenance evidence: ' + str(work), flush=True)
    try:
        for cases in (clean_cases, delete_cases, trim_cases, backup_cases):
            cases(work)
    finally:
        write(work / 'checks.json', json.dumps(CHECKS, indent=2))
    failures = sum(not row['passed'] for row in CHECKS)
    print(f'PVE_MAINTENANCE_RESULT checks={len(CHECKS)} failures={failures}', flush=True)
    raise SystemExit(1 if failures else 0)


if __name__ == '__main__':
    main()
