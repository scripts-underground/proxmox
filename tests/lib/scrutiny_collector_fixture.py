"""Production collector lifecycle and shared release owners, in private roots.

Only framework/release transport, packages, PVE/architecture/hostname and systemd
are modeled. Filesystem tools and jq are native, with explicit fault injection.
The published executable reads JSON (valid YAML), not native Viper or SMART.
Real collector, dashboard API/UI and timer activation are separate native gates.
"""
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile


SOURCE = Path(__file__).resolve().parents[2]
CHECKS = []
OWNER = 'scripts-underground/scrutiny-collector'
STATE = 'var/lib/scripts-underground/scrutiny-collector'
# The state directory is renamed to this generated sibling before it is deleted.
RETIRED = '/var/lib/scripts-underground/.scrutiny-collector.*'
EXE = 'opt/scrutiny/scrutiny-collector'
CONFIG = 'opt/scrutiny/config/collector.yaml'
SERVICE = 'etc/systemd/system/scrutiny-collector.service'
TIMER = 'etc/systemd/system/scrutiny-collector.timer'
PROTECTED = ('opt/scrutiny/dashboard.sqlite', 'opt/scrutiny/config/scrutiny.yaml',
             'opt/scrutiny/operator-file', 'etc/systemd/system/scrutiny.service',
             'root/.scrutiny-web')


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


# The fixture payload is really downloaded, published and executed via the
# generated unit. Its reader observes literal config and PATH, but does not
# pretend to implement Viper precedence, device discovery or HTTP delivery.
PAYLOAD = r'''#!/usr/bin/python3
import json,os,pathlib,sys
assert sys.argv[1:]==['run'],sys.argv
p=pathlib.Path('/opt/scrutiny/config/collector.yaml')
if not p.exists():p=p.with_suffix('.yml')
config=json.loads(p.read_text())
assert config['version']==1
assert config['api']['endpoint'].startswith(('http://','https://'))
assert '/usr/sbin' in os.environ['PATH'].split(':')
row=dict(tag=TAG,architecture=ARCH,config=config,path=str(p),argv=sys.argv[1:])
with open('/data/consumer.jsonl','a') as out:out.write(json.dumps(row)+'\n')
'''

