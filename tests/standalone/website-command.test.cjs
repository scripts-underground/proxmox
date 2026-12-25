// Run generated install commands in a real bash and read back what an installer receives.
const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '../..');
const read = (file) => fs.readFileSync(path.join(root, file), 'utf8');
vm.runInThisContext(read('assets/js/install-command.js'));

const work = fs.mkdtempSync(path.join(os.tmpdir(), 'website-command-'));
process.on('exit', () => fs.rmSync(work, { recursive: true, force: true }));
const bin = path.join(work, 'bin');
const cwd = path.join(work, 'cwd');
fs.mkdirSync(bin);
fs.mkdirSync(cwd);
// The published command downloads the installer with curl.
fs.writeFileSync(path.join(bin, 'curl'), '#!/usr/bin/env bash\ncat "$INSTALLER"\n', { mode: 0o755 });

const base = JSON.parse(read('_data/install-command.json')).template
  .replace('%{base}', () => shellQuote('https://example.invalid/main')).replace('%{path}', () => shellQuote('scripts/lxc/example.sh'));

// Declarations as scripts write them; a pin declared with "-" can be cleared.
const declarations = `
var_cpu="\${var_cpu:-2}"
var_lxc_git_repo="\${var_lxc_git_repo:-owner/repo}"
var_lxc_git_branch="\${var_lxc_git_branch:-main}"
var_lxc_git_tag="\${var_lxc_git_tag:-}"
var_lxc_pinned_commit="\${var_lxc_pinned_commit-93107c5}"
`;
const names = ['var_cpu', 'var_lxc_git_repo', 'var_lxc_git_branch', 'var_lxc_git_tag', 'var_lxc_pinned_commit'];

function received(controls, environment = {}, declared = names) {
  const installer = path.join(work, 'installer');
  fs.writeFileSync(installer, declarations + names.map((name) => `printf '%s\\0' "$${name}"`).join('\n'));
  const command = buildInstallCommand(base, controls, declared);
  const run = spawnSync('bash', ['-c', command], {
    cwd, encoding: 'utf8', env: { PATH: bin + ':' + process.env.PATH, INSTALLER: installer, ...environment },
  });
  assert.equal(run.status, 0, run.stderr);
  assert.deepEqual(fs.readdirSync(cwd), [], 'a value was executed: ' + command);
  const values = run.stdout.split('\0');
  return Object.fromEntries(names.map((name, index) => [name, values[index]]));
}
const ref = (mode, value) => ({ mode, value, chosen: true });
const pick = (values, ...keys) => keys.map((key) => values[key]);
const refs = ['var_lxc_git_branch', 'var_lxc_git_tag', 'var_lxc_pinned_commit'];

const hostile = ['a$HOME', '$(touch sentinel)', '`touch sentinel`', "it's", "'; touch sentinel; '", '"quoted"', 'two  words',
  'line\nbreak\n', '; touch sentinel', '\\', '*', '!x', '~', ''];

// Values arrive literally.
for (const value of hostile.filter(Boolean)) {
  assert.equal(received([{ name: 'var_lxc_git_repo', value, chosen: true }]).var_lxc_git_repo, value);
  assert.equal(received([ref('branch', value)]).var_lxc_git_branch, value);
}

// Untouched controls add nothing; a choice wins over the environment even when it equals the default.
const cpu = (chosen) => [{ name: 'var_cpu', value: '2', chosen }];
assert.equal(buildInstallCommand(base, cpu(false), names), base);
assert.equal(received(cpu(false), { var_cpu: '16' }).var_cpu, '16');
assert.equal(received(cpu(true), { var_cpu: '16' }).var_cpu, '2');

// A chosen branch or tag is what the script resolves, over its own pin and over inherited refs.
const inherited = { var_lxc_git_tag: 'v0', var_lxc_pinned_commit: 'abcdef0' };
assert.deepEqual(pick(received([]), ...refs), ['main', '', '93107c5']);
assert.deepEqual(pick(received([ref('branch', 'main')], inherited), ...refs), ['main', '', '']);
assert.deepEqual(pick(received([ref('tag', 'v1.0.2')], inherited), ...refs), ['main', 'v1.0.2', '']);
assert.equal(received([ref('commit', '1234567')], inherited).var_lxc_pinned_commit, '1234567');
// Switching to Tag without entering one has not chosen anything yet.
assert.equal(buildInstallCommand(base, [ref('tag', '')], names), base);

// Every Git control of the real catalogue emits only variables its script reads.
const entries = JSON.parse(read('scripts.json')).scripts;
const withRefs = entries.filter((entry) => entry.has_pinned_commit || entry.has_git_tag);
assert.ok(withRefs.length > 0);
for (const entry of withRefs) {
  const source = read(entry.script.slice(1));
  for (const mode of availableRefModes(entry)) {
    for (const name of Object.keys(gitRefAssignments(mode, 'x', entry.overrides))) {
      assert.ok(source.includes('${' + name), `${entry.slug} does not read ${name}`);
    }
  }
}
const modes = (slug) => availableRefModes(entries.find((entry) => entry.type === 'lxc' && entry.slug === slug));
assert.deepEqual(modes('odysseus'), ['commit', 'tag', 'branch']);
assert.deepEqual(modes('strata'), ['commit'], 'strata only builds a pinned commit');
assert.deepEqual(modes('cops'), ['commit', 'tag', 'branch'], 'the fixed default branch stays selectable');
const layout = read('_layouts/app.html');
assert.ok(layout.includes('data-var="var_lxc_git_repo"'));
assert.ok(!/var_git_|var_pinned_commit/.test(layout), 'the page still uses names no script reads');

// The MCP server renders the same values the same way.
const mcp = /export function quote\(value: string\): string \{ return (.*); \}/.exec(read('services/mcp/src/command.ts'));
assert.ok(mcp, 'quote() moved in services/mcp/src/command.ts');
const mcpQuote = new Function('value', 'return ' + mcp[1]);
for (const value of hostile) assert.equal(shellQuote(value), mcpQuote(value));

console.log('PASS install commands deliver literal values and the chosen Git ref');
