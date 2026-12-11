// Shared by integration and the before/after measurement. Run in CT 811 only.
import { Client, StreamableHTTPClientTransport } from '@modelcontextprotocol/client';
import { pathToFileURL } from 'node:url';
import assert from 'node:assert/strict';

export async function contextSizes(client, baseline = false, observe = () => {}) {
  const catalog = await client.listTools();
  const commandSchema = catalog.tools.find(tool => tool.name === 'build_install_command')?.inputSchema;
  const mirrorSchema = commandSchema?.properties?.mirror;
  const mirror = mirrorSchema?.enum?.[0];
  // Older workers require an advertised mirror. Current workers own the default.
  assert.ok(mirror || (mirrorSchema?.type === 'string' && !commandSchema.required?.includes('mirror')),
    'Worker did not advertise an install mirror or allow the default');
  const mirrorArgs = mirror ? { mirror } : {};
  const bytes = value => Buffer.byteLength(JSON.stringify(value));
  const rows = [{ sample: 'tools/list', payload_bytes: bytes(catalog) }];
  for (const [sample, name, args] of [
    ['search media server', 'search_scripts', { query: 'media server' }],
    ['get_script jellyfin', 'get_script', { type: 'lxc', slug: 'jellyfin' }],
    ['variables jellyfin default', 'get_script_variables', { type: 'lxc', slug: 'jellyfin' }],
    ['variables jellyfin all', 'get_script_variables', { type: 'lxc', slug: 'jellyfin', ...(!baseline ? { scope: 'all' } : {}) }],
    ['command cops', 'build_install_command', { type: 'lxc', slug: 'cops', ...mirrorArgs, values: {} }],
    ['list_tags default', 'list_tags', {}],
    ...(!baseline ? [
      ['get_script globnotes', 'get_script', { type: 'lxc', slug: 'globnotes' }],
      ['plan globnotes default', 'plan_deployment', { type: 'lxc', slug: 'globnotes', ...mirrorArgs, values: { var_brg: 'backbone', var_onboot: '0' } }],
      ['plan globnotes details', 'plan_deployment', { type: 'lxc', slug: 'globnotes', ...mirrorArgs, values: { var_brg: 'backbone', var_onboot: '0' }, include_details: true }],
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
    console.log(JSON.stringify(await contextSizes(client, process.argv.includes('--baseline')), null, 2));
  } finally { await client.close(); }
}
