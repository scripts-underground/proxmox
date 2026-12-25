// Source loading states as the open viewer shows them, and highlighting columns.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '../..');
for (const name of ['script-data', 'source-renderer', 'source-viewer']) {
  vm.runInThisContext(fs.readFileSync(path.join(root, 'assets/js', name + '.js'), 'utf8'));
}

// Just enough of an element to observe what the viewer puts on screen.
function element(...classes) {
  const names = new Set(classes);
  const listeners = {};
  let content = '';
  let children = [];
  return {
    ownerDocument: { createElement: () => element() },
    style: { setProperty() {} },
    classList: {
      contains: (name) => names.has(name),
      toggle: (name, on) => { if (on) names.add(name); else names.delete(name); },
    },
    get textContent() { return content; },
    set textContent(text) { content = text; children = []; },
    get innerHTML() { return content; },
    set innerHTML(html) { content = html; children = []; },
    append(child) { children.push(child); },
    querySelector: () => null,
    querySelectorAll: () => [],
    addEventListener(type, run) { listeners[type] = run; },
    click() { listeners.click({ target: { closest: () => null } }); },
    get children() { return children; },
  };
}

function deferred() {
  const result = {};
  result.promise = new Promise((resolve, reject) => Object.assign(result, { resolve, reject }));
  return result;
}

function viewerWith(render = (ast) => ({ html: '<b>' + ast.source + '</b>', linePad: '2ch' })) {
  const view = { wrapper: element('closed'), pre: element(), toggle: element(), requests: [] };
  view.viewer = createSourceViewer({ ...view, render, nextFrame: (run) => run() });
  view.request = () => {
    const request = deferred();
    view.requests.push(request);
    return request.promise;
  };
  return view;
}
const settled = () => new Promise((resolve) => setImmediate(resolve));

async function testOpenWhilePending() {
  const { viewer, pre, toggle, request, requests } = viewerWith();
  viewer.load(request);
  toggle.click();
  assert.equal(pre.textContent, 'Loading source...');
  assert.equal(viewer.source(), '');
  requests[0].resolve({ source: 'one' });
  await settled();
  assert.equal(pre.innerHTML, '<b>one</b>');
  assert.equal(viewer.source(), 'one');
}

async function testLoadedWhileClosed() {
  const { viewer, pre, toggle, request, requests } = viewerWith();
  viewer.load(request);
  requests[0].resolve({ source: 'one' });
  await settled();
  assert.equal(pre.innerHTML, '');
  toggle.click();
  assert.equal(pre.innerHTML, '<b>one</b>');
  assert.equal(toggle.textContent, 'Close source');
}

async function testFailureAndRetry() {
  const { viewer, pre, toggle, request, requests } = viewerWith();
  viewer.load(request);
  toggle.click();
  requests[0].reject(new Error('HTTP 503'));
  await settled();
  assert.match(pre.textContent, /HTTP 503/);
  assert.equal(pre.children[0].textContent, 'Retry');
  pre.children[0].click();
  assert.equal(pre.textContent, 'Loading source...');
  requests[1].resolve({ source: 'two' });
  await settled();
  assert.equal(pre.innerHTML, '<b>two</b>');
  assert.equal(pre.children.length, 0);
}

async function testRenderFailureKeepsSourceCopyable() {
  const { viewer, pre, toggle, request, requests } = viewerWith(() => { throw new Error('bad tokens'); });
  viewer.load(request);
  toggle.click();
  requests[0].resolve({ source: 'one' });
  await settled();
  assert.match(pre.textContent, /bad tokens/);
  assert.equal(pre.children[0].textContent, 'Retry');
  assert.equal(viewer.source(), 'one');
}

async function testLateAnswers() {
  const { viewer, pre, toggle, request, requests } = viewerWith();
  viewer.load(request);
  toggle.click();
  viewer.load(request);
  requests[1].resolve({ source: 'current' });
  await settled();
  requests[0].resolve({ source: 'late' });
  await settled();
  assert.equal(pre.innerHTML, '<b>current</b>');

  viewer.load(request);
  viewer.load(request);
  requests[2].reject(new Error('late failure'));
  await settled();
  assert.equal(pre.textContent, 'Loading source...');
  requests[3].resolve({ source: 'newest' });
  await settled();
  assert.equal(viewer.source(), 'newest');
}

async function testFetchJSON() {
  globalThis.fetch = async () => ({ ok: false, status: 404 });
  await assert.rejects(fetchJSON('/x'), /HTTP 404/);
  globalThis.fetch = async (url) => ({ ok: true, json: async () => ({ url }) });
  assert.deepEqual(await fetchJSON('/x'), { url: '/x' });
}

function testColumns() {
  for (const line of ['plain ascii', 'é = 日本 # naïve', '🌿 x 👩‍💻 y', 'e\u0301 combining', '']) {
    for (let units = 0; units <= line.length; units++) {
      if (/[\uDC00-\uDFFF]/.test(line[units] || '')) continue; // Inside a surrogate pair.
      assert.equal(utf16Column(line, Buffer.byteLength(line.slice(0, units)) + 1), units + 1, line);
    }
  }
  assert.equal(utf16Column('🌿x', 3), 1, 'inside a character');
  assert.equal(utf16Column('é', 99), 2, 'past the end');
}

function testHighlighting() {
  const lines = ["echo '日本🌿'; run \"é", 'é" # naïve 🌿 <end>'];
  const token = (kind, line, text, endLine = line, end) => {
    const start = Buffer.byteLength(lines[line - 1].slice(0, lines[line - 1].indexOf(text)));
    return { kind, start_line: line, start_col: start + 1, end_line: endLine, end_col: end || start + Buffer.byteLength(text) + 1 };
  };
  const { html, linePad } = renderSource({
    source: lines.join('\n'), source_lines: lines, functions: [{ name: 'install_script', start_line: 1, end_line: 2 }],
    tokens: [token('command', 1, 'echo'), token('string-sq', 1, "'日本🌿'"), token('function-call', 1, 'run'),
      token('string-dq', 1, '"é', 2, Buffer.byteLength('é"') + 1), token('comment', 2, '# naïve 🌿 <end>')],
  });
  const spans = [...html.matchAll(/<span class="tok-([a-z-]+)">([^<]*)<\/span>/g)].map((match) => match.slice(1));
  assert.deepEqual(spans, [['command', 'echo'], ['string-sq', "'日本🌿'"], ['function-call', 'run'],
    ['string-dq', '"é'], ['string-dq', 'é"'], ['comment', '# naïve 🌿 &lt;end&gt;']]);
  assert.ok(html.startsWith('<div class="src-section hook-section hook-install_script"><span class="src-label hook-install_script">install</span>'));
  assert.equal(html.match(/class="collapse-btn"/g).length, 1);
  assert.equal(linePad, '2ch');
}

async function main() {
  await testOpenWhilePending();
  await testLoadedWhileClosed();
  await testFailureAndRetry();
  await testRenderFailureKeepsSourceCopyable();
  await testLateAnswers();
  await testFetchJSON();
  testColumns();
  testHighlighting();
  console.log('PASS source viewer states, retry, late answers and highlighting columns');
}

main().catch((error) => { console.error(error); process.exitCode = 1; });
