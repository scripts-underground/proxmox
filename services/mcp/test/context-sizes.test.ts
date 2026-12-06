import { test } from 'node:test';
import assert from 'node:assert/strict';
// @ts-expect-error The standalone harness is JS; the production worker is TS.
import { contextSizes } from './context-sizes.mjs';

test('context sizes use the target worker mirror without a separate artifact URL', async () => {
  for (const baseline of [true, false]) {
    const calls: { name: string; arguments: { mirror?: string } }[] = [];
    const client = {
      async listTools() {
        return { tools: [{ name: 'build_install_command', inputSchema: { properties: { mirror: { enum: ['private-mirror'] } } } }] };
      },
      async callTool(call: typeof calls[number]) {
        calls.push(call);
        return { structuredContent: {} };
      }
    };
    await contextSizes(client, baseline);
    assert.deepEqual(calls.filter(call => call.arguments.mirror).map(call => [call.name, call.arguments.mirror]), [
      ['build_install_command', 'private-mirror'],
      ...(!baseline ? [['plan_deployment', 'private-mirror'], ['plan_deployment', 'private-mirror']] : [])
    ]);
  }
});
