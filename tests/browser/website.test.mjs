// Use the built site in Google Chrome the way a visitor does.
//
//   node tests/browser/website.test.mjs [site directory] [base path it was built with]
//
// Needs Node 22 or later, bash and google-chrome (or CHROME_BIN). No network.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { openPage, serveSite, startChrome } from './harness.mjs';

const [directory = '_site', base = ''] = process.argv.slice(2);
const root = path.resolve(import.meta.dirname, '../..');
const readSite = (file) => fs.readFileSync(path.join(directory, file), 'utf8');
const scriptSource = (type, slug) => fs.readFileSync(path.join(root, 'scripts', type, slug + '.sh'), 'utf8');
const builtBase = JSON.parse(/window\.siteBase = (".*?");/.exec(readSite('index.html'))[1]);
assert.equal(builtBase, base + '/', 'the site was built for another base path');

const TYPES = ['lxc', 'addon', 'pve', 'vm'];
const SHARED_SLUGS = ['coolify', 'dockge', 'dokploy', 'komodo', 'phpmyadmin', 'runtipi'];
const scripts = JSON.parse(readSite('scripts.json')).scripts;
const odysseus = scripts.find((entry) => entry.type === 'lxc' && entry.slug === 'odysseus');

const site = await serveSite(directory, base);
const home = site.origin + base + '/';
let chrome;
let failures = 0;

function report(name, error) {
  if (error) failures++;
  console.log((error ? 'FAIL ' : 'PASS ') + name + (error ? '\n' + error.stack : ''));
}

// Every check gets a page of its own, in which nothing may go wrong unnoticed.
async function check(name, run) {
  let page;
  let failure;
  try {
    page = await openPage(chrome);
    await run(page);
    assert.deepEqual(page.errors, [], 'uncaught errors in the page');
  } catch (error) {
    failure = error;
  }
  report(name, failure);
  await page?.close().catch(() => {}); // Only fails when Chrome is gone, which the next check reports.
}

// ---- What a visitor sees and does on a script page

async function detailsShown(page) {
  await page.waitFor('the script details', () => document.readyState === 'complete'
    && getComputedStyle(document.querySelector('.sh-hooks')).display !== 'none');
}

async function openScript(page, type, slug) {
  await page.goto(home + type + '/' + slug + '/');
  await detailsShown(page);
}

async function viewerShows(page, text) {
  await page.waitFor('the viewer to show ' + text, (expected) => {
    const viewer = document.querySelector('.script-source');
    return viewer.getClientRects().length > 0 && viewer.innerText.includes(expected);
  }, text);
}

async function shownSource(page) {
  return page.waitFor('the source lines', () => {
    const lines = Array.from(document.querySelectorAll('.script-source .src-line'));
    return lines.length > 0 && lines[0].getClientRects().length > 0
      && lines.map((line) => line.querySelector('pre code').textContent).join('\n');
  });
}

const OPEN_SOURCE = '.sh-source-control .hazard-btn';
const RETRY = '.script-source .source-copy-btn';

// Holds back the next answer for the path until release() is called.
function holdAnswer(sitePath, change = (answer) => answer) {
  const { promise, resolve } = Promise.withResolvers();
  site.intercept(sitePath, async (answer) => {
    await promise;
    return change(answer);
  });
  return resolve;
}

// ---- What an installer receives from the displayed command

const work = fs.mkdtempSync(path.join(os.tmpdir(), 'website-browser-'));
const GIT_VARIABLES = ['var_lxc_git_repo', 'var_lxc_git_branch', 'var_lxc_git_tag', 'var_lxc_pinned_commit'];
// The command downloads the installer with curl. This one reports what reached it.
fs.writeFileSync(path.join(work, 'curl'), `#!/usr/bin/env bash
printf 'url=%q\\n' "\${@: -1}"
cat <<'EOF'
printf '%s\\0' "$url" ${GIT_VARIABLES.map((name) => `"\${${name}-unset}"`).join(' ')}
EOF
`, { mode: 0o755 });