MODEL = r'''#!/usr/bin/python3
import fcntl,fnmatch,json,os,pathlib,shlex,subprocess,sys,urllib.parse
d=pathlib.Path('/data');a=sys.argv[1:];tool=pathlib.Path(sys.argv[0]).name
spec=json.loads((d/'spec.json').read_text())
key=tool
if tool=='curl':
 url=next(x for x in a if x.startswith('https://'))
 if '/misc/' in url:key='bootstrap:'+url.rsplit('/',1)[1]
 elif 'api.github.com' in url:key='metadata'
 else:key='payload'
elif tool=='systemctl':key+=':'+a[0]+(':'+a[-1] if a[0]!='daemon-reload' else '')
elif tool in ('mv','rm','rmdir','chmod','mkdir','mktemp','cat') and a:key+=':'+a[-1]
elif tool=='jq' and '--arg' in a and 'host_id' in a:key='config-json'
with (d/'state.lock').open('a') as lock:
 fcntl.flock(lock,fcntl.LOCK_EX)
 state=json.loads((d/'state.json').read_text())
 count=state.setdefault('counts',{}).get(key,0)+1;state['counts'][key]=count
 (d/'state.json').write_text(json.dumps(state))
fault=spec.get('faults',{}).get(key+'#'+str(count),spec.get('faults',{}).get(key))
if fault is None:
 for pattern,value in spec.get('patterns',{}).items():
  if fnmatch.fnmatchcase(key,pattern):fault=value;break
with (d/'events.jsonl').open('a') as f:f.write(json.dumps(dict(tool=tool,argv=a,key=key,count=count))+'\n')
def finish(rc=0,out=''):
 if out:print(out,end='')
 sys.exit(rc)
if fault is not None:
 if fault.get('kind') in ('killed-before','killed-after'):
  if fault['kind']=='killed-after':subprocess.run(['/usr/bin/'+tool,*a],check=True)
  os.kill(os.getppid(),9);sys.exit(1)
 if tool=='curl' and '-o' in a:
  target=pathlib.Path(a[a.index('-o')+1])
  if fault.get('kind')=='directory':target.mkdir()
  elif fault.get('kind')=='link':target.symlink_to('/data/poison')
  else:target.write_text(fault.get('partial',''))
  if '-w' in a:print('200',end='')
 finish(fault.get('rc',0),fault.get('out',''))
if tool=='curl':
 target=pathlib.Path(a[a.index('-o')+1])
 if key.startswith('bootstrap:'):
  name=key.split(':',1)[1]
  assert name in ('core.func','error_handler.func','tools.func')
  content=(pathlib.Path('/source/misc')/name).read_text()
  signal=spec.get('loaded_signal')
  if name=='core.func' and signal:
   assert signal in ('HUP','INT','TERM')
   # Signal only after all framework sources have returned and actual core
   # initialization has run. Keep core's real source-time trap installation.
   anchor='  set_std_mode\n}'
   assert content.count(anchor)==1
   content=content.replace(anchor,'  set_std_mode\n  printf "%s\\n" '+shlex.quote(signal)+' > /data/loaded-signal\n  kill -s '+signal+' "$BASHPID"\n}')
  if spec.get('source_failure',{}).get('file')==name:
   status=spec['source_failure']['status'];assert type(status) is int and 1<=status<=255
   content+='\nreturn '+str(status)+'\n'
  target.write_text('printf "%s\\n" '+shlex.quote(name)+' >> /data/framework-sourced\n'+content)
 elif key=='metadata':
  tag=urllib.parse.unquote(url.rsplit('/tags/',1)[1]) if '/tags/' in url else spec.get('latest','v0.10.0')
  row=dict(tag_name=tag,draft=False,prerelease=False,assets=[dict(browser_download_url='https://github.com/AnalogJ/scrutiny/releases/download/'+tag+'/scrutiny-collector-metrics-linux-'+arch) for arch in ('amd64','arm64')])
  target.write_text(json.dumps([row] if '/releases?' in url else row))
 elif key=='payload':
  assert url.startswith('https://github.com/AnalogJ/scrutiny/releases/download/')
  tag=url.split('/download/',1)[1].rsplit('/',1)[0];arch=url.rsplit('-',1)[1]
  payload=(d/'payload.py').read_text().replace('TAG',repr(tag)).replace('ARCH',repr(arch))
  target.write_text(payload)
 else:finish(86)
 if '-w' in a:print('200',end='')
 finish()
if tool=='pveversion':finish(0,'pve-manager/9.1/fixture\n')
if tool=='dpkg':
 assert a==['--print-architecture'];finish(0,spec.get('arch','amd64')+'\n')
if tool=='dpkg-query':finish(0,'jq\ncurl\nsmartmontools\nca-certificates\n')
if tool=='getent':
 assert a==['hosts','api.github.com'];finish(0,'127.0.0.1 api.github.com\n')
if tool=='hostname':
 assert a==['-s'];finish(0,'pve-fixture\n')
if tool=='apt':finish()
if tool=='systemctl':
 op=a[0];unit=a[-1];units=state.setdefault('units',{})
 if op=='daemon-reload':finish()
 row=units.setdefault(unit,dict(active='inactive',enabled=False))
 if op=='show':
  load='loaded' if (pathlib.Path('/etc/systemd/system')/unit).exists() else 'not-found'
  finish(0,'LoadState='+load+'\nActiveState='+row['active']+'\n')
 if op=='start':
  assert unit=='scrutiny-collector.service'
  lines=(pathlib.Path('/etc/systemd/system')/unit).read_text().splitlines()
  command=next(x.removeprefix('ExecStart=') for x in lines if x.startswith('ExecStart='))
  cwd=next(x.removeprefix('WorkingDirectory=') for x in lines if x.startswith('WorkingDirectory='))
  path=next(x.removeprefix('Environment=PATH=') for x in lines if x.startswith('Environment=PATH='))
  result=subprocess.run(shlex.split(command),cwd=cwd,env=dict(os.environ,PATH=path),timeout=20)
  if result.returncode:finish(result.returncode)
  row['active']='inactive'
 elif op=='enable':row.update(active='active',enabled=True)
 elif op=='disable':row.update(active='inactive',enabled=False)
 elif op=='stop':row['active']='inactive'
 else:finish(86)
 with (d/'state.lock').open('a') as lock:
  fcntl.flock(lock,fcntl.LOCK_EX)
  state=json.loads((d/'state.json').read_text());state.setdefault('units',{})[unit]=row
  (d/'state.json').write_text(json.dumps(state))
 finish()
if tool in ('mv','rm','rmdir','chmod','mkdir','mktemp','cat','jq'):
 os.execv('/usr/bin/'+tool,[tool,*a])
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
exec chroot "$case_root/root" /usr/bin/env -i PATH=/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root TMPDIR=/data/scratch LC_ALL=C PYTHONDONTWRITEBYTECODE=1 BASH_ENV=/dev/null BUILD_LOG=/data/active.log DEBUG_LOGFILE=/data/error.log /usr/bin/python3 -B /source/tests/lib/scrutiny_collector_fixture.py --worker
'''


def worker():
    spec = read_json(Path('/data/spec.json'))
    env = dict(os.environ, VERBOSE=spec.get('verbose', 'yes'))
    env.update(spec.get('env', {}))
    credentials = dict(user=65534, group=65534, extra_groups=[]) if spec.get('nonroot') else {}
    result = subprocess.run(['/bin/bash', '/data/driver'], env=env,
                            input=Path('/data/stdin').read_bytes(), capture_output=True,
                            timeout=90, **credentials)
    write(Path('/data/result.json'), json.dumps(dict(status=result.returncode,
          stdout=result.stdout.decode(errors='replace'), stderr=result.stderr.decode(errors='replace'))))


