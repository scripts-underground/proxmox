import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createApp } from '../src/index';
import { sha256, type Descriptor, type Detail } from '../src/data';
import { result, resultTextBytes } from '../src/results';
import budget from './flow-budget.json';

const revision = '1234567890abcdef';
const identity = { type: 'lxc', slug: 'jellyfin' } as const;

function descriptor(origin: Descriptor['origin'], [name, label, value]: readonly [string, string, string | null]): Descriptor {
  return { name: `var_${name}`, origin, label, help: null, sensitive: false, empty_semantics: 'uses_default',
    default: value === null ? { kind: 'host_derived' } : { kind: 'literal', value, operator: ':-' },
    domain: { kind: 'string' }, evidence: [{ file: 'fixture.sh', line: 1 }] };
}

async function fixture() {
  const scriptVariables = [
    ['cpu', 'CPU cores', '2'], ['ram', 'Memory', '2048'], ['disk', 'Root disk size', '8'],
    ['os', 'Operating system', 'debian'], ['version', 'OS version', '13'],
    ['unprivileged', 'Unprivileged container', '1'], ['tags', 'Tags', 'media;video'],
    ['lxc_jellyfin_channel', 'Release channel', 'stable'],
  ] as const;
  const frameworkVariables = [
    ['brg', 'Bridge', 'vmbr0'], ['ctid', 'Container ID', null], ['container_storage', 'Root storage', ''],
    ['template_storage', 'Template storage', ''], ['onboot', 'Autostart', '1'], ['hostname', 'Hostname', 'jellyfin'],
    ['net', 'IPv4 address', 'dhcp'], ['gateway', 'IPv4 gateway', ''], ['ipv6', 'IPv6 mode', 'none'],
    ['ipv6_method', 'IPv6 method', 'none'], ['ipv6_addr', 'IPv6 address', ''], ['ipv6_gateway', 'IPv6 gateway', ''],
    ['mtu', 'MTU', ''], ['vlan', 'VLAN tag', ''], ['mac', 'MAC address', ''], ['apt_cacher', 'APT cache', ''],
    ['apt_cacher_ip', 'APT cache address', ''], ['timezone', 'Time zone', ''], ['ns', 'DNS server', ''],
    ['searchdomain', 'DNS search domain', ''], ['ssh', 'Enable SSH', '0'], ['ssh_authorized_key', 'SSH public key', ''],
    ['verbose', 'Verbose output', '0'], ['protection', 'Protection', '0'], ['nesting', 'Nesting', '1'],
  ] as const;
  const variables = [...scriptVariables.map(row => descriptor('script', row)), ...frameworkVariables.map(row => descriptor('framework', row))];
  variables[0].domain = { kind: 'integer', min: 1, max: 128, unit: 'cores', bounds_scope: { min: 'framework config-file policy', max: 'framework config-file policy' }, example: '4' };
  const entry = { ...identity, id: 'lxc/jellyfin', title: 'Jellyfin',
    description: 'Jellyfin is a media server for streaming your movie, television and music library. Organize your own collection and watch it from a browser, a television client or another device on your network.',
    tags: ['media', 'video'], cpu: 2, ram: 2048, disk: 8, port: 8096, url: 'https://fixture/lxc/jellyfin',
    flags: Object.fromEntries(['addon', 'alpine', 'api', 'arch', 'backup', 'database', 'docker', 'gpu', 'gui', 'ha', 'migration', 'network', 'nodejs', 'proxy', 'python', 'root', 'ssh', 'update', 'vm'].map(flag => [flag, false])),
  };
  const detail: Detail = { ...entry, schema_version: 1, notes_markdown: 'The web interface is available at port 8096. Configure your own media library after installation.',
    links: { repo: 'https://github.com/jellyfin/jellyfin', site: 'https://jellyfin.org' }, execution_context: 'run as root on the Proxmox host',
    variables, source: { path: 'scripts/lxc/jellyfin.sh', artifact_path: 'source/lxc/jellyfin.sh', sha256: 'a'.repeat(64) },
    compatibility: { declared_target: { os: 'debian', version: '13' },
      package_managers: [{ manager: 'apt', command: 'apt', hook: 'install_script', evidence: [{ file: 'fixture.sh', line: 10 }] }], requirements: [] },
    deployment: { authored: { status: 'current', reviewed_against: { installer_commit: 'b'.repeat(40) },
      runtimes: [{ name: 'Jellyfin', version_policy: 'moving', used_for: ['runtime'] }],
      warnings: ['Review media and configuration mounts before updating.'] },
      observed: { status: 'partial', counts: { package_command: 3, service_definition: 1 } }, conflicts: [],
      framework: { artifact_path: 'framework/lxc.json' }, sections: {
        effects: { artifact_path: 'deployment/lxc/jellyfin/effects.json', total: 4 },
        verification: { artifact_path: 'deployment/lxc/jellyfin/verification.json', total: 2 },
        persistence: { artifact_path: 'deployment/lxc/jellyfin/persistence.json', total: 2 },
      } } };
  const second = { ...entry, id: 'lxc/emby', slug: 'emby', title: 'Emby',
    description: 'Emby is a media server for a personal collection.', tags: ['media', 'audio'], url: 'https://fixture/lxc/emby' };
  const files = new Map([
    ['index.json', JSON.stringify({ schema_version: 1, scripts: [entry, second] })],
    ['tags.json', JSON.stringify({ audio: 1, media: 2, video: 1 })],
    ['scripts/lxc/jellyfin.json', JSON.stringify(detail)],
  ]);
  const base = `/agent/v1/${revision}/`;
  const artifacts = await Promise.all([...files].map(async ([path, text]) => ({
    path: (base + path).slice(1), sha256: await sha256(new TextEncoder().encode(text)),
  })));
  return createApp(async input => {
    const path = new URL(String(input)).pathname;
    if (path.endsWith('/manifest.json')) return Response.json({ schema_version: 1, revision, artifacts,
      generated_at: '2026-11-14T00:00:00Z', counts: { scripts: 2, lxc: 2, tags: 3 },
      mirrors: { github: { url: 'https://fixture/main' } } });
    const body = path.startsWith(base) ? files.get(path.slice(base.length)) : undefined;
    return new Response(body, { status: body === undefined ? 404 : 200 });
  });
}