async function runShownCommand(page, environment = {}) {
  const command = await page.evaluate(() => document.querySelector('.install-code').textContent);
  const run = spawnSync('bash', ['-c', command], {
    cwd: work, encoding: 'utf8', env: { PATH: work + ':' + process.env.PATH, ...environment },
  });
  assert.equal(run.status, 0, command + '\n' + run.stderr);
  const [url, repo, branch, tag, commit] = run.stdout.split('\0');
  return { url, repo, branch, tag, commit };
}

// ---- The checks

async function checkSourceLoading() {
  await check('a source opened while it loads says so and then appears', async (page) => {
    const release = holdAnswer('/ast/lxc/odysseus.json');
    await openScript(page, 'lxc', 'odysseus');
    await page.click(OPEN_SOURCE);
    await viewerShows(page, 'Loading source...');
    release();
    assert.equal(await shownSource(page), scriptSource('lxc', 'odysseus'));
  });

  await check('a failed source shows the error, and Retry shows the source', async (page) => {
    const release = holdAnswer('/ast/lxc/odysseus.json', (answer) => ({ ...answer, status: 503 }));
    await openScript(page, 'lxc', 'odysseus');
    await page.click(OPEN_SOURCE);
    await viewerShows(page, 'Loading source...');
    release();
    await viewerShows(page, 'HTTP 503');
    await viewerShows(page, 'Retry');
    await page.click(RETRY);
    assert.equal(await shownSource(page), scriptSource('lxc', 'odysseus'));
  });
}

async function checkSharedSlugs() {
  for (const slug of SHARED_SLUGS) {
    for (const type of ['addon', 'lxc']) {
      await check(`${type}/${slug} shows its own source and command`, async (page) => {
        await openScript(page, type, slug);
        const { url } = await runShownCommand(page);
        assert.ok(url.endsWith(`/scripts/${type}/${slug}.sh`), 'the command installs ' + url);
        await page.click(OPEN_SOURCE);
        assert.equal(await shownSource(page), scriptSource(type, slug));
      });
    }
  }

  await check('the source of another collection is refused', async (page) => {
    site.intercept('/ast/addon/coolify.json', (answer) => ({ ...answer, body: readSite('ast/lxc/coolify.json') }));
    await openScript(page, 'addon', 'coolify');
    await page.click(OPEN_SOURCE);
    await viewerShows(page, 'not the source of addon/coolify');
    await page.click(RETRY);
    assert.equal(await shownSource(page), scriptSource('addon', 'coolify'));
  });
}