def fixture(work, name, *, env=None, faults=None, patterns=None, answer='', code=None, **options):
    case = work / name
    case.mkdir(mode=0o755)
    root = case / 'root'
    for directory in ('usr/local/bin', 'dev', 'proc', 'source', 'data', 'root', 'var/tmp',
                      'etc/systemd/system', 'var/lib/scripts-underground', 'opt/scrutiny/config'):
        (root / directory).mkdir(parents=True, exist_ok=True)
    for alias in ('bin', 'sbin', 'lib', 'lib64'):
        (root / alias).symlink_to('usr/' + alias)
    (root / 'dev/null').touch()
    (root / 'dev/fd').symlink_to('/proc/self/fd')
    for alias, number in [('stdin', '0'), ('stdout', '1'), ('stderr', '2')]:
        (root / 'dev' / alias).symlink_to('/proc/self/fd/' + number)
    write(root / 'etc/passwd', 'root:x:0:0:root:/root:/bin/bash\n')
    write(root / 'etc/group', 'root:x:0:\n')
    write(root / 'etc/os-release', 'ID=debian\nVERSION_ID=13\n')
    for path in PROTECTED:
        write(root / path, 'unrelated bytes: ' + path, 0o640)
    for directory in ('scratch', 'bin'):
        (case / directory).mkdir()
    for tool in ('curl', 'pveversion', 'dpkg', 'dpkg-query', 'getent', 'hostname', 'apt',
                 'systemctl', 'mv', 'rm', 'rmdir', 'chmod', 'mkdir', 'mktemp', 'cat', 'jq'):
        write(case / 'bin' / tool, MODEL, 0o755)
    spec = dict(env={'var_collector_api_endpoint': 'https://dashboard.example/base/', **(env or {})},
                faults=faults or {}, patterns=patterns or {}, **options)
    write(case / 'spec.json', json.dumps(spec))
    write(case / 'state.json', '{}')
    write(case / 'stdin', answer)
    write(case / 'payload.py', PAYLOAD)
    write(case / 'poison', 'printf poisoned > /data/poisoned\n')
    if code is None:
        driver = 'source /source/scripts/pve/scrutiny-collector.sh\n'
    else:
        source = (SOURCE / 'scripts/pve/scrutiny-collector.sh').read_text()
        footer = '\ncollector_main "$@"\n'
        assert source.count(footer) == 1
        driver = source.removesuffix(footer) + '\n' + code + '\n'
    write(case / 'driver', driver)
    return case


def invoke(case, expected):
    result = subprocess.run(['unshare', '--mount', '--pid', '--fork', '--net', '--propagation', 'private',
                             '/bin/bash', '-c', LAUNCH, '_', str(case), str(SOURCE)],
                            capture_output=True, text=True, timeout=120)
    write(case / 'namespace.json', json.dumps(dict(status=result.returncode, stdout=result.stdout, stderr=result.stderr)))
    if result.returncode:
        raise RuntimeError('namespace/worker failure: ' + str(case) + ': ' + result.stderr)
    observed = read_json(case / 'result.json')
    check(case.name + ' exact status', expected, observed['status'])
    return observed


def events(case, tool=None):
    path = case / 'events.jsonl'
    rows = list(map(json.loads, path.read_text().splitlines())) if path.exists() else []
    return [row for row in rows if tool is None or row['tool'] == tool]


def snapshot(case, paths):
    result = {}
    for path in paths:
        p = case / 'root' / path
        if not p.exists() and not p.is_symlink():
            result[path] = None
        else:
            s = p.lstat()
            result[path] = dict(mode=s.st_mode, inode=s.st_ino,
                                link=os.readlink(p) if p.is_symlink() else None,
                                bytes=p.read_bytes().hex() if stat.S_ISREG(s.st_mode) else None)
    return result


def revise(case, *, env=None, faults=None, patterns=None, **values):
    spec = read_json(case / 'spec.json')
    spec.update(values)
    spec['faults'] = faults or {}
    spec['patterns'] = patterns or {}
    if env is not None:
        spec['env'].update(env)
    write(case / 'spec.json', json.dumps(spec))
    write(case / 'events.jsonl', '')
    state = read_json(case / 'state.json')
    state['counts'] = {}
    write(case / 'state.json', json.dumps(state))


def installed(case):
    return (case / 'root' / STATE / '.installed').exists()


def assert_no_completion(case, result):
    check(case.name + ' no installation marker', False, installed(case))
    check(case.name + ' no setup success', False, 'process completed; daily timer enabled' in result['stdout'])


def assert_stages_clean(case):
    root = case / 'root'
    stages = [str(p.relative_to(case)) for p in (case / 'scratch').iterdir()]
    stages += [str(p.relative_to(case)) for parent in (root / 'opt/scrutiny', root / 'opt/scrutiny/config',
               root / 'etc/systemd/system', root / 'var/lib/scripts-underground', root / STATE)
               if parent.exists() for pattern in ('.collector.yaml.*', '.scrutiny-collector.*',
               '.scrutiny-collector.service.*', '.scrutiny-collector.timer.*', '.asset-file.*', '.installed.*')
               for p in parent.glob(pattern)]
    check(case.name + ' owned stages cleaned', [], stages)


def assert_protected(case, before):
    check(case.name + ' dashboard bytes/inodes/modes retained', before, snapshot(case, PROTECTED))


