// A static server for a built site, and Google Chrome driven over a DevTools pipe.
// The pipe needs no WebSocket client and no port, and Chrome exits when it closes.
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';

// Only there to end a run that hangs; no check depends on how long anything takes.
const PATIENCE = 60_000;

const CONTENT_TYPES = {
  '.html': 'text/html; charset=utf-8', '.css': 'text/css', '.js': 'text/javascript', '.json': 'application/json',
  '.png': 'image/png', '.svg': 'image/svg+xml', '.webp': 'image/webp',
};

function readSiteFile(directory, sitePath) {
  const file = path.join(directory, path.normalize(sitePath));
  const type = CONTENT_TYPES[path.extname(file)] || 'application/octet-stream';
  try {
    return { status: 200, type, body: fs.readFileSync(file) };
  } catch (error) {
    if (!['ENOENT', 'ENOTDIR', 'EISDIR'].includes(error.code)) throw error;
    return { status: 404, type: 'text/plain', body: 'not found' };
  }
}

// Serves the directory below the base path ("" or "/preview"), as Pages does.
export async function serveSite(directory, base) {
  const intercepts = new Map();
  const site = { escaped: [], missing: [], intercept, close };

  // The next request for the path gets what change(answer) returns or resolves to.
  function intercept(sitePath, change) {
    intercepts.set(sitePath, change);
  }

  async function answer(pathname) {
    // Browsers ask for this on their own, whatever icon the page names.
    if (pathname === '/favicon.ico') return { status: 404, type: 'text/plain', body: 'not found' };
    if (!pathname.startsWith(base + '/')) {
      site.escaped.push(pathname);
      return { status: 404, type: 'text/plain', body: 'outside the base path' };
    }
    const sitePath = decodeURIComponent(pathname.slice(base.length));
    const found = readSiteFile(directory, sitePath.endsWith('/') ? sitePath + 'index.html' : sitePath);
    if (found.status === 404) site.missing.push(sitePath);
    const change = intercepts.get(sitePath);
    intercepts.delete(sitePath);
    return change ? change(found) : found;
  }

  const server = http.createServer((request, response) => {
    answer(new URL(request.url, 'http://site.invalid').pathname)
      .catch((error) => ({ status: 500, type: 'text/plain', body: String(error) }))
      .then(({ status, type, body }) => {
        response.writeHead(status, { 'Content-Type': type, 'Cache-Control': 'no-store' }).end(body);
      });
  });
  await new Promise((resolve, reject) => server.once('error', reject).listen(0, '127.0.0.1', resolve));
  site.origin = 'http://127.0.0.1:' + server.address().port;

  function close() {
    server.close();
    server.closeAllConnections();
  }
  return site;
}

export async function startChrome() {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'website-chrome-'));
  const logFile = path.join(work, 'chrome.log');
  const log = fs.openSync(logFile, 'w');
  const child = spawn(process.env.CHROME_BIN || 'google-chrome', [
    '--headless', '--remote-debugging-pipe', '--user-data-dir=' + path.join(work, 'profile'),
    // Runners may forbid the user namespaces the sandbox needs; only our own pages are opened.
    '--no-sandbox',
    '--no-first-run', '--no-default-browser-check', '--disable-background-networking', '--disable-component-update',
    // A page that counts as hidden gets no animation frames.
    '--disable-backgrounding-occluded-windows', '--disable-renderer-backgrounding',
    '--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1',
    'about:blank',
  ], { detached: true, stdio: ['ignore', log, log, 'pipe', 'pipe'] });
  fs.closeSync(log);

  const pending = new Map();
  const listeners = new Set();
  const chrome = { stopped: null, send, listen, close };
  let lastId = 0;

  const exited = new Promise((resolve) => {
    const stop = (reason) => {
      chrome.stopped ||= new Error('Chrome stopped: ' + reason + '\n' + fs.readFileSync(logFile, 'utf8').slice(-4000));
      for (const { reject } of pending.values()) reject(chrome.stopped);
      pending.clear();
      resolve();
    };
    child.once('error', (error) => stop(error.message));
    child.once('exit', (code, signal) => stop(signal || 'status ' + code));
  });

  // Chrome is its own process group, so this also ends its helper processes.
  function kill() {
    try {
      if (child.pid) process.kill(-child.pid, 'SIGKILL');
    } catch (error) {
      if (error.code !== 'ESRCH') throw error;
    }
  }
  process.once('exit', kill);
  for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.once(signal, () => process.exit(1));

  const [, , , commands, messages] = child.stdio;
  commands.on('error', () => {}); // The exit handler reports why Chrome is gone.
  messages.on('error', () => {});
  messages.setEncoding('utf8');
  let partial = '';
  messages.on('data', (chunk) => {
    const parts = (partial + chunk).split('\0');
    partial = parts.pop();
    for (const part of parts) receive(JSON.parse(part));
  });

  function receive(message) {
    if (!message.id) {
      for (const listener of listeners) listener(message);
      return;
    }
    const request = pending.get(message.id);
    if (!request) return;
    pending.delete(message.id);
    if (message.error) request.reject(new Error(message.error.message));
    else request.resolve(message.result);
  }

  function listen(listener) {
    listeners.add(listener);
  }

  function send(method, params = {}, sessionId = undefined) {
    if (chrome.stopped) return Promise.reject(chrome.stopped);
    const id = ++lastId;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        pending.delete(id);
        reject(new Error('Chrome did not answer ' + method));
      }, PATIENCE);
      const settle = (run) => (value) => { clearTimeout(timer); run(value); };
      pending.set(id, { resolve: settle(resolve), reject: settle(reject) });
      commands.write(JSON.stringify({ id, method, params, sessionId }) + '\0');
    });
  }

  async function close() {
    kill();
    await exited;
    fs.rmSync(work, { recursive: true, force: true, maxRetries: 10, retryDelay: 200 });
  }

  try {
    await send('Browser.getVersion');
  } catch (error) {
    await close();
    throw error;
  }
  return chrome;
}