async function checkInstallChoices() {
  const AWKWARD = "it's $HOME now";
  const REPO = '[data-var="var_lxc_git_repo"]';
  const REF = '.res-pin-value';
  const inherited = { repo: 'env-repo', branch: 'env-branch', tag: 'env-tag', commit: 'env-commit' };
  const environment = Object.fromEntries(GIT_VARIABLES.map((name, index) => [name, Object.values(inherited)[index]]));

  // The native option list is not part of the page, so this does what picking an option does.
  const chooseRef = (page, mode) => page.evaluate((value) => {
    const select = document.querySelector('[data-ref-mode]');
    select.value = value;
    select.dispatchEvent(new Event('change', { bubbles: true }));
  }, mode);
  async function receives(page, expected) {
    const { url, ...values } = await runShownCommand(page, environment);
    assert.ok(url.endsWith('/scripts/lxc/odysseus.sh'), 'the command installs ' + url);
    assert.deepEqual(values, { ...inherited, ...expected });
  }

  await check('an untouched page leaves the environment alone', async (page) => {
    await openScript(page, 'lxc', 'odysseus');
    await receives(page, {});
  });

  await check('a chosen branch overrides a tag and a commit', async (page) => {
    await openScript(page, 'lxc', 'odysseus');
    await chooseRef(page, 'branch');
    await receives(page, { branch: odysseus.git_branch, tag: '', commit: '' });
    await page.type(REF, AWKWARD);
    await receives(page, { branch: AWKWARD, tag: '', commit: '' });
  });

  await check('a chosen tag overrides a commit once it is entered', async (page) => {
    await openScript(page, 'lxc', 'odysseus');
    await chooseRef(page, 'tag');
    await receives(page, {});
    await page.type(REF, AWKWARD);
    await receives(page, { tag: AWKWARD, commit: '' });
  });

  await check('a chosen commit reaches the installer', async (page) => {
    await openScript(page, 'lxc', 'odysseus');
    await chooseRef(page, 'branch');
    await chooseRef(page, 'commit');
    await receives(page, { commit: odysseus.pinned_commit });
    await page.type(REF, AWKWARD);
    await receives(page, { commit: AWKWARD });
  });

  await check('a typed repository arrives literally, and reset selects the defaults', async (page) => {
    await openScript(page, 'lxc', 'odysseus');
    await page.type(REPO, AWKWARD);
    await receives(page, { repo: AWKWARD });
    await page.type(REF, AWKWARD);
    await receives(page, { repo: AWKWARD, commit: AWKWARD });
    await page.click(REPO + ' + .res-reset');
    await receives(page, { repo: odysseus.git_repo, commit: AWKWARD });
    await page.click(REF + ' + .res-reset');
    await receives(page, { repo: odysseus.git_repo, commit: odysseus.pinned_commit });
    assert.deepEqual(
      await page.evaluate((...fields) => fields.map((field) => document.querySelector(field).value), REPO, REF),
      [odysseus.git_repo, odysseus.pinned_commit],
    );
  });
}

// A published script line on which a $variable follows text accepted by the filter.
function findVariableAfter(accepts) {
  for (const file of fs.readdirSync(path.join(directory, 'ast/lxc')).sort()) {
    const ast = JSON.parse(readSite('ast/lxc/' + file));
    for (const variable of ast.tokens.filter((token) => token.kind === 'param-exp')) {
      const line = variable.start_line;
      const bytes = Buffer.from(ast.source_lines[line - 1]);
      const text = (token) => bytes.subarray(token.start_col - 1, token.end_col - 1).toString();
      const tokens = ast.tokens.filter((token) => token.start_line <= line && token.end_line >= line);
      if (!accepts(bytes.subarray(0, variable.start_col - 1).toString())) continue;
      if (tokens.some((token) => token.start_line !== token.end_line)) continue;
      // Highlights nest, so the page lists them from the outside in.
      tokens.sort((a, b) => a.start_col - b.start_col || b.end_col - a.end_col);
      return { slug: ast.slug, line, variable: text(variable), highlights: tokens.map((token) => [token.kind, text(token)]) };
    }
  }
  throw new Error('no published script has such a line');
}

async function checkHighlighting() {
  const astral = /[\u{10000}-\u{10FFFF}]/u;
  for (const [what, accepts] of [
    ['an emoji', (before) => astral.test(before)],
    ['other non-ASCII text', (before) => /[^\x00-\x7F]/.test(before) && !astral.test(before)],
  ]) {
    await check(`highlighting after ${what} covers exactly the token`, async (page) => {
      const { slug, line, variable, highlights } = findVariableAfter(accepts);
      assert.match(variable, /^\$/, 'the published columns do not point at a variable');
      await openScript(page, 'lxc', slug);
      await page.click(OPEN_SOURCE);
      await shownSource(page);
      const shown = await page.evaluate((number) => {
        const row = Array.from(document.querySelectorAll('.src-line'))
          .find((candidate) => candidate.querySelector('.line-no').textContent === String(number));
        return Array.from(row.querySelectorAll('[class^="tok-"]'), (token) => [token.classList[0].slice(4), token.textContent]);
      }, line);
      assert.deepEqual(shown, highlights, `${slug} line ${line}`);
    });
  }
}