def fresh_cases(work):
    for arch in ('amd64', 'arm64'):
        case = fixture(work, 'fresh-' + arch, arch=arch,
                       env={'var_collector_api_endpoint': 'https://dashboard.example/a%20b///',
                            'var_collector_host_id': 'literal "host"\\name\nsecond line',
                            'var_appversion': 'v0.10.0', 'USE_ORIGINAL_FILENAME': 'true'})
        before = snapshot(case, PROTECTED)
        result = invoke(case, 0)
        root = case / 'root'
        config = read_json(root / CONFIG)
        expected = dict(version=1, host=dict(id='literal "host"\\name\nsecond line'),
                        api=dict(endpoint='https://dashboard.example/a%20b/'))
        check(case.name + ' literal JSON/YAML config', expected, config)
        check(case.name + ' private config mode', 0o600, stat.S_IMODE((root / CONFIG).stat().st_mode))
        check(case.name + ' component release marker', '0.10.0\n', (root / STATE / 'home/.scrutiny-collector').read_text())
        check(case.name + ' exact owner/completion', [OWNER + '\n'] * 2,
              [(root / STATE / marker).read_text() for marker in ('.owner', '.installed')])
        consumed = list(map(json.loads, (case / 'consumer.jsonl').read_text().splitlines()))
        check(case.name + ' published payload consumed config', [dict(tag='v0.10.0', architecture=arch,
              config=expected, path='/' + CONFIG, argv=['run'])], consumed)
        unit = (root / SERVICE).read_text()
        check(case.name + ' native default config only', False, '--config' in unit or 'EnvironmentFile=' in unit)
        check(case.name + ' oneshot root network unit', True,
              all(line in unit.splitlines() for line in ('Type=oneshot', 'User=root', 'After=network-online.target', 'Wants=network-online.target')))
        timer = (root / TIMER).read_text()
        check(case.name + ' daily timer contract', True, all(line in timer.splitlines() for line in
              ('OnCalendar=*-*-* 02:00:00', 'Persistent=true', 'RandomizedDelaySec=30',
               'Unit=scrutiny-collector.service', 'WantedBy=timers.target')))
        check(case.name + ' activation order', [['daemon-reload'], ['start', 'scrutiny-collector.service'],
              ['enable', '--now', 'scrutiny-collector.timer']], [r['argv'] for r in events(case, 'systemctl')])
        check(case.name + ' result boundary', True, 'does not certify metric delivery' in result['stdout'])
        assert_protected(case, before)
        assert_stages_clean(case)
    case = fixture(work, 'prompt-input', env={'var_collector_api_endpoint': ''}, answer='http://192.0.2.10/base\n')
    invoke(case, 0)
    check('prompt/native hostname', dict(version=1, host=dict(id='pve-fixture'), api=dict(endpoint='http://192.0.2.10/base/')),
          read_json(case / 'root' / CONFIG))


def admission_cases(work):
    for name, options, expected in (
        ('nonroot', dict(nonroot=True), 65),
        ('pve-error', dict(faults={'pveversion': dict(rc=41)}), 41),
        ('abort', dict(env={'SCRUTINY_COLLECTOR_ACTION': 'abort'}), 0),
        ('invalid-action', dict(env={'SCRUTINY_COLLECTOR_ACTION': 'install'}), 65),
        ('unowned-update', dict(env={'SCRUTINY_COLLECTOR_ACTION': 'update'}), 65),
        ('unowned-uninstall', dict(env={'SCRUTINY_COLLECTOR_ACTION': 'uninstall'}), 65),
    ):
        case = fixture(work, name, **options)
        invoke(case, expected)
        check(name + ' no package or service effects', [], events(case, 'apt') + events(case, 'systemctl'))
        check(name + ' no ownership claimed', False, (case / 'root' / STATE).exists())
    for path in (EXE, SERVICE, TIMER, STATE + '/foreign'):
        case = fixture(work, 'unowned-' + Path(path).name)
        write(case / 'root' / path, 'foreign bytes', 0o640)
        before = snapshot(case, [path, *PROTECTED])
        invoke(case, 65)
        check(case.name + ' occupied contents retained', before, snapshot(case, [path, *PROTECTED]))
        check(case.name + ' no managed effects', [], events(case, 'apt') + events(case, 'systemctl'))
    case = fixture(work, 'maintenance-contention', code=r'''
mkdir -m 0700 /var/lib/scripts-underground/maintenance-locks
touch /var/lib/scripts-underground/maintenance-locks/scrutiny-collector.lock
chmod 0600 /var/lib/scripts-underground/maintenance-locks/scrutiny-collector.lock
exec 9>/var/lib/scripts-underground/maintenance-locks/scrutiny-collector.lock
flock -n 9
collector_main
''')
    invoke(case, 75)
    check(case.name + ' no app package or service work', [], events(case, 'apt') + events(case, 'systemctl'))
    check(case.name + ' no app ownership state', False, (case / 'root' / STATE).exists())
    for index, endpoint in enumerate(('', 'relative', 'ftp://dashboard/', 'https:///missing-host',
                                      'http://:80', 'http://dashboard:70000', 'http://dashboard/base?query=1',
                                      'http://dashboard/#fragment', 'http://dash board', 'http://host/\nnext')):
        case = fixture(work, 'endpoint-refuse-' + str(index), env={'var_collector_api_endpoint': endpoint})
        result = invoke(case, 65)
        assert_no_completion(case, result)
        check(case.name + ' no generated config or payload', [None, None],
              [snapshot(case, [p])[p] for p in (CONFIG, EXE)])
        check(case.name + ' no payload requests', [], [r for r in events(case) if r['key'] == 'payload'])
    for path in (CONFIG, CONFIG.removesuffix('.yaml') + '.yml'):
        case = fixture(work, 'nonregular-' + Path(path).suffix)
        (case / 'root' / path).mkdir()
        result = invoke(case, 65)
        assert_no_completion(case, result)
        check(case.name + ' nonregular input retained', True, (case / 'root' / path).is_dir())
    for name, faults, arch, expected in (
        ('architecture-error', {'dpkg': dict(rc=42)}, 'amd64', 42),
        ('unsupported-architecture', {}, 'riscv64', 65),
        ('hostname-error', {'hostname': dict(rc=43)}, 'amd64', 43),
        ('hostname-empty', {'hostname': dict(out='')}, 'amd64', 65),
    ):
        case = fixture(work, name, faults=faults, arch=arch)
        result = invoke(case, expected)
        assert_no_completion(case, result)
        check(name + ' no payload request', [], [r for r in events(case) if r['key'] == 'payload'])


