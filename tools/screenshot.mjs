// 用 Edge + CDP 打开本地 web 构建，按顺序截三页的图。
// 用法：node tools/screenshot.mjs <baseUrl> <outDir>
import { writeFileSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';

const baseUrl = process.argv[2] ?? 'http://127.0.0.1:8080';
const outDir = process.argv[3] ?? 'screenshots';
mkdirSync(outDir, { recursive: true });

const WIDTH = 412;
const HEIGHT = 915;
const DPR = 2;

const targets = await (await fetch('http://127.0.0.1:9222/json')).json();
const page = targets.find((t) => t.type === 'page');
if (!page) throw new Error('no page target');

const ws = new WebSocket(page.webSocketDebuggerUrl);
await new Promise((res, rej) => {
  ws.onopen = res;
  ws.onerror = rej;
});

let nextId = 1;
const pending = new Map();
const responses = [];
const consoleErrors = [];

ws.onmessage = (ev) => {
  const msg = JSON.parse(ev.data);
  if (msg.id && pending.has(msg.id)) {
    const { resolve, reject } = pending.get(msg.id);
    pending.delete(msg.id);
    if (msg.error) reject(new Error(JSON.stringify(msg.error)));
    else resolve(msg.result);
    return;
  }
  if (msg.method === 'Network.responseReceived') {
    responses.push({ url: msg.params.response.url, status: msg.params.response.status });
  }
  if (msg.method === 'Runtime.consoleAPICalled' && msg.params.type === 'error') {
    consoleErrors.push(msg.params.args.map((a) => a.value ?? a.description ?? '').join(' '));
  }
  if (msg.method === 'Runtime.exceptionThrown') {
    consoleErrors.push('EXCEPTION ' + (msg.params.exceptionDetails.text ?? '') + ' ' +
      (msg.params.exceptionDetails.exception?.description ?? ''));
  }
};

function send(method, params = {}) {
  const id = nextId++;
  ws.send(JSON.stringify({ id, method, params }));
  return new Promise((resolve, reject) => pending.set(id, { resolve, reject }));
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function waitForResponse(pathPart, timeoutMs = 20000) {
  const started = Date.now();
  while (Date.now() - started < timeoutMs) {
    const hit = responses.find((r) => r.url.includes(pathPart));
    if (hit) return hit;
    await sleep(150);
  }
  return null;
}

async function shot(name) {
  const { data } = await send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: false });
  const file = join(outDir, name);
  writeFileSync(file, Buffer.from(data, 'base64'));
  console.log('saved', file);
}

async function click(x, y) {
  await send('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', clickCount: 1 });
  await sleep(60);
  await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', clickCount: 1 });
}

await send('Page.enable');
await send('Runtime.enable');
await send('Network.enable');
await send('Emulation.setDeviceMetricsOverride', {
  width: WIDTH,
  height: HEIGHT,
  deviceScaleFactor: DPR,
  mobile: true,
});

await send('Page.navigate', { url: `${baseUrl}/seed.html` });
await sleep(2500);

const status = await waitForResponse('/api/status');
console.log('status response:', status);
const models = await waitForResponse('/api/models', 3000);
console.log('models response:', models);
await sleep(2500);
await shot('01-status.png');

// 底部导航：三项均分 412 宽，中心 x≈68.7 / 206 / 343.3；导航栏高 72。
const navY = HEIGHT - 36;
responses.length = 0;
await click(206, navY);
await waitForResponse('/api/models', 15000);
await sleep(3000);
await shot('02-models.png');

await click(343, navY);
await sleep(1800);
await shot('03-settings.png');

console.log('api calls:');
for (const r of responses.filter((r) => r.url.includes('/api/'))) console.log(' ', r.status, r.url);
if (consoleErrors.length) {
  console.log('console errors:');
  for (const e of consoleErrors.slice(0, 20)) console.log(' ', e);
}
ws.close();