async function checkViewerControls() {
  const SECTION = '.src-section.hook-update_script';

  await check('a hook pill opens the viewer at that hook', async (page) => {
    await openScript(page, 'lxc', 'odysseus');
    await page.click('.sh-hooks .hook-update_script');
    await page.waitFor('the update hook to be in view', (selector) => {
      const viewer = document.querySelector('.script-source').getBoundingClientRect();
      const line = document.querySelector(selector + ' .first-line').getBoundingClientRect();
      return line.height > 0 && line.top >= viewer.top && line.bottom <= viewer.bottom;
    }, SECTION);
    const text = await page.evaluate((selector) => document.querySelector(selector + ' .first-line code').textContent, SECTION);
    assert.match(text, /update_script/);
  });

  await check('a function collapses to its first line and expands again', async (page) => {
    const bodyShown = (wanted) => page.waitFor(wanted ? 'the body to show' : 'the body to hide', (selector, expected) => {
      const [first, ...body] = Array.from(document.querySelectorAll(selector + ' .src-line'));
      const visible = (line) => line.getBoundingClientRect().height > 0 && getComputedStyle(line).visibility === 'visible';
      return visible(first) && body.length > 0 && body.every((line) => visible(line) === expected);
    }, SECTION, wanted);
    await openScript(page, 'lxc', 'odysseus');
    await page.click(OPEN_SOURCE);
    await bodyShown(true);
    await page.click(SECTION + ' .collapse-btn');
    await bodyShown(false);
    await page.click(SECTION + ' .collapse-btn');
    await bodyShown(true);
  });

  await check('Copy puts the exact source on the clipboard', async (page) => {
    await openScript(page, 'lxc', 'odysseus');
    await page.click(OPEN_SOURCE);
    await shownSource(page);
    // Notes what the page writes, once the browser has accepted it.
    await page.evaluate(() => {
      const write = navigator.clipboard.writeText.bind(navigator.clipboard);
      navigator.clipboard.writeText = (text) => write(text).then(() => { window.copiedText = text; });
    });
    await page.click('.sh-source-control .source-copy-btn');
    assert.equal(await page.waitFor('the copy', () => window.copiedText), scriptSource('lxc', 'odysseus'));
  });
}

