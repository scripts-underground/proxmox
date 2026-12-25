import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { buildCommand, quote } from '../src/command';
import { checkCompatibility, domainReason, resolveValues, validDomain } from '../src/variables';
import { type Descriptor, type Detail, type Domain, type Manifest } from '../src/data';
import { budget, resultSize, RESULT_BUDGET } from '../src/results';
import { decodeCursor, windowPage } from '../src/catalogue';
import { checkRequest } from '../src/index';

export const descriptor = (name: string, overrides: Partial<Descriptor> = {}): Descriptor => ({ name, origin: 'script', label: name, help: null, sensitive: false,
  default: { kind: 'literal', value: '', operator: ':-' }, empty_semantics: 'uses_default', domain: { kind: 'string' }, evidence: [{ file: 'fixture', line: 1 }], ...overrides });
const manifest: Manifest = { schema_version: 1, generated_at: '', counts: { scripts: 1, lxc: 1, tags: 0 }, artifacts: [], site_url: 'https://fixture', revision: '1234567890abcdef', mirrors: { github: { url: 'https://raw.githubusercontent.com/scripts-underground/proxmox/main' }, codeberg: { url: 'https://codeberg.org/scripts-underground/proxmox/raw/branch/main' } } };

function runDownloadedStub(command: string, body: string, downloadStatus = 0) {
  return spawnSync('bash', ['-c', `curl() { printf '%s' "$FIXTURE_BODY"; return "$FIXTURE_STATUS"; }; export -f curl; ${command}`], {
    env: { ...process.env, FIXTURE_BODY: body, FIXTURE_STATUS: String(downloadStatus), var_cpu: '2' }, encoding: 'utf8', timeout: 5_000,
  });
}

test('POSIX quoting preserves hostile bytes in the real shell without running an installer', () => {
  for (const value of ["a'b $(printf INJECTED)", '`printf INJECTED`', 'two words', 'line1\nline2', 'cafe \u00e9 \ud83d\ude80', '', '$HOME; echo bad']) {
    const captured = execFileSync('bash', ['-c', `var_fixture=${quote(value)} env -0`]);
    const entry = captured.toString().split('\0').find(s => s.startsWith('var_fixture='));
    assert.equal(entry, `var_fixture=${value}`);
  }
});
test('command has exact default mode, mirror and quoted overrides', () => {
  const detail = { variables: [descriptor('var_fixture')], source: { path: 'scripts/lxc/fixture.sh' }, execution_context: 'run as root on the Proxmox host' } as Detail;
  const built = buildCommand(detail, manifest, 'codeberg', { var_fixture: "quote' $(false)\nnext" });
  assert.equal(built.valid, true);
  assert.match(built.command!, /^mode='default'/);
  const entries = runDownloadedStub(built.command!, 'env -0').stdout.split('\0');
  assert.ok(entries.includes("var_fixture=quote' $(false)\nnext"));
  assert.ok(entries.includes('mode=default'));
  assert.ok(entries.includes(`REPO_BASE=${manifest.mirrors.codeberg.url}`));
});
const copsCpuDetail = { variables: [descriptor('var_cpu', { domain: { kind: 'integer', min: 1 },
  default: { kind: 'literal', value: '1', operator: ':-' } })],
  source: { path: 'scripts/lxc/cops.sh' }, execution_context: 'run as root on the Proxmox host' } as Detail;

function readCopsCpuInShell(command: string) {
  const stub = 'var_cpu="${var_cpu:-1}"; printf "%s" "$var_cpu"';
  const result = runDownloadedStub(command, stub);
  assert.equal(result.status, 0, result.stderr);
  return result.stdout;
}

test('install command returns the download failure and does not run partial input', () => {
  const command = buildCommand(copsCpuDetail, manifest, 'github', {}).command!;
  const result = runDownloadedStub(command, 'printf partial', 18);
  assert.equal(result.stdout, '');
  assert.equal(result.status, 18);
});

