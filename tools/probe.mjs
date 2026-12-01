// 交互探针：按顺序执行动作，用来找元素坐标、验证交互。
// 用法：node tools/probe.mjs open:seed_mock.html nav:206 click:392,30 shot:sheet.png
import { writeFileSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';

const actions = process.argv.slice(2);
const outDir = process.env.SHOT_DIR ?? 'screenshots';
mkdirSync(outDir, { recursive: true });

const WIDTH = Number(process.env.PROBE_W || 412);
const HEIGHT = Number(process.env.PROBE_H || 915);
const DPR = 2;

const targets = await (await fetch('http://127.0.0.1:9222/json')).json();
const page = targets.find((t) => t.type === 'page');
const ws = new WebSocket(page.webSocketDebuggerUrl);
await new Promise((res, rej) => {
  ws.onopen = res;
  ws.onerror = rej;
});

let nextId = 1;
const pending = new Map();
ws.onmessage = (ev) => {
  const msg = JSON.parse(ev.data);
  if (msg.id && pending.has(msg.id)) {
    const { resolve, reject } = pending.get(msg.id);
    pending.delete(msg.id);
    if (msg.error) reject(new Error(JSON.stringify(msg.error)));
    else resolve(msg.result);
    return;
  }
  // 拦截 POST：故意拖几秒，用来拍「切换中」那一瞬间
  if (msg.method === 'Fetch.requestPaused') {
    const { requestId, request } = msg.params;
    const delay = globalThis.__postDelay ?? 0;
    const isPost = request.method === 'POST';
    setTimeout(() => {
      ws.send(JSON.stringify({ id: nextId++, method: 'Fetch.continueRequest', params: { requestId } }));
    }, isPost ? delay : 0);
  }
};
function send(method, params = {}) {
  const id = nextId++;
  ws.send(JSON.stringify({ id, method, params }));
  return new Promise((resolve, reject) => pending.set(id, { resolve, reject }));
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function click(x, y) {
  await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y });
  await send('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', clickCount: 1 });
  await sleep(60);
  await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', clickCount: 1 });
}

await send('Page.enable');
await send('Runtime.enable');
await send('Emulation.setDeviceMetricsOverride', { width: WIDTH, height: HEIGHT, deviceScaleFactor: DPR, mobile: true });
await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: 'dark' }] });

