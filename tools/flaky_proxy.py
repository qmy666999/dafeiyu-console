"""只让 /api/models 挂掉的反向代理，用来验证“一块出错不影响整页”。

其它请求原样转发到 http://127.0.0.1:9200，/api/models 直接返回 500。
仅用于本机截图验证，不参与发布。
"""

import http.server
import json
import urllib.error
import urllib.request

LISTEN = ("127.0.0.1", 9211)
UPSTREAM = "http://127.0.0.1:9200"
CORS = {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Headers": "*",
    "Access-Control-Allow-Methods": "GET,POST,PUT,PATCH,DELETE,OPTIONS",
}


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        print("proxy:", fmt % args)

    def _reply(self, status, payload: bytes, ctype="application/json; charset=utf-8"):
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(payload)))
        for k, v in CORS.items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(payload)

    def _proxy(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None

        if self.command == "OPTIONS":
            self._reply(204, b"")
            return

        if self.path.startswith("/api/models"):
            err = {"ok": False, "error": "模型服务暂时不可用（模拟故障）"}
            self._reply(500, json.dumps(err, ensure_ascii=False).encode("utf-8"))
            return

        req = urllib.request.Request(
            UPSTREAM + self.path, data=body, method=self.command
        )
        for key in ("Authorization", "Content-Type", "Accept"):
            if self.headers.get(key):
                req.add_header(key, self.headers[key])

        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                payload = resp.read()
                self._reply(resp.status, payload, resp.headers.get("Content-Type") or "application/json")
        except urllib.error.HTTPError as exc:
            self._reply(exc.code, exc.read() or b"{}")
        except Exception as exc:  # noqa: BLE001 - 验证脚本，打印出来就行
            print("proxy error:", exc)
            self._reply(502, json.dumps({"ok": False, "error": f"代理出错：{exc}"}, ensure_ascii=False).encode())

    do_GET = _proxy
    do_POST = _proxy
    do_PUT = _proxy
    do_PATCH = _proxy
    do_DELETE = _proxy


if __name__ == "__main__":
    server = http.server.ThreadingHTTPServer(LISTEN, Handler)
    print(f"flaky proxy on http://{LISTEN[0]}:{LISTEN[1]} -> {UPSTREAM}")
    server.serve_forever()
