import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { buildCommand, quote } from '../src/command';
import { resolveValues, validDomain } from '../src/variables';
import { type Descriptor, type Detail, type Manifest } from '../src/data';
import { budget, resultSize, RESULT_BUDGET } from '../src/results';
import { decodeCursor, page } from '../src/catalogue';
import { checkRequest } from '../src/index';

export const descriptor = (name: string, overrides: Partial<Descriptor> = {}): Descriptor => ({ name, origin: 'script', label: name, help: null, sensitive: false,
  default: { kind: 'literal', value: '', operator: ':-' }, empty_semantics: 'uses_default', domain: { kind: 'string' }, evidence: [{ file: 'fixture', line: 1 }], ...overrides });
const manifest: Manifest = { schema_version: 1, generated_at: '', counts: { scripts: 1, lxc: 1, tags: 0 }, artifacts: [], site_url: 'https://fixture', revision: '1234567890abcdef', mirrors: { github: { url: 'https://raw.githubusercontent.com/scripts-underground/proxmox/main' }, codeberg: { url: 'https://codeberg.org/scripts-underground/proxmox/raw/branch/main' } } };

test('POSIX quoting preserves hostile bytes in the real shell without running an installer', () => {
  for (const value of ["a'b $(printf INJECTED)", '`printf INJECTED`', 'two words', 'line1\nline2', 'cafe \u00e9 \ud83d\ude80', '', '$HOME; echo bad']) {
    const captured = execFileSync('bash', ['-c', `var_fixture=${quote(value)} env -0`]);
    const entry = captured.toString().split('\0').find(s => s.startsWith('var_fixture='));
    assert.equal(entry, `var_fixture=${value}`);
  }
});
test('command has exact default mode, mirror and non-default overrides', () => {
  const detail = { variables: [descriptor('var_fixture')], source: { path: 'scripts/lxc/fixture.sh' }, execution_context: 'run as root on the Proxmox host' } as Detail;
  const built = buildCommand(detail, manifest, 'codeberg', { var_fixture: "quote' $(false)\nnext" });
  assert.equal(built.valid, true);
  assert.match(built.command!, /^mode='default'/);
  const prefix = built.command!.slice(0, built.command!.lastIndexOf(' bash -c '));
  const entries = execFileSync('bash', ['-c', `${prefix} env -0`]).toString().split('\0');
  assert.ok(entries.includes("var_fixture=quote' $(false)\nnext"));
  assert.ok(entries.includes('mode=default'));
  assert.ok(entries.includes(`REPO_BASE=${manifest.mirrors.codeberg.url}`));
  assert.ok(!buildCommand(detail, manifest, 'github', {}).command!.includes('var_fixture='));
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
test('unknown and sensitive values rejected without echoing secrets', () => {
  const r = resolveValues([descriptor('var_pw', { sensitive: true })], { var_pw: 'NEVER_ECHO_THIS', evil: 'NEVER_ECHO_THIS' });
  assert.deepEqual(r.errors.map(e => e.code), ['unknown_variable', 'sensitive_variable']);
  assert.ok(!JSON.stringify(r).includes('NEVER_ECHO_THIS'));
});
test(':- versus - semantics and commit > tag > branch', () => {
  const commit = descriptor('var_lxc_pinned_commit', { domain: { kind: 'commit', allow_empty: true }, default: { kind: 'literal', value: 'abc1234', operator: ':-' } });
  const tag = descriptor('var_lxc_git_tag', { domain: { kind: 'git_ref', allow_empty: true } });
  assert.equal(resolveValues([commit, tag], { var_lxc_git_tag: 'v1' }).errors[0].code, 'cannot_clear_default');
  assert.equal(resolveValues([commit, tag], { var_lxc_pinned_commit: '', var_lxc_git_tag: 'v1' }).errors[0].code, 'cannot_clear_default');
  const clearable = { ...commit, default: { ...commit.default, operator: '-' as const }, empty_semantics: 'empty_allowed' as const };
  assert.deepEqual(resolveValues([clearable, tag], { var_lxc_pinned_commit: '', var_lxc_git_tag: 'v1' }).errors, []);
  assert.equal(resolveValues([clearable, tag], { var_lxc_git_tag: 'v1' }).warnings[0], 'var_lxc_pinned_commit takes precedence over var_lxc_git_tag.');
  const both = resolveValues([commit, tag], { var_lxc_pinned_commit: '1234567', var_lxc_git_tag: 'v1' });
  assert.equal(both.errors.length, 0);
  assert.ok(both.warnings.length);
  assert.equal(resolveValues([descriptor('var_expr', { default: { kind: 'expression', value: '$(hostname)' } })], {}).effective_values.var_expr, null);
});
test('byte budget shrinks pages without losing identifiers or accepting changed filters', () => {
  const p = page(Array.from({ length: 25 }, (_, id) => ({ id, text: '\u00e9'.repeat(1000) })), 0, 25, manifest.revision, 'scope');
  assert.ok(p.items.length < 25); assert.ok(resultSize(p) <= RESULT_BUDGET);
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
