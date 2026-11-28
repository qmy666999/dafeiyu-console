"""本地假 console 服务器：用来验证 App 的各种 UI 分支（不改真后端）。

用法：python tools/mock_console.py [port]
端点与 C:\matrix-ai\tools\console.py 一致，数据是伪造的：
  - 大肥鱼默认是「停止」状态，用来验证首页标红
  - 切换模型只改内存状态并假装重启 3 秒
  - 下载模型走 SSE，20 步走完，用来验证进度条
"""

import json
import sys
import time
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

STATE = {
    "model": "qwen3:14b",
    "bot_up": False,
    "models": [
        {"name": "qwen3:14b", "size": 9000000000, "sizeGB": 8.38, "params": "14.8B", "quant": "Q4_K_M", "modified": "2026-11-20"},
        {"name": "deepseek-r1:8b", "size": 4920000000, "sizeGB": 4.58, "params": "8.0B", "quant": "Q4_K_M", "modified": "2026-11-18"},
        {"name": "bge-m3:latest", "size": 1160000000, "sizeGB": 1.08, "params": "566.70M", "quant": "F16", "modified": "2026-11-10"},
    ],
}


def now():
    return datetime.now().strftime("%Y-%m-%d %H:%M:%S")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        sys.stderr.write("%s %s\n" % (self.command, fmt % args))

    def _cors(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS")

    def _json(self, payload, code=200):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self._cors()
        self.end_headers()
        self.wfile.write(body)

    def _ok(self, data):
        self._json({"ok": True, "data": data})

    def _models(self):
        return [dict(m, loaded=(m["name"] == STATE["model"])) for m in STATE["models"]]

    def do_OPTIONS(self):
        self.send_response(204)
        self._cors()
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/api/ping":
            self._ok({"pong": True, "time": now()})
        elif path == "/api/status":
            self._ok({
                "synapse": {"up": True},
                "bot": {"up": STATE["bot_up"], "heartbeatAge": 2 if STATE["bot_up"] else 9999},
                "asr": {"up": True},
                "ollama": {"up": True, "loaded": STATE["model"]},
                "mediaProxy": {"up": True},
                "diskFree": "42.1 GB",
                "diskTotal": "476 GB",
                "cpu": 12.0,
                "mem": 63.0,
                "uptime": "3 days, 4:12:00",
            })
        elif path == "/api/models":
            self._ok(sorted(self._models(), key=lambda m: -m["sizeGB"]))
        elif path == "/api/bot":
            self._ok({"model": STATE["model"], "persona": "大肥鱼", "running": STATE["bot_up"], "temperature": 0.65})
        else:
            self._json({"ok": False, "error": "没有这个接口"}, 404)

    def do_POST(self):
        path = self.path.split("?")[0]
        length = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(length) or b"{}")
        except json.JSONDecodeError:
            body = {}

        if path == "/api/bot/model":
            name = body.get("model", "")
            names = [m["name"] for m in STATE["models"]]
            if name not in names:
                self._json({"ok": False, "error": f"模型 {name} 还没下载"}, 400)
                return
            STATE["model"] = name
            time.sleep(3)  # 假装重启
            STATE["bot_up"] = True
            self._ok({"model": name})
        elif path == "/api/bot/restart":
            time.sleep(2)
            STATE["bot_up"] = True
            self._ok({"restarted": True})
        elif path == "/api/models/pull":
            name = body.get("model", "")
            self._pull(name)
        else:
            self._json({"ok": False, "error": "没有这个接口"}, 404)

    def _pull(self, name):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self._cors()
        self.end_headers()
        total = 800 * 1024 * 1024
        steps = 20
        for i in range(steps + 1):
            if i == 0:
                chunk = {"status": "pulling manifest"}
            elif i < steps:
                chunk = {"status": "downloading", "total": total, "completed": total * i // steps}
            else:
                # 真 Ollama 在 success 时模型已经在列表里了，这里也先入库再报成功
                known = [m["name"] for m in STATE["models"]]
                if name and name not in known:
                    STATE["models"].append({
                        "name": name, "size": 400000000, "sizeGB": 0.4, "params": "0.5B",
                        "quant": "Q4_K_M", "modified": "2026-11-28",
                    })
                chunk = {"status": "success"}
            self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode("utf-8"))
            self.wfile.flush()
            time.sleep(0.45)
        self.wfile.write(b'data: {"status":"done"}\n\n')
        self.wfile.flush()

    def do_DELETE(self):
        path = self.path.split("?")[0]
        prefix = "/api/models/"
        if path.startswith(prefix):
            name = path[len(prefix):]
            STATE["models"] = [m for m in STATE["models"] if m["name"] != name]
            self._ok({"deleted": name})
        else:
            self._json({"ok": False, "error": "没有这个接口"}, 404)


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9210
    print(f"mock console on http://127.0.0.1:{port}", flush=True)
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