def bootstrap_cases(work):
    for file in ('core.func', 'error_handler.func', 'tools.func'):
        for kind, fault, expected in (
            ('partial', dict(rc=18, partial='printf poisoned > /data/poisoned\n'), 18),
            ('empty', dict(rc=0), 65),
            ('directory', dict(kind='directory'), 65),
            ('symlink', dict(kind='link'), 65),
        ):
            case = fixture(work, 'bootstrap-' + file + '-' + kind, faults={'bootstrap:' + file: fault})
            result = invoke(case, expected)
            assert_no_completion(case, result)
            check(case.name + ' no partial or earlier helper sourced', False,
                  (case / 'poisoned').exists() or (case / 'framework-sourced').exists())
            check(case.name + ' no app state', False, (case / 'root' / STATE).exists())
            assert_stages_clean(case)
    # Exercise the absent-curl branch without changing any lifecycle function.
    # Only command discovery is modeled; the checked apt operations remain real calls.
    code = r'''
command() {
  if [[ "$*" == '-v curl' && ! -f /data/curl-ready ]]; then return 1; fi
  builtin command "$@"
}
apt() {
  /usr/local/bin/apt "$@" || return $?
  if [[ "$*" == 'install -y curl' ]]; then : > /data/curl-ready; fi
}
collector_main
'''
    for label, faults, expected in (('success', {}, 0), ('refresh-failed', {'apt#1': dict(rc=44)}, 44),
                                     ('install-failed', {'apt#2': dict(rc=45)}, 45)):
        case = fixture(work, 'bootstrap-curl-' + label, code=code, faults=faults)
        invoke(case, expected)
        expected_calls = [['update'], ['install', '-y', 'curl']]
        if label == 'refresh-failed': expected_calls = expected_calls[:1]
        check(case.name + ' checked transport packages', expected_calls, [r['argv'] for r in events(case, 'apt')][:len(expected_calls)])
        if expected:
            check(case.name + ' no source transfer after package failure', [], events(case, 'curl'))


def framework_lifetime_cases(work):
    libraries = ['core.func', 'error_handler.func', 'tools.func']
    case = fixture(work, 'framework-loaded-normal-cleanup')
    invoke(case, 0)
    check(case.name + ' real sources loaded', libraries, (case / 'framework-sourced').read_text().splitlines())
    check(case.name + ' main install completed', True, installed(case))
    check(case.name + ' published consumer ran', 1, len(read_json_lines(case / 'consumer.jsonl')))
    assert_stages_clean(case)
    # The core failure exercises the nonzero source return after its real traps
    # are installed. Later helper failures exercise the restored load boundary.
    for index, library in enumerate(libraries):
        status = 73 + index
        case = fixture(work, 'source-return-' + library,
                       source_failure=dict(file=library, status=status))
        result = invoke(case, status)
        check(case.name + ' source stops at failing helper', libraries[:index + 1],
              (case / 'framework-sourced').read_text().splitlines())
        assert_no_completion(case, result)
        check(case.name + ' no managed state', False, (case / 'root' / STATE).exists())
        check(case.name + ' no app effects', [], events(case, 'apt') + events(case, 'systemctl'))
        assert_stages_clean(case)
    for signal, status in (('HUP', 129), ('INT', 130), ('TERM', 143)):
        case = fixture(work, 'framework-loaded-signal-' + signal, loaded_signal=signal)
        result = invoke(case, status)
        check(case.name + ' all real sources loaded before signal', libraries,
              (case / 'framework-sourced').read_text().splitlines())
        check(case.name + ' actual initialization reached signal', signal + '\n', (case / 'loaded-signal').read_text())
        assert_no_completion(case, result)
        check(case.name + ' no managed state after signal', False, (case / 'root' / STATE).exists())
        check(case.name + ' no app effects after signal', [], events(case, 'apt') + events(case, 'systemctl'))
        assert_stages_clean(case)


