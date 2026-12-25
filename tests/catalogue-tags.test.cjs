// Execute the built catalogue's filter scripts against its actual scripts.json.
// A tiny DOM adapter is enough to observe which card links each filter renders.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const site = process.argv[2] || '_site';
const read = (file) => fs.readFileSync(path.join(site, file), 'utf8');
const catalogue = JSON.parse(read('scripts.json'));
const cards = read('assets/js/site-url.js') + read('assets/js/cards.js');
// The catalogue holds canonical paths; pages link below the configured base path.
const siteBase = JSON.parse(/window\.siteBase = (".*?");/.exec(read('index.html'))[1]);
const base = siteBase.replace(/\/$/, '');

function element() {
  return { innerHTML: '', textContent: '', style: {}, append() {}, addEventListener() {} };
}

async function openCatalogue(page, tag) {
  const elements = new Map();
  function getElement(id) {
    if (!elements.has(id)) elements.set(id, element());
    return elements.get(id);
  }
  const inline = [...read(page).matchAll(/<script>([\s\S]*?)<\/script>/g)]
    .map((match) => match[1]).find((script) => script.includes('fetch(siteURL("/scripts.json"))'));
  assert.ok(inline, `missing filter in ${page}`);

  let loaded;
  let url;
  const ctx = vm.createContext({
    siteBase,
    URLSearchParams,
    location: { search: tag ? '?tag=' + encodeURIComponent(tag) : '' },
    history: { replaceState(_state, _title, value) { url = value; } },
    document: {
      getElementById: getElement,
      querySelector: getElement,
      createElement: element,
      documentElement: { classList: { contains: () => false } },
    },
    localStorage: { getItem: () => null },
    fetch(file) {
      assert.equal(file, base + '/scripts.json');
      return { then: (callback) => ({ then: (render) => {
        loaded = Promise.resolve(callback({ json: () => catalogue })).then(render);
      } }) };
    },
  });
  ctx.window = ctx;
  ctx.renderFlagPills = () => '';
  vm.runInContext(cards, ctx);
  vm.runInContext(inline, ctx);
  await loaded;
  const grid = getElement(page === 'index.html' ? 'grid' : '.cat-grid-3');
  return {
    results: () => [...grid.innerHTML.matchAll(/href="([^"]*?)(\/(?:addon|lxc|pve|vm)\/[^"/]+\/)"/g)]
      .map((m) => { assert.equal(m[1], base); return m[2]; }).sort(),
    html: () => grid.innerHTML,
    select: (value) => ctx.setF(value),
    url: () => url,
  };
}

async function main() {
  const cases = [
    ['photos', 'photo', ['/lxc/edit-mind/', '/lxc/ente/', '/lxc/immich/', '/lxc/lychee/', '/addon/immich-public-proxy/']],
    ['smarthome', 'smart-home', ['/lxc/homeassistant/', '/lxc/homebridge/', '/lxc/jeedom/', '/lxc/magicmirror/', '/lxc/zigbee2mqtt/', '/vm/haos-vm/']],
    ['networking', 'network', ['/lxc/alpine-syncthing/', '/lxc/traefik/', '/lxc/zerotier-one/']],
    ['documents', 'document', ['/lxc/docmost/', '/lxc/excalidash/', '/lxc/reactive-resume/', '/lxc/stirling-pdf/']],
    ['files', 'file', ['/addon/filebrowser/', '/lxc/sync-in/', '/lxc/transmute/']],
    ['ebooks', 'ebook', ['/lxc/autocaliweb/', '/lxc/shelfmark/']],
    ['eBook', 'ebook', ['/lxc/komga/', '/lxc/lazylibrarian/']],
    ['caching', 'cache', ['/lxc/apt-cacher-ng/']],
    ['diagrams', 'diagram', ['/lxc/drawio/']],
    ['traveling', 'travel', ['/lxc/adventurelog/']],
    ['dev-tools', 'developer-tools', ['/lxc/drawdb/', '/lxc/paperclip/', '/lxc/storybook/']],
    ['downloads', 'download', ['/lxc/yt-dlp-webui/']],
    ['RSS', 'rss', ['/lxc/freshrss/']],
  ];
  for (const [legacy, canonical, expected] of cases) {
    const old = await openCatalogue('index.html', legacy);
    const current = await openCatalogue('index.html', canonical);
    assert.deepEqual(old.results(), current.results(), `/?tag=${legacy} disagrees with ${canonical}`);
    for (const app of expected) assert.ok(old.results().includes(app), `${legacy} lost ${app}`);
    assert.ok(old.html().includes(`href="${base}/?tag=${canonical}"`), `missing canonical card link for ${canonical}`);
    assert.ok(!old.html().includes(`href="${base}/?tag=${legacy}"`), `emitted legacy card link for ${legacy}`);
  }

  for (const legacy of ['finance;expense-sharing', 'finance-expense-sharing']) {
    const page = await openCatalogue('index.html', legacy);
    assert.ok(page.results().includes('/lxc/split-pro/'), `${legacy} lost Split Pro`);
    assert.ok(!page.results().includes('/lxc/akaunting/'), `${legacy} became a generic finance filter`);
  }
  assert.deepEqual((await openCatalogue('index.html', 'phot')).results(), []);
  const home = await openCatalogue('index.html', 'photos');
  home.select('photo');
  assert.equal(home.url(), siteBase, 'selecting the active canonical tag clears the legacy filter');
  home.select('photos');
  assert.equal(home.url(), '?tag=photo');

  const category = await openCatalogue('lxc/index.html');
  category.select('photos');
  assert.deepEqual(category.results(), (await openCatalogue('index.html', 'photo')).results().filter((app) => app.startsWith('/lxc/')));
  assert.ok(read('lxc/immich/index.html').includes(`href="${base}/?tag=photo"`), 'detail page must emit canonical links');
  for (const page of ['index.html', 'lxc/index.html', 'lxc/immich/index.html']) {
    for (const [, url] of read(page).matchAll(/\s(?:href|src)="(\/(?!\/)[^"]*)"/g)) {
      assert.ok(url.startsWith(siteBase), `${page} leaves the base path: ${url}`);
    }
  }
  console.log('PASS built home and collection tag filters, canonical links, and combined aliases');
}

main().catch((error) => { console.error(error); process.exitCode = 1; });
