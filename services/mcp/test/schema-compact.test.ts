import { test } from 'node:test';
import assert from 'node:assert/strict';
import { compactInputSchema } from '../src/schema-compact';

test('compaction removes generated metadata but preserves input constraints', () => {
  const constraints = {
    type: 'string', description: 'Script slug', minLength: 1, maxLength: 128,
    pattern: '^[a-z0-9-]+$', enum: ['caddy', 'nginx'], default: 'caddy',
  };
  const schema = {
    $schema: 'https://json-schema.org/draft/2020-12/schema',
    type: 'object',
    additionalProperties: false,
    required: ['slug', 'type'],
    properties: {
      slug: constraints,
      type: { const: 'lxc' },
      offset: { type: 'integer', minimum: Number.MIN_SAFE_INTEGER, maximum: Number.MAX_SAFE_INTEGER },
      limit: { type: 'integer', minimum: 1, maximum: 100 },
      values: { type: 'object', maxProperties: 64, additionalProperties: true },
      tags: {
        type: 'array', maxItems: 64,
        items: { type: 'object', additionalProperties: { type: 'integer', minimum: 0, maximum: Number.MAX_SAFE_INTEGER } },
      },
    },
  };
  const original = structuredClone(schema);
  assert.deepEqual(compactInputSchema(schema), {
    type: 'object',
    additionalProperties: false,
    required: ['slug', 'type'],
    properties: {
      slug: constraints,
      type: { const: 'lxc' },
      offset: { type: 'integer' },
      limit: { type: 'integer', minimum: 1, maximum: 100 },
      values: { type: 'object', maxProperties: 64 },
      tags: { type: 'array', maxItems: 64, items: { type: 'object', additionalProperties: { type: 'integer', minimum: 0 } } },
    },
  });
  assert.deepEqual(schema, original);
});

test('compaction flattens bare anyOfs and drops bare null only from optional property unions', () => {
  const nullable = { anyOf: [{ anyOf: [{ type: 'string' }, { anyOf: [{ type: 'null' }, { type: 'integer' }] }] }] };
  const constrainedUnion = {
    anyOf: [{ type: 'number' }, { type: 'integer' }],
    minimum: 1,
  };
  const withNull = { anyOf: [{ type: 'string' }, { type: 'null' }, { type: 'integer' }] };
  const nullOnly = { anyOf: [{ type: 'null' }] };
  assert.deepEqual(compactInputSchema({
    type: 'object', required: ['required'],
    properties: {
      optional: { ...nullable, description: 'Optional selector' },
      required: nullable,
      array: { type: 'array', items: nullable },
      constrained: { anyOf: [constrainedUnion, { type: 'string' }] },
      nullOnly,
    },
  }), {
    type: 'object', required: ['required'],
    properties: {
      optional: { anyOf: [{ type: 'string' }, { type: 'integer' }], description: 'Optional selector' },
      required: withNull,
      array: { type: 'array', items: withNull },
      constrained: { anyOf: [constrainedUnion, { type: 'string' }] },
      nullOnly,
    },
  });
});

test('compaction leaves schema-like property names and literal values intact', () => {
  const literal = { $schema: 'literal', additionalProperties: true, maximum: Number.MAX_SAFE_INTEGER };
  const schema = {
    type: 'object',
    properties: {
      $schema: { const: literal, default: literal },
      additionalProperties: { enum: [literal] },
      maximum: { const: Number.MAX_SAFE_INTEGER },
    },
  };
  assert.deepEqual(compactInputSchema(schema), schema);
});
