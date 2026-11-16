// Shared by integration and the before/after measurement. Run in CT 811 only.
import { Client, StreamableHTTPClientTransport } from '@modelcontextprotocol/client';
import { pathToFileURL } from 'node:url';
import assert from 'node:assert/strict';

export async function contextSizes(client, baseline = false, observe = () => {}, manifest) {
  const mirror = Object.keys(manifest.mirrors)[0];
  assert.ok(mirror, 'Published manifest must offer an install mirror');
  const bytes = value => Buffer.byteLength(JSON.stringify(value));
  const rows = [{ sample: 'tools/list', payload_bytes: bytes(await client.listTools()) }];
  for (const [sample, name, args] of [
    ['search media server', 'search_scripts', { query: 'media server' }],
    ['get_script jellyfin', 'get_script', { type: 'lxc', slug: 'jellyfin' }],
    ['variables jellyfin default', 'get_script_variables', { type: 'lxc', slug: 'jellyfin' }],
    ['variables jellyfin all', 'get_script_variables', { type: 'lxc', slug: 'jellyfin', ...(!baseline ? { scope: 'all' } : {}) }],
    ['command cops', 'build_install_command', { type: 'lxc', slug: 'cops', mirror, values: {} }],
    ['list_tags default', 'list_tags', {}],
    ...(!baseline ? [
      ['get_script globnotes', 'get_script', { type: 'lxc', slug: 'globnotes' }],
      ['plan globnotes default', 'plan_deployment', { type: 'lxc', slug: 'globnotes', mirror, values: { var_brg: 'backbone', var_onboot: '0' } }],
      ['plan globnotes details', 'plan_deployment', { type: 'lxc', slug: 'globnotes', mirror, values: { var_brg: 'backbone', var_onboot: '0' }, include_details: true }],
      ...['effects', 'verification', 'persistence', 'framework'].map(section => [`globnotes ${section}`, 'get_script', { type: 'lxc', slug: 'globnotes', section }])
    ] : [])
  ]) {
    const response = await client.callTool({ name, arguments: args });
    observe(name, args, response);
    if (response.isError) throw new Error(JSON.stringify(response));
    rows.push({ sample, payload_bytes: bytes(response.structuredContent), result_bytes: bytes(response) });
  }
  return rows;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const client = new Client({ name: 'context-sizes', version: '1' });
  try {
    await client.connect(new StreamableHTTPClientTransport(new URL(process.argv[2])));
    const response = await fetch(`${process.env.ARTIFACTS_BASE_URL ?? 'http://127.0.0.1:8000'}/agent/v1/manifest.json`);
    assert.equal(response.status, 200);
    console.log(JSON.stringify(await contextSizes(client, process.argv.includes('--baseline'), undefined, await response.json()), null, 2));
  } finally { await client.close(); }
}