def config_preservation_cases(work):
    for extension in ('.yaml', '.yml'):
        case = fixture(work, 'existing-config-' + extension, env={'var_collector_api_endpoint': 'ignored-invalid', 'var_collector_host_id': 'ignored'})
        path = CONFIG.removesuffix('.yaml') + extension
        config = dict(version=1, host=dict(id='operator'), api=dict(endpoint='https://operator.example/custom/'),
                      devices=[dict(device='/dev/fixture', type='sat')], allow_listed_devices=['/dev/fixture'])
        write(case / 'root' / path, json.dumps(config, indent=4) + '\n', 0o640)
        before = snapshot(case, [path, *PROTECTED])
        invoke(case, 0)
        check(case.name + ' input bytes/inode/mode retained', before, snapshot(case, [path, *PROTECTED]))
        check(case.name + ' selected native file consumed', '/' + path, read_json_lines(case / 'consumer.jsonl')[0]['path'])
    case = fixture(work, 'yaml-wins-over-yml')
    write(case / 'root' / CONFIG, json.dumps(dict(version=1, host=dict(id='yaml'), api=dict(endpoint='http://yaml/'))), 0o640)
    write(case / 'root' / CONFIG.replace('.yaml', '.yml'), 'ignored operator YAML', 0o604)
    before = snapshot(case, [CONFIG, CONFIG.replace('.yaml', '.yml')])
    invoke(case, 0)
    check(case.name + ' precedence and untouched alternate', before, snapshot(case, [CONFIG, CONFIG.replace('.yaml', '.yml')]))
    case = fixture(work, 'regular-config-symlink')
    write(case / 'root/opt/scrutiny/config/operator.json', json.dumps(dict(version=1, host=dict(id='linked'), api=dict(endpoint='http://linked/'))), 0o640)
    (case / 'root' / CONFIG).symlink_to('operator.json')
    before = snapshot(case, [CONFIG, 'opt/scrutiny/config/operator.json'])
    invoke(case, 0)
    check(case.name + ' link and referent preserved', before, snapshot(case, [CONFIG, 'opt/scrutiny/config/operator.json']))
    case = fixture(work, 'dangling-config-symlink')
    (case / 'root' / CONFIG).symlink_to('absent')
    result = invoke(case, 65)
    assert_no_completion(case, result)
    check(case.name + ' no referent creation', False, (case / 'root/opt/scrutiny/config/absent').exists())


def read_json_lines(path):
    return list(map(json.loads, path.read_text().splitlines())) if path.exists() else []


def install_failure_cases(work):
    rows = [
        ('packages', {'apt': dict(rc=46)}, {}, 46),
        ('claim-parent', {'mkdir:/var/lib/scripts-underground': dict(rc=47)}, {}, 47),
        ('claim-publish', {'mv:/' + STATE: dict(rc=48)}, {}, 48),
        ('config-json', {'config-json': dict(rc=49, out='{"partial":')}, {}, 49),
        ('config-mode', {}, {'chmod:*/.collector.yaml.*': dict(rc=50)}, 50),
        ('config-publish', {'mv:/' + CONFIG: dict(rc=51)}, {}, 51),
        ('metadata-partial', {'metadata': dict(rc=18, partial='{"tag_name":"v0.10.0","assets":[]}')}, {}, 18),
        ('payload-partial', {'payload': dict(rc=18, partial='#!/bin/bash\nexit 0\n')}, {}, 250),
        ('payload-publish', {'mv:/' + EXE: dict(rc=52)}, {}, 252),
        ('service-publish', {'mv:/' + SERVICE: dict(rc=53)}, {}, 53),
        ('timer-publish', {'mv:/' + TIMER: dict(rc=54)}, {}, 54),
        ('reload', {'systemctl:daemon-reload': dict(rc=55)}, {}, 55),
        ('oneshot', {'systemctl:start:scrutiny-collector.service': dict(rc=56)}, {}, 56),
        ('timer-enable', {'systemctl:enable:scrutiny-collector.timer': dict(rc=57)}, {}, 57),
        ('installed-marker', {'mv:/' + STATE + '/.installed': dict(rc=58)}, {}, 58),
    ]
    for label, faults, patterns, expected in rows:
        case = fixture(work, 'install-failure-' + label, faults=faults, patterns=patterns,
                       verbose='no' if label == 'packages' else 'yes')
        before = snapshot(case, PROTECTED)
        result = invoke(case, expected)
        assert_no_completion(case, result)
        assert_protected(case, before)
        assert_stages_clean(case)
        if label not in ('claim-parent', 'claim-publish'):
            check(case.name + ' retry ownership retained', OWNER + '\n', (case / 'root' / STATE / '.owner').read_text())
        if label in ('payload-partial', 'payload-publish'):
            check(case.name + ' no partial payload or marker', [None, None],
                  [snapshot(case, [p])[p] for p in (EXE, STATE + '/home/.scrutiny-collector')])
        if label == 'timer-enable':
            # Retry must preserve inputs/units even though the release marker is current.
            custom = case / 'root' / TIMER
            custom.write_text(custom.read_text().replace('02:00:00', '03:12:00'))
            (case / 'root' / CONFIG).chmod(0o640)
            retained = snapshot(case, [CONFIG, SERVICE, TIMER])
            revise(case, env={'SCRUTINY_COLLECTOR_ACTION': 'update', 'var_collector_api_endpoint': 'ignored'})
            invoke(case, 0)
            check(case.name + ' retry is full install completion', True, installed(case))
            check(case.name + ' retry retains config and existing units', retained, snapshot(case, [CONFIG, SERVICE, TIMER]))
            check(case.name + ' current release still runs pending setup', True,
                  any(r['argv'] == ['start', 'scrutiny-collector.service'] for r in events(case, 'systemctl')))
    case = fixture(work, 'conflicting-owned-unit')
    write(case / 'root' / STATE / '.owner', OWNER + '\n', 0o600)
    write(case / 'root' / SERVICE, 'foreign unit without ownership\n', 0o640)
    before = snapshot(case, [SERVICE])
    invoke(case, 65)
    check(case.name + ' foreign unit untouched', before, snapshot(case, [SERVICE]))
    check(case.name + ' no package calls', [], events(case, 'apt'))


