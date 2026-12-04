import { build } from 'esbuild';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import { basename } from 'node:path';

export function bundleChecksums(files) {
  return Buffer.from(Object.entries(files).map(([path, bytes]) =>
    `${createHash('sha256').update(bytes).digest('hex')}  ${basename(path)}\n`).join(''));
}
const bundle = await build({ entryPoints: ['src/index.ts'], bundle: true, write: false,
  format: 'esm', platform: 'browser', conditions: ['workerd', 'browser'], target: 'es2022',
  legalComments: 'inline', minify: true, outfile: 'dist/worker.js',
  // Lower template literals so the bundle has no multi-line string literals:
  // text hooks (trailing whitespace) must never be able to change its bytes.
  supported: { 'template-literal': false } });
const config = JSON.stringify({ name: 'proxmox-mcp', main: 'worker.js', no_bundle: true,
  compatibility_date: '2026-11-14', vars: { ARTIFACTS_BASE_URL: 'https://scripts-underground.org', ALLOWED_ORIGINS: '', ALLOWED_HOSTS: '' } }, null, 2) + '\n';
const files = { 'dist/worker.js': bundle.outputFiles[0].contents, 'dist/wrangler.json': Buffer.from(config) };
files['dist/SHA256SUMS'] = bundleChecksums(files);
if (process.argv.includes('--check')) {
  for (const [file, bytes] of Object.entries(files)) {
    if (!Buffer.from(bytes).equals(await readFile(file))) throw new Error(`${file} is stale; run npm run build`);
  }
  console.log('dist current');
} else {
  await mkdir('dist', { recursive: true });
  for (const [file, bytes] of Object.entries(files)) await writeFile(file, bytes);
}