async function checkNavigation() {
  const arriveAt = (page, sitePath) => page.waitFor('the page ' + sitePath,
    (expected) => location.pathname === expected && document.readyState === 'complete', base + sitePath);
  const homeShown = (page) => page.waitFor('the home catalogue', () => document.querySelector('#grid .sort-bar') !== null);
  const categoryShown = (page) => page.waitFor('the category catalogue', () => document.querySelector('.cat-sort .sort-bar') !== null);

  async function staysInside(page) {
    const urls = await page.evaluate(() => [
      ...Array.from(document.querySelectorAll('a[href], link[href]'), (element) => element.href),
      ...Array.from(document.querySelectorAll('img[src], script[src]'), (element) => element.src),
    ].filter((url) => url.startsWith(location.origin + '/')));
    assert.ok(urls.length > 0);
    assert.deepEqual(urls.filter((url) => !url.startsWith(home)), [], 'URLs outside the base path');
  }
  // A logo that does not load is replaced by a data: image.
  async function imageShown(page, selector) {
    const url = await page.waitFor('the image ' + selector, (target) => {
      const image = document.querySelector(target);
      image.scrollIntoView({ block: 'center', behavior: 'instant' });
      return image.complete && image.naturalWidth > 0 && image.src;
    }, selector);
    assert.ok(url.startsWith(home + 'assets/'), selector + ' shows ' + url.slice(0, 200));
  }
  async function faviconLoads(page, name) {
    const url = await page.evaluate(async () => {
      const image = new Image();
      image.src = document.querySelector('#site-favicon').href;
      await image.decode();
      return image.src;
    });
    assert.equal(url, home + name);
  }

  for (const type of TYPES) {
    await check(`clicking from home through ${type} to a script and back`, async (page) => {
      const { slug } = scripts.find((entry) => entry.type === type && entry.logo?.endsWith('.webp')
        && fs.existsSync(path.join(directory, entry.logo)));
      const link = `.script-card-title a[href$="/${type}/${slug}/"]`;
      await page.goto(home);
      await homeShown(page);
      await staysInside(page);
      await imageShown(page, '.logo-light');
      await imageShown(page, `.script-card:has(${link}) .script-card-logo`);
      await page.click(`#grid h2 a[href$="/${type}/"]`);
      await arriveAt(page, `/${type}/`);
      await categoryShown(page);
      await staysInside(page);
      await imageShown(page, `.script-card:has(${link}) .script-card-logo`);
      await page.click(link);
      await arriveAt(page, `/${type}/${slug}/`);
      await detailsShown(page);
      await staysInside(page);
      await imageShown(page, '.script-logo');
      await page.click('.back-arrow');
      await arriveAt(page, `/${type}/`);
      await categoryShown(page);
      await page.click('.site-title a');
      await arriveAt(page, '/');
      await homeShown(page);
    });
  }

  await check('the favicon follows the theme', async (page) => {
    await page.goto(home);
    await faviconLoads(page, 'favicon-light.png');
    await page.click('#theme-toggle');
    await faviconLoads(page, 'favicon-dark.png');
  });

  await check('a tag filters the home page and clearing it shows everything', async (page) => {
    const tag = odysseus.tags[0];
    const pages = (entries) => entries.map((entry) => home + entry.page.slice(1)).sort();
    const cards = () => page.evaluate(() => Array.from(document.querySelectorAll('#grid .script-card-title a'), (link) => link.href).sort());
    const chipShown = (name) => page.waitFor('the filter #' + name,
      (expected) => document.querySelector('#active-filters .active-filter')?.textContent.startsWith('#' + expected + ' '), name);

    await openScript(page, 'lxc', 'odysseus');
    await page.click('.sh-tags a.tag');
    await arriveAt(page, '/');
    await chipShown(tag);
    assert.deepEqual(await cards(), pages(scripts.filter((entry) => entry.tags.includes(tag))));
    await staysInside(page);

    await page.click('#active-filters .active-filter');
    await page.waitFor('the filter to go', () => !document.querySelector('#active-filters .active-filter'));
    assert.deepEqual(await cards(), pages(scripts));
    assert.equal(await page.evaluate(() => location.href), home);

    const cardTag = await page.evaluate(() => document.querySelector('#grid a.tag').textContent);
    await page.click('#grid a.tag');
    await chipShown(cardTag);
    assert.equal(await page.evaluate(() => location.href), home + '?tag=' + encodeURIComponent(cardTag));
  });
}

function checkRequests() {
  const expectEmpty = (name, paths) => report(name, paths.length ? new Error([...new Set(paths)].join('\n')) : null);
  expectEmpty(`every request stayed below ${base}/`, site.escaped);
  // Logos are fetched from elsewhere and may be absent; pages then draw initials.
  expectEmpty('every requested page, script, style and data file exists',
    site.missing.filter((sitePath) => !sitePath.startsWith('/assets/logos/')));
}

try {
  chrome = await startChrome();
  await checkSourceLoading();
  await checkSharedSlugs();
  await checkInstallChoices();
  await checkHighlighting();
  await checkViewerControls();
  await checkNavigation();
  checkRequests();
} catch (error) {
  report('the browser test ran to its end', error);
} finally {
  await chrome?.close();
  site.close();
  fs.rmSync(work, { recursive: true, force: true });
}
console.log(failures ? `${failures} checks failed` : 'All checks passed');
process.exitCode = failures ? 1 : 0;