test('install command fails on empty input and preserves the installer exit status', () => {
  const command = buildCommand(copsCpuDetail, manifest, 'github', {}).command!;
  assert.doesNotMatch(command, /\n/);
  assert.equal(runDownloadedStub(command, '\n').status, 1);
  const result = runDownloadedStub(command, 'printf success; exit 23');
  assert.equal(result.stdout, 'success');
  assert.equal(result.status, 23);
});

test('explicit COPS CPU equal to its default overrides the inherited shell value', () => {
  const built = buildCommand(copsCpuDetail, manifest, 'github', { var_cpu: '1' });
  assert.ok(built.command);
  assert.equal(readCopsCpuInShell(built.command), '1');
  assert.match(built.command, / var_cpu='1' /);
});

test('omitted COPS CPU stays out of the command and leaves the inherited value alone', () => {
  const built = buildCommand(copsCpuDetail, manifest, 'github', {});
  assert.ok(built.command);
  assert.doesNotMatch(built.command, / var_cpu=/);
  assert.equal(readCopsCpuInShell(built.command), '2');
});

test('explicit empty COPS CPU resets the inherited value to the script default', () => {
  const built = buildCommand(copsCpuDetail, manifest, 'github', { var_cpu: '' });
  assert.ok(built.command);
  assert.equal(readCopsCpuInShell(built.command), '1');
  assert.match(built.command, / var_cpu='' /);
});
test('domains match the Phase B facets, not advisory suggestions', () => {
  assert.equal(validDomain('0', { kind: 'integer', min: 1 }), false);
  assert.equal(validDomain('2', { kind: 'integer', min: 1, max: 4 }), true);
  assert.equal(validDomain('9007199254740993', { kind: 'integer', min: 1 }), true);
  assert.equal(validDomain('2\n', { kind: 'integer' }), false);
  assert.equal(validDomain('a\0b', { kind: 'string' }), false);
  assert.equal(validDomain('anything', { kind: 'string', suggestions: ['other'] }), true);
  assert.equal(validDomain('x\ny', { kind: 'string', pattern: '^x$' }), false);
  for (const value of ['main', 'release/v1', 'v1.2.3']) assert.equal(validDomain(value, { kind: 'git_ref' }), true);
  for (const value of ['-bad', 'foo..bar', 'a.lock', 'a/.b', 'a b', 'a@{b', 'a/', '@']) assert.equal(validDomain(value, { kind: 'git_ref' }), false);
  assert.equal(validDomain('abc1234', { kind: 'commit' }), true);
  assert.equal(validDomain('owner/repo', { kind: 'git_repo' }), true);
  assert.equal(validDomain('a', { kind: 'enum', values: ['b'] }), false);
  assert.equal(validDomain('12345', { kind: 'string', max_length: 4 }), false);
  assert.equal(validDomain('192.168.1.10', { kind: 'string', format: 'ipv4' }), true);
  assert.equal(validDomain('300.1.1.1', { kind: 'string', format: 'ipv4' }), false);
  assert.equal(validDomain('dhcp', { kind: 'string', format: 'ipv4_network' }), true);
  assert.equal(validDomain('10.0.0.1/24-10.0.0.9/24', { kind: 'string', format: 'ipv4_network' }), true);
  assert.equal(validDomain('/a/../b', { kind: 'string', format: 'absolute_path' }), false);
  assert.equal(validDomain('/data/app', { kind: 'string', format: 'absolute_path' }), true);
});
test('integer domains require unpadded decimal values', async t => {
  for (const value of ['0', '8', '100']) await t.test(`accept ${value}`, () => {
    assert.equal(domainReason(value, { kind: 'integer' }), undefined);
  });
  for (const value of ['08', '007', '+8', '8.0', '']) await t.test(`reject ${JSON.stringify(value)}`, () => {
    assert.equal(domainReason(value, { kind: 'integer' }), 'not_integer');
  });
  assert.equal(domainReason('', { kind: 'integer', allow_empty: true }), undefined);
});
test('command validation rejects an oversized padded seed list without emitting a command', () => {
  const name = 'var_lxc_kosmozoo_hosts';
  const detail = { variables: [descriptor(name, { domain: { kind: 'string', format: 'named_source_list' } })],
    source: { path: 'scripts/lxc/kosmozoo.sh' } } as Detail;
  const built = buildCommand(detail, manifest, 'github', { [name]: 'a=host' + ' '.repeat(50_000) });
  assert.equal(built.valid, false);
  assert.equal(built.command, null);
  assert.deepEqual(built.errors.map(({ code, variable }) => ({ code, variable })), [{ code: 'invalid_value', variable: name }]);
});
test('default domain limit counts code points and yields to an explicit limit', () => {
  const value = '\u{1f680}'.repeat(4096);
  assert.equal(validDomain(value, { kind: 'string' }), true);
  assert.equal(validDomain(value + 'a', { kind: 'string' }), false);
  assert.equal(validDomain(value + 'a', { kind: 'string', max_length: 4097 }), true);
  assert.equal(validDomain(value, { kind: 'string', max_length: 4095 }), false);
});
test('unknown and sensitive values rejected without echoing secrets', () => {
  const r = resolveValues([descriptor('var_pw', { sensitive: true })], { var_pw: 'NEVER_ECHO_THIS', evil: 'NEVER_ECHO_THIS' });
  assert.deepEqual(r.errors.map(e => e.code), ['unknown_variable', 'sensitive_variable']);
  assert.deepEqual(r.emitted, {});
  assert.ok(!JSON.stringify(r).includes('NEVER_ECHO_THIS'));
});

