// Site-local URLs stay below the configured base path, in the helper and in every template.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '../..');
const read = (file) => fs.readFileSync(path.join(root, file), 'utf8');
vm.runInThisContext(read('assets/js/site-url.js'));

for (const [url, atRoot, below] of [
  ['/', '/', '/preview/'],
  ['/scripts.json', '/scripts.json', '/preview/scripts.json'],
  ['/?tag=a%20b#top', '/?tag=a%20b#top', '/preview/?tag=a%20b#top'],
  ...['https://example.invalid/x', '//example.invalid/x', 'data:image/svg+xml,/x', '#top', '?tag=x', ''].map((same) => [same, same, same]),
]) {
  assert.equal(siteURL(url, '/'), atRoot);
  assert.equal(siteURL(url, '/preview/'), below);
  assert.equal(siteURL(url, '/preview'), below);
}
assert.equal(siteURL('/x'), '/x');
globalThis.siteBase = '/preview/';
assert.equal(siteURL('/x'), '/preview/x');

// Site-local URLs that reach the page without siteURL or relative_url.
function bypasses(text) {
  const found = [];
  const collect = (pattern, allowed) => {
    for (const match of text.matchAll(pattern)) if (!allowed(match)) found.push(match[0]);
  };
  // href="/...
  collect(/(?:href|src)\s*=\s*\\?["']\/(?!\/)/g, () => false);
  // "/path" in a script or a Liquid tag. "append:" extends another URL, and /'/g is a regular expression.
  collect(/(siteURL\(|append: )?(?<!\/)(["'`])\/[A-Za-z?][^"'`]*\2(\s*\|[^}]*relative_url)?/g, (match) => match[1] || match[3]);
  // Catalogue entries hold canonical paths.
  collect(/(siteURL\()?\bs\.(?:page|logo)\b/g, (match) => match[1]);
  // href="{{ ... }}, except the project's own external links.
  collect(/(?:href|src)=["']\{\{([^}]*)\}\}/g, (match) => /relative_url|page\.(?:repo|site)\b/.test(match[1]));
  return found;
}

for (const bad of ['<a href="/">', '<a href="/lxc/">', "<img src='/a.png'>", 'fetch("/scripts.json")', "'<a href=\"/?tag=' + t",
  "'<a href=\"' + s.page + '\">'", '<a href="{{ item.url }}">', '<a href="/{{ col }}/">', "fav.href = '/favicon.png'", "dark ? '/a.png' : b"]) {
  assert.notDeepEqual(bypasses(bad), [], 'not detected: ' + bad);
}
for (const good of ['<a href="{{ \'/\' | relative_url }}?tag=x">', 'fetch(siteURL("/scripts.json"))', 'siteURL(s.page)', 'n + "/" + total',
  '<a href="//example.invalid/">', '<a href="https://example.invalid/">', '<a href="{{ \'/\' | append: col | append: \'/\' | relative_url }}">',
  '<a href="{{ page.repo }}">', 'base | append: "/main"']) {
  assert.deepEqual(bypasses(good), [], good);
}

const files = (dir, pattern) => fs.readdirSync(path.join(root, dir)).filter((name) => pattern.test(name)).map((name) => path.join(dir, name));
const templates = ['index.html', ...['lxc', 'addon', 'pve', 'vm'].map((type) => type + '/index.html'),
  ...files('_layouts', /\.html$/), ...files('_includes', /\.html$/), ...files('assets/js', /\.js$/)];
for (const file of templates) assert.deepEqual(bypasses(read(file)), [], file + ' ignores the base path');

console.log('PASS site-local URLs follow the base path');