const calls = [
  ['search_scripts', { query: 'media server' }],
  ['list_tags', {}],
  ['get_script', identity],
  ['get_script_variables', identity],
  ['plan_deployment', { ...identity, values: { var_cpu: '4' } }],
  ['build_install_command', { ...identity, values: { var_cpu: '4' } }],
] as const;

async function call(app: ReturnType<typeof createApp>, name: string, args: object) {
  const response = await app.fetch(new Request('http://fixture/mcp', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream', 'MCP-Protocol-Version': '2025-11-25' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name, arguments: args } }),
  }), { ARTIFACTS_BASE_URL: 'https://fixture' });
  assert.equal(response.status, 200);
  const { result, error } = await response.json();
  assert.equal(error, undefined);
  return result;
}

test('MCP workflow result text stays within the recorded flow budget', async () => {
  const app = await fixture();
  const sizes: Record<string, number> = {};
  for (const [name, args] of calls) {
    const response = await call(app, name, args);
    assert.notEqual(response.isError, true, JSON.stringify(response));
    assert.ok(response.structuredContent);
    sizes[name] = Buffer.byteLength(response.content[0].text);
  }
  const total = Object.values(sizes).reduce((sum, size) => sum + size, 0);
  assert.deepEqual({ ...sizes, total }, budget, 'Review context changes before updating flow-budget.json');
});

test('resultTextBytes measures only UTF-8 text parts, including tool errors', () => {
  assert.equal(resultTextBytes({ content: [
    { type: 'text', text: '\u00e9' }, { type: 'image' }, { type: 'text', text: '\ud83d\ude80' },
  ] }), 6);
  const error = result({ error: { code: 'example', message: 'Caf\u00e9' } }, true);
  assert.equal(resultTextBytes(error), Buffer.byteLength(error.content[0].text));
});

test('registered handlers log result bytes for success and tool errors without logging content', async t => {
  const app = await fixture();
  const logged = t.mock.method(console, 'log', (_message: unknown) => {});
  for (const args of [{}, { cursor: 'NOT_A_CURSOR' }]) {
    const response = await call(app, 'list_tags', args);
    const line = JSON.parse(String(logged.mock.calls.at(-1)?.arguments[0]));
    assert.deepEqual(line, { tool: 'list_tags', outcome: 'cursor' in args ? 'invalid_value' : 'ok',
      latency_ms: line.latency_ms, result_bytes: Buffer.byteLength(response.content[0].text) });
    assert.equal(Boolean(response.isError), 'cursor' in args);
  }
});
