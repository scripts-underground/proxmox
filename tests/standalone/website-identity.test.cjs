// A page selects its catalogue entry by collection and slug, never by slug alone.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '../..');
const read = (file) => fs.readFileSync(path.join(root, file), 'utf8');
vm.runInThisContext(read('assets/js/script-data.js'));

const catalogue = JSON.parse(read('scripts.json'));
for (const slug of ['coolify', 'dockge', 'dokploy', 'komodo', 'phpmyadmin', 'runtipi']) {
  for (const type of ['addon', 'lxc']) {
    const entry = findScript(catalogue, type, slug);
    assert.equal(entry.script, `/scripts/${type}/${slug}.sh`);
    assert.equal(entry.page, `/${type}/${slug}/`);
    const ast = JSON.parse(read(`_ast/${type}/${slug}.json`));
    assert.equal(checkSource(ast, type, slug), ast);
    assert.throws(() => checkSource(ast, type === 'lxc' ? 'addon' : 'lxc', slug), /not the source of/);
  }
}

const onlyLXC = { scripts: [{ type: 'lxc', slug: 'coolify' }] };
assert.throws(() => findScript(onlyLXC, 'addon', 'coolify'), /addon\/coolify is not in the catalogue/);
assert.throws(() => checkSource(null, 'lxc', 'coolify'), /not the source of/);
assert.throws(() => checkSource({ type: 'lxc', slug: 'coolify' }, 'lxc', 'coolify'), /not the source of/);

console.log('PASS pages select catalogue entries and sources by collection and slug');
