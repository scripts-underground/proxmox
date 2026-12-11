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

test('context sizes use the current worker default when no mirror enum is advertised', async () => {
  const samples: { name: string; arguments: { mirror?: string } }[] = [];
  const client = {
    async listTools() {
      return { tools: [{ name: 'build_install_command', inputSchema: {
        properties: { mirror: { type: 'string', minLength: 1, maxLength: 64 } }, required: ['type', 'slug', 'values'],
      } }] };
    },
    async callTool(call: typeof samples[number]) {
      if (['build_install_command', 'plan_deployment'].includes(call.name)) samples.push(call);
      return { structuredContent: {} };
    }
  };
  await contextSizes(client);
  assert.deepEqual(samples.map(call => call.name), ['build_install_command', 'plan_deployment', 'plan_deployment']);
  assert.ok(samples.every(call => !Object.hasOwn(call.arguments, 'mirror')));
});