// A page in a browser context of its own: no storage or cache from other checks.
export async function openPage(chrome) {
  const { browserContextId } = await chrome.send('Target.createBrowserContext');
  const { targetId } = await chrome.send('Target.createTarget', { url: 'about:blank', browserContextId });
  const { sessionId } = await chrome.send('Target.attachToTarget', { targetId, flatten: true });
  const send = (method, params) => chrome.send(method, params, sessionId);
  const page = { errors: [], evaluate, waitFor, goto, click, type, close };
  chrome.listen((message) => {
    if (message.sessionId !== sessionId || message.method !== 'Runtime.exceptionThrown') return;
    const { exception, text } = message.params.exceptionDetails;
    page.errors.push(exception?.description || text);
  });
  await send('Runtime.enable');
  await send('Page.enable');
  await send('Emulation.setFocusEmulationEnabled', { enabled: true });
  await send('Emulation.setDeviceMetricsOverride', { width: 1280, height: 900, deviceScaleFactor: 1, mobile: false });

  // Runs the function in the page; arguments and result travel as JSON.
  async function evaluate(run, ...args) {
    const { result, exceptionDetails } = await send('Runtime.evaluate', {
      expression: `(${run})(...${JSON.stringify(args)})`, awaitPromise: true, returnByValue: true,
    });
    if (exceptionDetails) throw new Error(exceptionDetails.exception?.description || exceptionDetails.text);
    return result.value;
  }

  // Resolves to the first truthy result. A page that is still navigating or has
  // no such element yet makes the function throw, which only means "not yet".
  async function waitFor(what, run, ...args) {
    const deadline = Date.now() + PATIENCE;
    let problem = 'the condition stayed false';
    while (Date.now() < deadline) {
      try {
        const value = await evaluate(run, ...args);
        if (value) return value;
        problem = 'the condition stayed false';
      } catch (error) {
        if (chrome.stopped) throw error;
        problem = error.message;
      }
      await delay(50);
    }
    const where = await evaluate(() => location.href).catch(() => 'an unknown page');
    throw new Error(`gave up waiting for ${what} on ${where}: ${problem}`);
  }

  async function goto(url) {
    const { errorText } = await send('Page.navigate', { url });
    if (errorText) throw new Error(`${url}: ${errorText}`);
    await waitFor('the page to load', (href) => location.href === href && document.readyState === 'complete', url);
  }

  // Clicks with the mouse, once the element is what the pointer would hit.
  async function click(selector) {
    const [x, y] = await waitFor(selector + ' to be clickable', (target) => {
      const element = document.querySelector(target);
      element.scrollIntoView({ block: 'center', behavior: 'instant' });
      const box = element.getClientRects()[0];
      const point = [box.left + box.width / 2, box.top + box.height / 2];
      return element.contains(document.elementFromPoint(...point)) && point;
    }, selector);
    for (const event of ['mousePressed', 'mouseReleased']) {
      await send('Input.dispatchMouseEvent', { type: event, x, y, button: 'left', clickCount: 1 });
    }
  }

  // Replaces a text field's content and leaves the field, as a user would.
  async function type(selector, text) {
    await click(selector);
    await evaluate((target) => document.querySelector(target).select(), selector);
    await send('Input.insertText', { text });
    await evaluate((target) => document.querySelector(target).blur(), selector);
  }

  async function close() {
    await chrome.send('Target.disposeBrowserContext', { browserContextId });
  }
  return page;
}