for (const action of actions) {
  const [verb, ...rest] = action.split(':');
  const arg = rest.join(':');
  if (verb === 'open') {
    await send('Page.navigate', { url: `http://127.0.0.1:8080/${arg}` });
    await sleep(4500);
    console.log('open', arg);
  } else if (verb === 'nav') {
    await click(Number(arg), HEIGHT - 36);
    await sleep(2500);
    console.log('nav', arg);
  } else if (verb === 'click') {
    const [x, y] = arg.split(',').map(Number);
    await click(x, y);
    await sleep(1200);
    console.log('click', x, y);
  } else if (verb === 'type') {
    await send('Input.insertText', { text: arg });
    await sleep(600);
    console.log('type', arg);
  } else if (verb === 'longpress') {
    const [x, y] = arg.split(',').map(Number);
    await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y });
    await send('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', clickCount: 1 });
    await sleep(900);
    await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', clickCount: 1 });
    await sleep(900);
    console.log('longpress', x, y);
  } else if (verb === 'key') {
    await send('Input.dispatchKeyEvent', { type: 'keyDown', key: arg, windowsVirtualKeyCode: arg === 'Enter' ? 13 : 0 });
    await send('Input.dispatchKeyEvent', { type: 'keyUp', key: arg, windowsVirtualKeyCode: arg === 'Enter' ? 13 : 0 });
    await sleep(600);
    console.log('key', arg);
  } else if (verb === 'wait') {
    await sleep(Number(arg));
  } else if (verb === 'shot') {
    const { data } = await send('Page.captureScreenshot', { format: 'png' });
    writeFileSync(join(outDir, arg), Buffer.from(data, 'base64'));
    console.log('shot', arg);
  } else if (verb === 'wheel') {
    const dy = Number(arg);
    await send('Input.dispatchMouseEvent', {
      type: 'mouseWheel',
      x: 206,
      y: 600,
      deltaX: 0,
      deltaY: dy,
    });
    await sleep(700);
    console.log('wheel', dy);
  } else if (verb === 'media') {
    await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: arg }] });
    console.log('media', arg);
    await sleep(1500);
  } else if (verb === 'offline') {
    await send('Network.enable', {});
    await send('Network.emulateNetworkConditions', {
      offline: true,
      latency: 0,
      downloadThroughput: 0,
      uploadThroughput: 0,
    });
    console.log('offline');
    await sleep(500);
  } else if (verb === 'online') {
    await send('Network.emulateNetworkConditions', {
      offline: false,
      latency: 0,
      downloadThroughput: -1,
      uploadThroughput: -1,
    });
    console.log('online');
    await sleep(500);
  } else if (verb === 'throttle') {
    // 把下载限速到 arg KB/s，好让进度条停在半路
    const bps = Math.max(1, Number(arg)) * 1024;
    await send('Network.enable', {});
    await send('Network.emulateNetworkConditions', {
      offline: false,
      latency: 40,
      downloadThroughput: bps,
      uploadThroughput: bps,
    });
    console.log('throttle', `${arg} KB/s`);
    await sleep(500);
  } else if (verb === 'slowpost') {
    // 让每个 POST 晚 arg 毫秒再放行（只在这次探针里生效）
    globalThis.__postDelay = Number(arg);
    await send('Fetch.enable', { patterns: [{ urlPattern: '*', requestStage: 'Request' }] });
    console.log('slowpost', `${arg} ms`);
    await sleep(200);
  } else if (verb === 'latency') {
    // 给每个请求加固定延迟（毫秒），用来把「切换中」那一瞬间拍下来
    await send('Network.enable', {});
    await send('Network.emulateNetworkConditions', {
      offline: false,
      latency: Number(arg),
      downloadThroughput: -1,
      uploadThroughput: -1,
    });
    console.log('latency', `${arg} ms`);
    await sleep(300);
  } else if (verb === 'sem') {
    // 打开 Flutter 的语义树，方便按名字找元素
    const r = await send('Runtime.evaluate', {
      expression: `(()=>{const p=document.querySelector('flt-semantics-placeholder'); if(p){p.click(); return 'enabled';} return 'already';})()`,
      returnByValue: true,
    });
    console.log('sem', r.result?.value);
    await sleep(1200);
  } else if (verb === 'labels') {
    const r = await send('Runtime.evaluate', {
      expression: `(()=>[...document.querySelectorAll('flt-semantics')].map(e=>({l:e.getAttribute('aria-label'),r:e.getAttribute('role'),x:Math.round(e.getBoundingClientRect().x),y:Math.round(e.getBoundingClientRect().y),w:Math.round(e.getBoundingClientRect().width),h:Math.round(e.getBoundingClientRect().height)})).filter(o=>o.l||o.r))()`,
      returnByValue: true,
    });
    console.log('labels', JSON.stringify(r.result?.value));
  } else if (verb === 'tap') {
    // 按 aria-label 精确点击语义节点中心
    const expr = `(()=>{const els=[...document.querySelectorAll('flt-semantics')].filter(e=>((e.getAttribute('aria-label')||'')+' '+(e.textContent||'')).includes(${JSON.stringify(arg)})); if(!els.length) return 'not-found'; const el=els[els.length-1]; const b=el.getBoundingClientRect(); return {x:Math.round(b.x+b.width/2), y:Math.round(b.y+b.height/2)};})()`;
    const r = await send('Runtime.evaluate', { expression: expr, returnByValue: true });
    const v = r.result?.value;
    if (!v || typeof v === 'string') {
      console.log('tap', arg, v);
    } else {
      await click(v.x, v.y);
      console.log('tap', arg, v.x, v.y);
      await sleep(1500);
    }
  } else if (verb === 'eval') {
    const r = await send('Runtime.evaluate', { expression: arg, returnByValue: true, awaitPromise: true });
    console.log('eval', JSON.stringify(r.result?.value));
  }
}
ws.close();
