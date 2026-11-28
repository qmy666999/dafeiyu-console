// 多场景截图：真后端三页 + 浅色模式 + mock（大肥鱼停止）+ 连不上服务器。
// 用法：node tools/shots.mjs <webBase> <outDir>
import { writeFileSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';

const webBase = process.argv[2] ?? 'http://127.0.0.1:8080';
const outDir = process.argv[3] ?? 'screenshots';
mkdirSync(outDir, { recursive: true });

const WIDTH = 412;
const HEIGHT = 915;
const DPR = 2;
const NAV_Y = HEIGHT - 36;
const TAB_STATUS = 68.7;
const TAB_MODELS = 206;
const TAB_SETTINGS = 343.3;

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
    consoleErrors.push('EXCEPTION ' + (msg.params.exceptionDetails.exception?.description ?? msg.params.exceptionDetails.text));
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
    const hit = responses.find((r) => r.url.endsWith(pathPart) && r.status === 200);
    if (hit) return hit;
    await sleep(150);
  }
  return null;
}

async function shot(name) {
  const { data } = await send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: false });
  writeFileSync(join(outDir, name), Buffer.from(data, 'base64'));
  console.log('saved', name);
}

async function click(x, y) {
  await send('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', clickCount: 1 });
  await sleep(60);
  await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', clickCount: 1 });
}

async function open(seed, expectPath) {
  responses.length = 0;
  await send('Page.navigate', { url: `${webBase}/${seed}` });
  await sleep(2500);
  if (expectPath) {
    const hit = await waitForResponse(expectPath);
    console.log('  ', seed, '->', hit ? hit.status : 'no response');
  }
  await sleep(1500);
}

async function goTab(x, expectPath) {
  responses.length = 0;
  await click(x, NAV_Y);
  if (expectPath) await waitForResponse(expectPath);
  await sleep(2500);
}

await send('Page.enable');
await send('Runtime.enable');
await send('Network.enable');
await send('Emulation.setDeviceMetricsOverride', { width: WIDTH, height: HEIGHT, deviceScaleFactor: DPR, mobile: true });
await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: 'dark' }] });

// 真后端：三页
await open('seed.html', '/api/status');
await shot('01-status.png');
await goTab(TAB_MODELS, '/api/models');
await shot('02-models.png');
await goTab(TAB_SETTINGS);
await shot('03-settings.png');

// 浅色模式（跟随系统）
await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: 'light' }] });
await goTab(TAB_STATUS, '/api/status');
await shot('04-status-light.png');

// 假后端：大肥鱼停止 + 模型页
await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: 'dark' }] });
await open('seed_mock.html', '/api/status');
await shot('05-bot-down.png');
await goTab(TAB_MODELS, '/api/models');
await shot('06-mock-models.png');

// 关掉的端口：连不上时的具体原因
await open('seed_dead.html', null);
await sleep(4000);
await shot('07-offline.png');

console.log('api calls:');
for (const r of responses.filter((r) => r.url.includes('/api/'))) console.log(' ', r.status, r.url);
if (consoleErrors.length) {
  console.log('console errors:');
  for (const e of consoleErrors.slice(0, 10)) console.log(' ', e);
}
ws.close();