def update_cases(work):
    for label, fault, expected in (
        ('success', {}, 0), ('no-op', {}, 0),
        ('metadata-error', {'metadata': dict(rc=18, partial='{}')}, 18),
        ('metadata-one', {'metadata': dict(rc=1, partial='{}')}, 22),
        ('payload-error', {'payload': dict(rc=18, partial='bad')}, 250),
        ('publication-error', {'mv:/' + EXE: dict(rc=59)}, 252),
    ):
        case = fixture(work, 'update-' + label, latest='v0.9.5')
        invoke(case, 0)
        root = case / 'root'
        (root / TIMER).write_text((root / TIMER).read_text().replace('02:00:00', '05:15:00'))
        (root / SERVICE).write_text((root / SERVICE).read_text() + '# operator customization\n')
        (root / CONFIG).chmod(0o640)
        retained_paths = [*PROTECTED, CONFIG, SERVICE, TIMER, STATE + '/.owner', STATE + '/.installed']
        retained = snapshot(case, retained_paths)
        payload_before = snapshot(case, [EXE, STATE + '/home/.scrutiny-collector'])
        unit_state = read_json(case / 'state.json')['units']
        revise(case, faults=fault, latest='v0.9.5' if label == 'no-op' else 'v0.10.0',
               env={'SCRUTINY_COLLECTOR_ACTION': 'update', 'var_collector_api_endpoint': 'ignored'})
        invoke(case, expected)
        check(case.name + ' saved inputs and dashboard retained', retained, snapshot(case, retained_paths))
        check(case.name + ' no service operations', [], events(case, 'systemctl'))
        check(case.name + ' native service model state unchanged', unit_state, read_json(case / 'state.json')['units'])
        if label == 'success':
            check(case.name + ' selected marker advanced', '0.10.0\n', (root / STATE / 'home/.scrutiny-collector').read_text())
            check(case.name + ' new executable bytes', True, "'v0.10.0'" in (root / EXE).read_text())
            urls = [next(a for a in r['argv'] if a.startswith('https://')) for r in events(case, 'curl')]
            check(case.name + ' checker raw tag retained for deployment', True,
                  'https://api.github.com/repos/AnalogJ/scrutiny/releases/tags/v0.10.0' in urls)
        else:
            check(case.name + ' previous executable/marker retained', payload_before, snapshot(case, [EXE, STATE + '/home/.scrutiny-collector']))
        assert_stages_clean(case)
    case = fixture(work, 'complete-eof-aborts')
    invoke(case, 0)
    before = snapshot(case, [EXE, CONFIG, SERVICE, TIMER, STATE + '/.installed'])
    revise(case)
    result = invoke(case, 0)
    check(case.name + ' default abort message', True, 'Aborted.' in result['stdout'])
    check(case.name + ' unchanged installed files', before, snapshot(case, [EXE, CONFIG, SERVICE, TIMER, STATE + '/.installed']))
    check(case.name + ' no package/service/release effects', [],
          events(case, 'apt') + events(case, 'systemctl') + [r for r in events(case) if r['key'] in ('metadata', 'payload')])


