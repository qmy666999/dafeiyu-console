// 生成 build/web/seed*.html：先把服务器地址和 Token 写进 localStorage，再跳回首页。
// 这些文件里含加密后的 Token，截图跑完要删掉（flutter clean 也会清）。
// 用法：node tools/make_seeds.mjs <token>
import { writeFileSync } from 'node:fs';
import { join } from 'node:path';

const token = process.argv[2] ?? '';
if (!token) {
  console.error('需要一个 token 参数');
  process.exit(1);
}

const base = process.env.SEED_OUT || 'app/build/web';

function page(name, serverUrl) {
  const html = `<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>seed</title></head>
<body><p>seeding…</p>
<script>
(async () => {
  const token = ${JSON.stringify(token)};
  const serverUrl = ${JSON.stringify(serverUrl)};
  const enc = new TextEncoder();
  const b64 = (buf) => btoa(String.fromCharCode(...new Uint8Array(buf)));

  const rawKey = crypto.getRandomValues(new Uint8Array(32));
  const key = await crypto.subtle.importKey('raw', rawKey, { name: 'AES-GCM' }, false, ['encrypt']);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, enc.encode(token));

  localStorage.setItem('FlutterSecureStorage', b64(rawKey));
  localStorage.setItem('FlutterSecureStorage.console_token', b64(iv) + '.' + b64(ct));
  localStorage.setItem('flutter.server_base_url', JSON.stringify(serverUrl));
  location.replace('/');
})();
</script>
</body></html>`;
  writeFileSync(join(base, name), html, 'utf8');
  console.log('wrote', name, '->', serverUrl);
}

page('seed.html', 'http://127.0.0.1:9200');
page('seed_mock.html', 'http://127.0.0.1:9210');
page('seed_dead.html', 'http://127.0.0.1:9299');
page('seed_remote.html', 'https://qmypc.tail7337aa.ts.net:8443/console');
page('seed_bad.html', 'https://qmypc.tail7337aa.ts.net/console');