test('IPv4 ranges require a shared prefix and numeric ascending order', () => {
  const domain: Domain = { kind: 'string', format: 'ipv4_network' };
  for (const value of ['dhcp', '10.0.0.1/24', '10.0.0.9/24-10.0.0.10/24', '10.0.0.1/24-10.0.0.1/24']) {
    assert.equal(validDomain(value, domain), true, value);
  }
  for (const value of ['10.0.0.1/24-10.0.0.9/25', '10.0.0.10/24-10.0.0.9/24', '10.0.0.08/24-10.0.0.10/24']) {
    assert.equal(domainReason(value, domain), 'invalid_format', value);
  }
});

test('canonical absolute paths reject trailing separators without changing the normalizing format', () => {
  const domain: Domain = { kind: 'string', format: 'canonical_absolute_path' };
  assert.equal(validDomain('/data/app', domain), true);
  for (const value of ['/data/app/', '/data//app', '/', '/data/../app', '/data/./app', 'data/app']) {
    assert.equal(domainReason(value, domain), 'invalid_format', value);
  }
  assert.equal(validDomain('/data/app/', { kind: 'string', format: 'absolute_path' }), true);
});

test('seed lists require unique names, supported addresses and bounded decimal ports', () => {
  const domain: Domain = { kind: 'string', format: 'named_source_list', allow_empty: true };
  for (const value of ['', ' ', 'one=localhost', ' One = host:00080 , one = folder:/disk/not-mounted here ', 'a=host:65535']) {
    assert.equal(validDomain(value, domain), true, value);
  }
  for (const value of ['one', 'a=host,a=other', 'a=', 'a=b,', 'a=b,,c=d', 'a=b, ,c=d', 'a=http://host', 'a=two words', 'two names=host', '\u00a0a=host',
    'a=folder:relative', 'a=b:0', 'a=b:65536', 'a=b:99999999999999999', 'a=folder:/b\nc']) {
    assert.equal(domainReason(value, domain), 'invalid_format', value);
  }
});
test(':- versus - semantics and commit > tag > branch', () => {
  const commit = descriptor('var_lxc_pinned_commit', { domain: { kind: 'commit', allow_empty: true }, default: { kind: 'literal', value: 'abc1234', operator: ':-' } });
  const tag = descriptor('var_lxc_git_tag', { domain: { kind: 'git_ref', allow_empty: true } });
  const omitted = resolveValues([commit, tag], { var_lxc_git_tag: 'v1' });
  assert.equal(omitted.errors[0].code, 'shadowed_by_default');
  assert.equal(omitted.errors[0].requested_selection?.mode, 'tag');
  assert.equal(omitted.errors[0].effective_selection?.value, 'abc1234');
  assert.equal(omitted.errors[0].blocking_variable, commit.name);
  assert.equal(omitted.errors[0].default?.operator, ':-');
  assert.match(omitted.errors[0].message, /omitted/);
  assert.equal(resolveValues([commit, tag], { var_lxc_pinned_commit: '', var_lxc_git_tag: 'v1' }).errors[0].code, 'cannot_clear_default');
  const clearable = { ...commit, default: { ...commit.default, operator: '-' as const }, empty_semantics: 'empty_allowed' as const };
  assert.deepEqual(resolveValues([clearable, tag], { var_lxc_pinned_commit: '', var_lxc_git_tag: 'v1' }).errors, []);
  assert.equal(resolveValues([clearable, tag], { var_lxc_git_tag: 'v1' }).errors[0].code, 'shadowed_by_default');
  const both = resolveValues([commit, tag], { var_lxc_pinned_commit: '1234567', var_lxc_git_tag: 'v1' });
  assert.equal(both.errors.length, 0);
  assert.ok(both.warnings.length);
  assert.equal((both.warnings[0] as any).code, 'selection_shadowed');
  assert.deepEqual(resolveValues([commit, tag], { var_lxc_pinned_commit: '' }).errors, []);
  const branch = descriptor('var_lxc_git_branch', { domain: { kind: 'git_ref' } });
  const defaultTag = { ...tag, default: { ...tag.default, value: 'v2' } };
  assert.equal(resolveValues([defaultTag, branch], { var_lxc_git_branch: 'main' }).errors[0].blocking_variable, tag.name);
  assert.equal(resolveValues([descriptor('var_expr', { default: { kind: 'expression', value: '$(hostname)' } })], {}).effective_values.var_expr, null);
});
test('invalid values are self-correcting and huge decimal values are compared exactly', () => {
  const domain = { kind: 'integer' as const, min: 256, max: '9223372036854775807', unit: 'MiB', bounds_scope: { min: 'framework policy', max: 'signed 64-bit comparison' }, example: '4096' };
  const ram = descriptor('var_ram', { domain, default: { kind: 'literal', value: '1024', operator: ':-' } });
  for (const [value, reason] of [['100', 'below_minimum'], ['x', 'not_integer'], ['9223372036854775808', 'above_maximum'], ['9'.repeat(33), 'above_maximum']]) {
    const r = resolveValues([ram], { var_ram: value });
    assert.equal(r.errors[0].reason, reason); assert.deepEqual(r.errors[0].expected, domain);
    assert.equal(r.errors[0].example, '4096'); assert.match(r.errors[0].message, /MiB.*framework policy/);
  }
  assert.equal(validDomain('9223372036854775807', domain), true);
  assert.equal(validDomain('8796093022207', { kind: 'integer', max: 8796093022207 }), true);
  assert.equal(domainReason('8796093022208', { kind: 'integer', max: 8796093022207 }), 'above_maximum');
  assert.equal(domainReason('no', { kind: 'enum', values: ['yes'] }), 'not_in_enum');
  const ns = descriptor('var_ns', { domain: { kind: 'string', pattern: '^-nameserver[= ][0-9.]+$', example: '-nameserver=1.1.1.1' } });
  assert.equal(resolveValues([ns], { var_ns: '1.1.1.1' }).errors[0].example, '-nameserver=1.1.1.1');
});
test('explicit empty inputs diagnose default restoration for every accepted variable', () => {
  const inputs = [
    descriptor('var_lxc_pinned_commit', { default: { kind: 'literal', value: '93107c5', operator: ':-' } }),
    descriptor('var_cpu', { domain: { kind: 'integer', min: 1 }, default: { kind: 'literal', value: '2', operator: ':-' } }),
    descriptor('var_optional'),
    descriptor('var_expression', { default: { kind: 'expression', value: '$(never-run)', operator: ':-' } }),
    descriptor('var_host', { default: { kind: 'host_derived', value: 'NEXTID', operator: ':-' } })
  ];
  const result = resolveValues(inputs, Object.fromEntries(inputs.map(d => [d.name, ''])));
  assert.deepEqual(result.errors, []);
  assert.deepEqual(result.emitted, Object.fromEntries(inputs.map(d => [d.name, ''])));
  const warnings = result.warnings.filter(w => typeof w !== 'string' && w.code === 'empty_uses_default');
  assert.deepEqual(warnings.map(w => typeof w !== 'string' && [w.variable, w.default_value]), [
    ['var_lxc_pinned_commit', '93107c5'], ['var_cpu', '2'], ['var_optional', ''], ['var_expression', null], ['var_host', null]
  ]);
  assert.deepEqual(result.effective_values, { var_lxc_pinned_commit: '93107c5', var_cpu: '2', var_optional: '', var_expression: null, var_host: null });
  const emptyAllowed = descriptor('var_clearable', { default: { kind: 'literal', value: '', operator: '-' }, empty_semantics: 'empty_allowed' });
  assert.deepEqual(resolveValues([emptyAllowed], { var_clearable: '' }).emitted, { var_clearable: '' });
  for (const [descriptors, values] of [[inputs, {}], [inputs, { var_cpu: '3' }], [[emptyAllowed], { var_clearable: '' }]] as [Descriptor[], Record<string, string>][]) {
    assert.ok(!resolveValues(descriptors, values).warnings.some(w => typeof w !== 'string' && w.code === 'empty_uses_default'));
  }
  const rejected = resolveValues([descriptor('var_secret', { sensitive: true })], { var_secret: '' });
  assert.equal(rejected.errors[0].code, 'sensitive_variable');
  assert.ok(!rejected.warnings.some(w => typeof w !== 'string' && w.code === 'empty_uses_default'), 'refused secrets are never resolved');
});
test('compatibility rejects negative evidence but does not invent support lists', () => {
  const facts = { declared_target: { os: 'debian', version: '13' }, package_managers: [{ manager: 'apt', command: 'apt', hook: 'install_script', evidence: [{ file: 'scripts/lxc/jellyfin.sh', line: 41 }] }], requirements: [] };
  assert.deepEqual(checkCompatibility(facts, { var_os: 'debian', var_version: '13' }), { errors: [], warnings: [] });
  const alpine = checkCompatibility(facts, { var_os: 'alpine', var_version: '3.22' });
  assert.equal(alpine.errors[0].code, 'incompatible_os'); assert.equal(alpine.errors[0].evidence?.[0].line, 41);
  const ubuntu = checkCompatibility(facts, { var_os: 'ubuntu', var_version: '24.04' });
  assert.equal(ubuntu.errors.length, 0); assert.match(ubuntu.warnings[0] as string, /not verified for this script/);
  for (const os of ['constructor', '__proto__', 'toString']) {
    const unknown = checkCompatibility(facts, { var_os: os, var_version: '1' });
    assert.deepEqual(unknown.errors, []);
    assert.match(unknown.warnings[0] as string, /not verified for this script/);
  }
  assert.equal(checkCompatibility({ ...facts, package_managers: [] }, { var_os: 'alpine', var_version: '3.22' }).errors.length, 0);
  for (const requirement of [{ kind: 'target', os: 'ubuntu', version: '24.04', message: 'Strata guard', evidence: [] }, { kind: 'target', os: 'debian', version: '12', message: 'Frigate guard', evidence: [] }, { kind: 'libc', excluded_os: ['alpine'], message: 'glibc >=2.27', evidence: [] }]) {
    assert.equal(checkCompatibility({ ...facts, package_managers: [], requirements: [requirement] }, { var_os: 'alpine', var_version: '3.22' }).errors[0].code, 'incompatible_os');
  }
});
test('detailed command results state moving-main provenance even when invalid', () => {
  const detail = { variables: [descriptor('var_cpu', { domain: { kind: 'integer', min: 1 } })], source: { path: 'scripts/lxc/fixture.sh' }, execution_context: 'run as root on the Proxmox host' } as Detail;
  for (const values of [{}, { var_cpu: '0' }] as Record<string, string>[]) {
    const r = buildCommand(detail, manifest, 'github', values, true);
    assert.equal(r.installer_tracking_ref, 'main'); assert.equal(r.installer_pinned, false);
    assert.deepEqual(r.warnings, []);
    assert.equal(r.notices?.length, 2, 'no host-default notice when all defaults resolve');
    assert.ok(r.notices?.some(notice => notice.includes('Syntactic validation only')));
    assert.ok(r.notices?.some(notice => notice.includes('may differ from inspected code')));
  }
});
test('compact commands always report installer provenance while keeping notices opt-in', () => {
  const detail = { variables: [descriptor('var_cpu', { origin: 'framework', domain: { kind: 'integer', min: 1 }, default: { kind: 'literal', value: '2' } })],
    source: { path: 'scripts/lxc/fixture.sh' }, execution_context: 'run as root on the Proxmox host' } as Detail;
  const compact = buildCommand(detail, manifest, 'github', { var_cpu: '3' });
  const compactKeys = ['valid', 'command', 'errors', 'warnings', 'installer_tracking_ref', 'installer_pinned', 'revision'].sort();
  assert.deepEqual(Object.keys(compact).sort(), compactKeys);
  assert.equal(compact.valid, true); assert.match(compact.command!, /var_cpu='3'/);
  const invalid = buildCommand(detail, manifest, 'github', { var_cpu: '0' });
  assert.deepEqual(Object.keys(invalid).sort(), compactKeys);
  assert.equal(invalid.valid, false); assert.match(invalid.errors[0].guidance, /names=\["var_cpu"\]/);
  for (const result of [compact, invalid]) {
    assert.equal(result.installer_tracking_ref, 'main');
    assert.equal(result.installer_pinned, false);
  }
  assert.match(buildCommand(detail, manifest, 'github', { unknown: 'x' }).errors[0].guidance, /scope="all"/);
  const detailed = buildCommand(detail, manifest, 'github', { var_cpu: '3' }, true);
  assert.deepEqual(detailed.effective_values, { var_cpu: '3' });
  assert.equal(detailed.command, compact.command); assert.deepEqual(detailed.errors, compact.errors);
  assert.equal(detailed.installer_pinned, false);
  assert.equal(detailed.execution_context, detail.execution_context);
});
test('byte budget shrinks pages without losing identifiers or accepting changed filters', () => {
  const items = Array.from({ length: 25 }, (_, id) => ({ id, text: '\u00e9'.repeat(1000) }));
  const p = windowPage(items, 0, 25, manifest.revision, 'scope', rows => ({ items: rows, total: items.length }));
  assert.ok(p.items.length < 25); assert.ok(resultSize(p) <= RESULT_BUDGET);
  assert.deepEqual(p.items, items.slice(0, p.items.length)); assert.equal(p.total, 25);
  assert.equal(decodeCursor(p.next_cursor!, 'scope')?.offset, p.items.length);
  assert.throws(() => decodeCursor(p.next_cursor!, 'other'));
  assert.throws(() => budget({ huge: 'x'.repeat(RESULT_BUDGET) }), /24 KiB/);
});
test('Host allowlist canonicalizes and Origin must be explicitly allowed', () => {
  assert.equal(checkRequest(new Request('http://mcp.home/'), { ALLOWED_HOSTS: 'MCP.HOME.' }), undefined);
  assert.equal(checkRequest(new Request('http://evil.home/'), { ALLOWED_HOSTS: 'mcp.home' })?.status, 421);
  assert.equal(checkRequest(new Request('http://mcp.home/', { headers: { Origin: 'https://evil.test' } }), {})?.status, 403);
  assert.equal(checkRequest(new Request('http://mcp.home/', { headers: { Origin: 'https://allowed.test' } }), { ALLOWED_ORIGINS: 'https://allowed.test' }), undefined);
});
