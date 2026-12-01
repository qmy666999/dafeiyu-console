"""带日志的转发代理：把 9211 的请求原样转给 9200，并把路径记下来。

只用于验收「进页面到底发了哪些请求」，用完就删，不进仓库。
"""

from __future__ import annotations

import http.client
import pathlib
import sys
import threading

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TARGET = ("127.0.0.1", 9200)
LOG = pathlib.Path(r"C:\Users\QMYU\Documents\deepseek-harness\default-workspace\.tmp_proxy.log")
LOCK = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _forward(self, method: str) -> None:
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
        with LOCK:
            with LOG.open("a", encoding="utf-8") as fh:
                fh.write("%s %s\n" % (method, self.path))

        conn = http.client.HTTPConnection(*TARGET, timeout=30)
        headers = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "connection")}
        try:
            conn.request(method, self.path, body=body, headers=headers)
            resp = conn.getresponse()
            payload = resp.read()
            self.send_response(resp.status)
            for key, value in resp.getheaders():
                if key.lower() in ("content-length", "transfer-encoding", "connection"):
                    continue
                self.send_header(key, value)
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
        except Exception as exc:  # noqa: BLE001
            text = ("代理转发失败：%s" % exc).encode("utf-8")
            self.send_response(502)
            self.send_header("Content-Length", str(len(text)))
            self.end_headers()
            self.wfile.write(text)
        finally:
            conn.close()

    def do_GET(self) -> None:  # noqa: N802
        self._forward("GET")

    def do_POST(self) -> None:  # noqa: N802
        self._forward("POST")

    def do_PUT(self) -> None:  # noqa: N802
        self._forward("PUT")

    def do_PATCH(self) -> None:  # noqa: N802
        self._forward("PATCH")

    def do_DELETE(self) -> None:  # noqa: N802
        self._forward("DELETE")

    def do_OPTIONS(self) -> None:  # noqa: N802
        self._forward("OPTIONS")

    def log_message(self, *args) -> None:  # 静音
        return


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9211
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
