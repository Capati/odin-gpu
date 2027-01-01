import { spawn } from 'node:child_process';
import { existsSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';

const CHROME_CANDIDATES = [
  process.env.CHROME,
  'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe',
  'C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe',
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/usr/bin/google-chrome',
  '/usr/bin/chromium',
  '/usr/bin/chromium-browser',
].filter(Boolean);

function findChrome() {
  for (const candidate of CHROME_CANDIDATES) {
    if (existsSync(candidate)) return candidate;
  }
  throw new Error(
    `Chrome not found; set CHROME to the browser executable. Tried: ${CHROME_CANDIDATES.join(', ')}`,
  );
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function launchChrome() {
  const userDataDir = mkdtempSync(path.join(tmpdir(), 'odin-gpu-chrome-'));
  const args = [
    '--headless=new',
    '--disable-gpu-sandbox',
    '--enable-unsafe-webgpu',
    '--enable-features=Vulkan',
    '--ignore-gpu-blocklist',
    '--remote-debugging-port=0',
    `--user-data-dir=${userDataDir}`,
    '--no-first-run',
    '--no-default-browser-check',
    '--disable-extensions',
    '--disable-background-networking',
    '--disable-sync',
    '--hide-scrollbars',
    '--force-device-scale-factor=1',
    '--window-size=640,400',
    'about:blank',
  ];
  const proc = spawn(findChrome(), args, { stdio: ['ignore', 'ignore', 'pipe'] });
  let stderr = '';
  proc.stderr.on('data', (chunk) => {
    stderr += chunk.toString();
  });
  const deadline = Date.now() + 20000;
  while (Date.now() < deadline) {
    const match = stderr.match(/DevTools listening on ws:\/\/127\.0\.0\.1:(\d+)\//);
    if (match) {
      return { proc, userDataDir, port: Number(match[1]), stderr: () => stderr };
    }
    await sleep(50);
  }
  proc.kill();
  throw new Error(`Chrome did not start: ${stderr}`);
}

class CDP {
  constructor(ws) {
    this.ws = ws;
    this.nextId = 1;
    this.pending = new Map();
    this.events = [];
    ws.addEventListener('message', (event) => {
      const message = JSON.parse(event.data);
      if (message.id !== undefined) {
        const pending = this.pending.get(message.id);
        if (!pending) return;
        this.pending.delete(message.id);
        if (message.error) pending.reject(new Error(JSON.stringify(message.error)));
        else pending.resolve(message.result);
      } else {
        this.events.push(message);
      }
    });
  }
  send(method, params = {}) {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this.ws.send(JSON.stringify({ id, method, params }));
    });
  }
  close() {
    this.ws.close();
  }
}

async function openTarget(cdpPort, url) {
  const response = await fetch(
    `http://127.0.0.1:${cdpPort}/json/new?about:blank`,
    { method: 'PUT' },
  );
  if (!response.ok) throw new Error(`json/new failed: ${response.status}`);
  const target = await response.json();
  const ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    ws.addEventListener('open', resolve, { once: true });
    ws.addEventListener('error', reject, { once: true });
  });
  const cdp = new CDP(ws);
  await cdp.send('Page.enable');
  await cdp.send('Runtime.enable');
  await cdp.send('Emulation.setDeviceMetricsOverride', {
    width: 640,
    height: 360,
    deviceScaleFactor: 1,
    mobile: false,
  });
  await cdp.send('Page.navigate', { url });
  // Wait for load event or harness ready.
  const deadline = Date.now() + 30000;
  while (Date.now() < deadline) {
    const ready = await cdp
      .send('Runtime.evaluate', {
        expression: 'Boolean(window.__harness && window.__harness.ready)',
        returnByValue: true,
      })
      .then((r) => r.result?.value)
      .catch(() => false);
    if (ready) break;
    await sleep(50);
  }
  return { cdp, target };
}

function eventText(event) {
  if (event.method === 'Runtime.consoleAPICalled') {
    const args = (event.params.args || []).map((arg) => {
      if (arg.value !== undefined) return String(arg.value);
      if (arg.description !== undefined) return arg.description;
      return arg.type;
    });
    return `console.${event.params.type}: ${args.join(' ')}`;
  }
  if (event.method === 'Runtime.exceptionThrown') {
    const details = event.params.exceptionDetails;
    return `exception: ${details.text} ${details.exception?.description || ''}`;
  }
  return '';
}

async function runPage({ url, screenshotPath, timeoutMs = 90000 }) {
  const chrome = await launchChrome();
  let cdp;
  try {
    const opened = await openTarget(chrome.port, url);
    cdp = opened.cdp;
    const evalResult = await Promise.race([
      cdp.send('Runtime.evaluate', {
        expression: `window.__harness.step()`,
        awaitPromise: true,
        returnByValue: true,
      }),
      sleep(timeoutMs).then(() => {
        throw new Error(`page timed out after ${timeoutMs}ms`);
      }),
    ]);
    if (evalResult.exceptionDetails) {
      return {
        ok: false,
        errors: [`step exception: ${evalResult.exceptionDetails.text} ${evalResult.exceptionDetails.exception?.description || ''}`],
      };
    }
    const info = evalResult.result?.value || {};
    const logs = cdp.events.map(eventText).filter(Boolean);
    let screenshotOk = false;
    if (screenshotPath) {
      const shot = await cdp.send('Page.captureScreenshot', {
        format: 'png',
        fromSurface: true,
        clip: { x: 0, y: 0, width: 640, height: 360, scale: 1 },
      });
      writeFileSync(screenshotPath, Buffer.from(shot.data, 'base64'));
      screenshotOk = true;
    }
    const errors = [];
    if (!info.done) errors.push('harness did not complete');
    if (info.pendingFrames === 0) errors.push('no frame callback was scheduled');
    for (const e of info.errors || []) errors.push(`harness ${e}`);
    for (const e of info.consoleErrors || []) errors.push(`console.error ${e}`);
    for (const e of logs) {
      if (/error|validation|panic|failed|findclass|unimplemented/i.test(e)) {
        errors.push(`cdp ${e}`);
      }
    }
    return { ok: errors.length === 0, errors, info, logs, screenshotOk };
  } finally {
    if (cdp) cdp.close();
    chrome.proc.kill();
    await sleep(100);
    try {
      rmSync(chrome.userDataDir, { recursive: true, force: true });
    } catch (_) {
      // Windows may briefly lock profile files.
    }
  }
}

const mode = process.argv[2];
if (mode === 'one') {
  const url = process.argv[3];
  const screenshotPath = process.argv[4] || '';
  const result = await runPage({ url, screenshotPath });
  console.log(JSON.stringify(result, null, 2));
  process.exit(result.ok ? 0 : 1);
} else {
  console.error('usage: web_runner.mjs one <url> [screenshot.png]');
  process.exit(2);
}