def uninstall_cases(work):
    rows = [
        ('success', {}, 0),
        ('timer-query', {'systemctl:show:scrutiny-collector.timer': dict(rc=61)}, 61),
        ('timer-disable', {'systemctl:disable:scrutiny-collector.timer': dict(rc=62)}, 62),
        ('timer-still-active', {'systemctl:show:scrutiny-collector.timer#2': dict(out='LoadState=loaded\nActiveState=active\n')}, 65),
        ('timer-malformed', {'systemctl:show:scrutiny-collector.timer': dict(out='LoadState=loaded\nActiveState=unknown\n')}, 65),
        ('service-query', {'systemctl:show:scrutiny-collector.service': dict(rc=63)}, 63),
        ('service-stop', {'systemctl:stop:scrutiny-collector.service': dict(rc=64)}, 64),
        ('service-readback', {'systemctl:show:scrutiny-collector.service#2': dict(rc=66)}, 66),
        ('remove-payload', {'rm:/' + TIMER: dict(rc=67)}, 67),
        ('reload', {'systemctl:daemon-reload': dict(rc=68)}, 68),
        ('remove-markers', {'rm:/' + STATE + '/.installed': dict(rc=69)}, 69),
        ('retire-state', {'mv:' + RETIRED: dict(rc=70)}, 70),
    ]
    for label, faults, expected in rows:
        case = fixture(work, 'uninstall-' + label)
        invoke(case, 0)
        before = snapshot(case, [CONFIG, *PROTECTED])
        payload = snapshot(case, [EXE, SERVICE, TIMER])
        # Exact keys match as patterns too, so rows can name generated paths.
        revise(case, faults=faults, patterns=faults, env={'SCRUTINY_COLLECTOR_ACTION': 'uninstall'})
        result = invoke(case, expected)
        check(case.name + ' native input/dashboard retained', before, snapshot(case, [CONFIG, *PROTECTED]))
        check(case.name + ' no package retirement', [], events(case, 'apt'))
        if expected:
            check(case.name + ' ownership retained for retry', OWNER + '\n', (case / 'root' / STATE / '.owner').read_text())
            check(case.name + ' no success message', False, 'Collector uninstalled.' in result['stdout'])
            if label.startswith(('timer-', 'service-')):
                check(case.name + ' stop/query failure prevents payload retirement', payload, snapshot(case, [EXE, SERVICE, TIMER]))
            revise(case)
            invoke(case, 0)
        check(case.name + ' exact managed files retired', [None] * 4,
              [snapshot(case, [p])[p] for p in (EXE, SERVICE, TIMER, STATE)])
    # Killed around the retirement, the next plain run installs again.
    for label, key, kind in (('before-retire', 'mv:' + RETIRED, 'killed-before'), ('after-retire', 'mv:' + RETIRED, 'killed-after'),
                             ('before-delete', 'rm:' + RETIRED, 'killed-before')):
        case = fixture(work, 'uninstall-killed-' + label)
        invoke(case, 0)
        before = snapshot(case, [CONFIG, *PROTECTED])
        revise(case, patterns={key: dict(kind=kind)}, env={'SCRUTINY_COLLECTOR_ACTION': 'uninstall'})
        invoke(case, -9)
        check(case.name + ' state directory never stays without its owner', label == 'before-retire',
              (case / 'root' / STATE).exists())
        check(case.name + ' owner marker follows the directory', label == 'before-retire',
              (case / 'root' / STATE / '.owner').exists())
        revise(case, env={'SCRUTINY_COLLECTOR_ACTION': ''})
        invoke(case, 0)
        check(case.name + ' rerun completes the installation', True, installed(case))
        check(case.name + ' native input/dashboard retained', before, snapshot(case, [CONFIG, *PROTECTED]))
    case = fixture(work, 'uninstall-delete-failed')
    invoke(case, 0)
    revise(case, patterns={'rm:' + RETIRED: dict(rc=71)}, env={'SCRUTINY_COLLECTOR_ACTION': 'uninstall'})
    result = invoke(case, 71)
    check(case.name + ' leftover directory is named', True, 'stage retained: /var/lib/scripts-underground/.scrutiny-collector.' in result['stderr'])
    check(case.name + ' no success message', False, 'Collector uninstalled.' in result['stdout'])
    revise(case, env={'SCRUTINY_COLLECTOR_ACTION': ''})
    invoke(case, 0)
    check(case.name + ' does not block a new installation', True, installed(case))
    case = fixture(work, 'uninstall-incomplete')
    write(case / 'root' / STATE / '.owner', OWNER + '\n', 0o600)
    revise(case, env={'SCRUTINY_COLLECTOR_ACTION': 'uninstall'})
    invoke(case, 0)
    check(case.name + ' never-installed units need no stop', [],
          [r for r in events(case, 'systemctl') if r['argv'][0] in ('stop', 'disable')])
    case = fixture(work, 'uninstall-unknown-state-files')
    invoke(case, 0)
    write(case / 'root' / STATE / 'operator-note', 'keep state note', 0o640)
    write(case / 'root' / STATE / 'home/operator-file', 'keep home file', 0o640)
    paths = [STATE + '/operator-note', STATE + '/home/operator-file', CONFIG, *PROTECTED]
    before = snapshot(case, paths)
    revise(case, env={'SCRUTINY_COLLECTOR_ACTION': 'uninstall'})
    invoke(case, 0)
    check(case.name + ' remove only named state files', before, snapshot(case, paths))


def helper_cases(work):
    code = r'''
[[ $(collector_normalize_endpoint 'http://[::1]:8080/base//') == 'http://[::1]:8080/base/' ]]
[[ $(collector_normalize_endpoint 'https://example.test/a"b') == 'https://example.test/a"b/' ]]
[[ $(collector_normalize_endpoint 'http://user:pass@example.test/base') == 'http://user:pass@example.test/base/' ]]
collector_claim_state
collector_has_marker .owner
if collector_has_marker .installed; then exit 87; fi
[[ $(collector_select_action) == install ]]
collector_mark_installed
[[ $(collector_select_action) == abort ]]
SCRUTINY_COLLECTOR_ACTION=update
[[ $(collector_select_action) == update ]]
'''
    case = fixture(work, 'named-helper-inputs', code=code)
    invoke(case, 0)
    for label, initial, expected in (('cleanup-only', 0, 72), ('original-error-wins', 41, 41)):
        code = 'COLLECTOR_STAGE=/data/owned-stage\nmkdir "$COLLECTOR_STAGE"\ntrap collector_cleanup EXIT\nexit ' + str(initial)
        case = fixture(work, label, code=code, faults={'rm:/data/owned-stage': dict(rc=72)})
        result = invoke(case, expected)
        check(case.name + ' retained cleanup stage reported', True, '/data/owned-stage' in result['stderr'])
        check(case.name + ' failed cleanup stage exists', True, (case / 'owned-stage').is_dir())


def main():
    if sys.argv[1:] == ['--worker']:
        worker()
        return
    if sys.argv[1:]:
        raise SystemExit('unknown fixture arguments')
    work = Path(tempfile.mkdtemp(prefix='scrutiny-collector.', dir=os.environ['TMPDIR']))
    print('Scrutiny collector fixture evidence: ' + str(work), flush=True)
    try:
        for cases in (fresh_cases, admission_cases, bootstrap_cases, framework_lifetime_cases, config_preservation_cases,
                      install_failure_cases, update_cases, uninstall_cases, helper_cases):
            cases(work)
    finally:
        write(work / 'checks.json', json.dumps(CHECKS, indent=2))
    failures = sum(not row['passed'] for row in CHECKS)
    print(f'SCRUTINY_COLLECTOR_RESULT checks={len(CHECKS)} failures={failures}', flush=True)
    raise SystemExit(1 if failures else 0)


if __name__ == '__main__':
    main()
