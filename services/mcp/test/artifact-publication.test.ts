import { test } from 'node:test';
import assert from 'node:assert/strict';
import publication from '../../../tools/agent/contract/publication.json';
import fixture from '../../../tools/agent/contract/publication-fixture.json';
import { expectedPaths } from '../src/artifact-publication';
import { manifestSchema } from '../src/artifact-schema';

test('publication fixture parity and revisioned manifest path admission', () => {
  const paths = expectedPaths(publication, fixture.slugs, fixture.sections_by_slug);
  assert.deepEqual(paths, new Set(fixture.expected));
  const revision = '1234567890abcdef';
  const prefix = `agent/v1/${revision}/`;
  const record = (path: string) => ({ path, sha256: '0'.repeat(64) });
  const manifest = { schema_version: 1, revision, generated_at: '2026-11-14T00:00:00Z',
    counts: { scripts: 2, lxc: 2, tags: 0 }, mirrors: {}, artifacts: [...paths].map(path => record(prefix + path)) };
  assert.equal(manifestSchema.safeParse(manifest).success, true);
  for (const path of ['indexXjson', 'schema/unknown.json', 'scripts/lxc/fixture.txt', 'scripts/lxc/-fixture.json',
    'source/lxc/fixture.json', 'deployment/lxc/fixture/unknown.json']) {
    assert.equal(manifestSchema.safeParse({ ...manifest, artifacts: [...manifest.artifacts, record(prefix + path)] }).success, false, path);
  }
  assert.equal(manifestSchema.safeParse({ ...manifest, artifacts: [record('agent/v1/schema/index.json')] }).success, true);
  assert.equal(manifestSchema.safeParse({ ...manifest, artifacts: [record('agent/v1/schema/framework-lxc.json')] }).success, false);
});
