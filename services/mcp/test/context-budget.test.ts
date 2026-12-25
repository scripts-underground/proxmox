import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createApp } from '../src/index';
import budget from './context-budget.json';

test('advertised MCP instructions and tools stay within the recorded context budget', async () => {
  const app = createApp(async () => { throw new Error('MCP metadata should not fetch artifacts'); });
  const protocolVersion = '2025-11-25';
  async function rpc(method: string, params?: unknown) {
    const response = await app.fetch(new Request('http://fixture/mcp', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Accept: 'application/json, text/event-stream',
        'MCP-Protocol-Version': protocolVersion,
      },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
    }));
    assert.equal(response.status, 200);
    const { result, error } = await response.json();
    assert.equal(error, undefined);
    return result;
  }

  const { instructions } = await rpc('initialize', {
    protocolVersion, capabilities: {}, clientInfo: { name: 'fixture', version: '1' },
  });
  const { tools } = await rpc('tools/list');
  assert.equal(tools.length, 7);
  const inputs = tools.map(({ name, description, inputSchema }: {
    name: string; description: string; inputSchema: unknown;
  }) => ({ name, description, inputSchema }));
  assert.deepEqual({
    instructionsBytes: Buffer.byteLength(instructions),
    toolListInputJsonBytes: Buffer.byteLength(JSON.stringify(inputs)),
    toolListFullJsonBytes: Buffer.byteLength(JSON.stringify(tools)),
  }, budget, 'Review context changes before updating context-budget.json');

  for (const tool of tools) {
    assert.doesNotMatch(JSON.stringify(tool.inputSchema), /"\$schema"\s*:|-?9007199254740991/, tool.name);
    assert.doesNotMatch(JSON.stringify(tool.outputSchema), /"\$schema"\s*:|-?9007199254740991|"additionalProperties":\{\}|"propertyNames":\{"type":"string"\}/, tool.name);
    assert.equal(Object.hasOwn(tool._meta ?? {}, 'anthropic/alwaysLoad'), false, tool.name);
  }
});
