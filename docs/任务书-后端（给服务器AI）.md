# 任务书（后端）：大肥鱼控制台后端服务

> **只做这一份。** 不要碰 App，不要碰 FluffyChatX。
> 做完跑第 7 节「后端验收」7 条，全过才算完成。

# 大肥鱼控制台：后端 + Android App（一体化任务书）

> **这份文档分两半，发给两个 AI：**
> - **第一部分（后端）→ 服务器 AI**
> - **第二部分（App）→ 软件 AI**
>
> **顺序不能反：后端先跑通，App 后做。**

---

# 第一部分：后端（给服务器 AI）

## 1.1 目标

在电脑上加一个管理服务，给手机 App 用。**不动现有的 Synapse / bot / Ollama / ASR。**

```
手机 App / 浏览器
      ↓ HTTPS + Bearer Token（只在内网或 Tailscale）
console.py  :9200
      ↓
Ollama:11434   Synapse:8008   bot(.env + 进程)   ASR:9100
```

## 1.2 文件位置

```
C:\matrix-ai\tools\console.py      主服务
C:\matrix-ai\start-console.ps1     启动脚本
C:\matrix-ai\logs\console.log      日志
```

`.env` 里加两项：

```
CONSOLE_TOKEN=<随机生成 32 位>
SYNAPSE_ADMIN_TOKEN=<一个管理员账号的 access_token>
```

> 管理员 token 怎么拿：
> 1. 先在 `homeserver.yaml` 的 `users` 段加
>    `admin_users: ["@me:qmypc.tail7337aa.ts.net"]`
> 2. 重启 Synapse
> 3. 用 `me` 登录拿 access_token（token 已设为永不过期），写进 `.env`

## 1.3 依赖

```powershell
C:\matrix-ai\synapse-venv\Scripts\pip install fastapi uvicorn httpx psutil
```

## 1.4 接口清单

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/ping` | 健康检查，不需要 token |
| GET | `/api/status` | 各服务存活 + 磁盘 + 运行时长 |
| GET | `/api/models` | Ollama 模型列表（名字 + 大小） |
| POST | `/api/models/pull` | 下载模型，SSE 流式进度 |
| DELETE | `/api/models/{name}` | 删除模型 |
| GET | `/api/bot` | 大肥鱼当前配置（模型、人设） |
| POST | `/api/bot/model` | 切换模型 + 重启 bot |
| POST | `/api/bot/restart` | 只重启 bot |
| GET | `/api/users` | Matrix 用户列表 |
| POST | `/api/users` | 建号 `{username,password}` |
| POST | `/api/users/{user_id}/password` | 改密码 |
| POST | `/api/users/{user_id}/deactivate` | 停用账号 |
| GET | `/api/register-window` | 注册开关状态 |
| POST | `/api/register-window` | 开关注册 `{open:true}` |

响应统一：

```json
{"ok": true, "data": {...}}
{"ok": false, "error": "人话说明"}
```

## 1.5 关键实现

```python
import os, json, time, subprocess, sqlite3, shutil
from pathlib import Path
from fastapi import FastAPI, Header, HTTPException, Request
from fastapi.responses import StreamingResponse
import httpx, psutil

BASE = Path(r"C:\matrix-ai")
OLLAMA = "http://127.0.0.1:11434"
SYNAPSE = "http://127.0.0.1:8008"
ASR = "http://127.0.0.1:9100"

TOKEN = os.environ["CONSOLE_TOKEN"]
ADMIN = os.environ["SYNAPSE_ADMIN_TOKEN"]

app = FastAPI()

def auth(authorization: str | None):
    if authorization != f"Bearer {TOKEN}":
        raise HTTPException(401, "token 无效")

def ok(data): return {"ok": True, "data": data}
def err(msg): raise HTTPException(400, msg)

# ---------- 状态 ----------
def port_up(port: int) -> bool:
    import socket
    with socket.socket() as s:
        s.settimeout(1)
        return s.connect_ex(("127.0.0.1", port)) == 0

def bot_running() -> bool:
    out = subprocess.run(
        ["powershell", "-NoProfile", "-Command",
         "Get-CimInstance Win32_Process -Filter \"Name='python.exe'\" | "
         "Where-Object { $_.CommandLine -match 'bot\\\\bot\\.py' } | "
         "Measure-Object | Select-Object -ExpandProperty Count"],
        capture_output=True, text=True)
    try: return int(out.stdout.strip()) > 0
    except: return False

@app.get("/api/ping")
def ping(): return {"ok": True}

@app.get("/api/status")
def status(authorization: str | None = Header(None)):
    auth(authorization)
    loaded = None
    try:
        ps = httpx.get(f"{OLLAMA}/api/ps", timeout=3).json()
        if ps.get("models"):
            loaded = ps["models"][0]["name"]
    except Exception: pass

    du = shutil.disk_usage("C:\\")
    return ok({
        "synapse": {"up": port_up(8008)},
        "bot":     {"up": bot_running()},
        "asr":     {"up": port_up(9100)},
        "ollama":  {"up": port_up(11434), "loaded": loaded},
        "diskFree": f"{du.free / 1024**3:.1f} GB",
        "diskTotal": f"{du.total / 1024**3:.1f} GB",
        "cpu": psutil.cpu_percent(interval=0.3),
        "mem": psutil.virtual_memory().percent,
        "uptime": str(__import__("datetime").datetime.now() - __import__("datetime").datetime.fromtimestamp(psutil.boot_time())).split(".")[0],
    })

# ---------- 模型 ----------
@app.get("/api/models")
def models(authorization: str | None = Header(None)):
    auth(authorization)
    r = httpx.get(f"{OLLAMA}/api/tags", timeout=10).json()
    return ok([{"name": m["name"], "size": m["size"]} for m in r.get("models", [])])

@app.post("/api/models/pull")
def pull(body: dict, authorization: str | None = Header(None)):
    auth(authorization)
    name = body.get("model")
    if not name: err("缺少 model")

    def gen():
        with httpx.stream("POST", f"{OLLAMA}/api/pull",
                          json={"model": name, "stream": True},
                          timeout=httpx.Timeout(None, connect=30)) as r:
            for line in r.iter_lines():
                if line:
                    yield f"data: {line}\n\n"
        yield "data: {\"status\":\"done\"}\n\n"

    return StreamingResponse(gen(), media_type="text/event-stream")

@app.delete("/api/models/{name:path}")
def delete_model(name: str, authorization: str | None = Header(None)):
    auth(authorization)
    r = httpx.request("DELETE", f"{OLLAMA}/api/delete", json={"model": name}, timeout=30)
    if r.status_code != 200: err(f"删除失败：{r.text}")
    return ok({"deleted": name})

# ---------- 大肥鱼 ----------
def read_env() -> dict:
    env = {}
    for line in (BASE / ".env").read_text(encoding="utf-8").splitlines():
        if "=" in line and not line.strip().startswith("#"):
            k, v = line.split("=", 1)
            env[k.strip()] = v.strip()
    return env

def edit_env(key: str, value: str):
    """只改一行，不改其它内容"""
    p = BASE / ".env"
    lines = p.read_text(encoding="utf-8").splitlines()
    found = False
    for i, line in enumerate(lines):
        if line.strip().startswith(f"{key}="):
            lines[i] = f"{key}={value}"
            found = True
            break
    if not found:
        lines.append(f"{key}={value}")
    p.write_text("\n".join(lines) + "\n", encoding="utf-8")

def restart_bot():
    subprocess.run(["powershell", "-NoProfile", "-Command",
        "Get-CimInstance Win32_Process -Filter \"Name='python.exe'\" | "
        "Where-Object { $_.CommandLine -match 'bot\\\\bot\\.py' } | "
        "ForEach-Object { Stop-Process -Id $_.ProcessId -Force }"],
        capture_output=True)
    time.sleep(1)
    subprocess.Popen(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass",
                      "-File", str(BASE / "start-bot.ps1")],
                     creationflags=subprocess.CREATE_NO_WINDOW)

@app.get("/api/bot")
def bot_info(authorization: str | None = Header(None)):
    auth(authorization)
    env = read_env()
    return ok({
        "model": env.get("BOT_MODEL") or env.get("OLLAMA_MODEL") or "未知",
        "persona": env.get("BOT_DISPLAY_NAME", ""),
        "running": bot_running(),
        # 把 .env 里看起来像模型的键都带出来，方便 App 显示
        "envKeys": [k for k in env if "MODEL" in k.upper()],
    })

@app.post("/api/bot/model")
def set_bot_model(body: dict, authorization: str | None = Header(None)):
    auth(authorization)
    model = body.get("model")
    if not model: err("缺少 model")

    # 1) 确认模型存在
    tags = httpx.get(f"{OLLAMA}/api/tags", timeout=10).json()
    if not any(m["name"] == model for m in tags.get("models", [])):
        err(f"模型 {model} 还没下载")

    # 2) 改 .env（键名以实际为准：BOT_MODEL 或 OLLAMA_MODEL）
    env = read_env()
    key = "BOT_MODEL" if "BOT_MODEL" in env else "OLLAMA_MODEL"
    if key not in env: err("在 .env 里找不到模型配置项，请先确认键名")

    edit_env(key, model)

    # 3) 重启
    restart_bot()
    time.sleep(4)

    if not bot_running():
        return {"ok": False, "error": "配置已改，但 bot 没起来，去看日志"}

    return ok({"model": model, "restarted": True})

@app.post("/api/bot/restart")
def api_restart_bot(authorization: str | None = Header(None)):
    auth(authorization)
    restart_bot()
    time.sleep(4)
    return ok({"running": bot_running()})

# ---------- Matrix 用户 ----------
def admin_headers():
    return {"Authorization": f"Bearer {ADMIN}"}

@app.get("/api/users")
def users(authorization: str | None = Header(None), from_: int = 0, limit: int = 50):
    auth(authorization)
    r = httpx.get(f"{SYNAPSE}/_synapse/admin/v2/users",
                  params={"from": from_, "limit": limit, "guests": "false"},
                  headers=admin_headers(), timeout=20)
    if r.status_code != 200: err(f"查询失败：{r.text}")
    d = r.json()
    return ok({
        "total": d.get("total"),
        "next": d.get("next_token"),
        "users": [{
            "user_id": u["name"],
            "displayname": u.get("displayname") or "",
            "admin": u.get("admin", False),
            "deactivated": u.get("deactivated", False),
            "avatar": u.get("avatar_url") or "",
            "created": u.get("creation_ts"),
        } for u in d.get("users", [])],
    })

@app.post("/api/users")
def create_user(body: dict, authorization: str | None = Header(None)):
    auth(authorization)
    name = body.get("username")
    pwd = body.get("password")
    if not name or not pwd: err("缺少用户名或密码")
    uid = f"@{name}:qmypc.tail7337aa.ts.net"
    r = httpx.put(f"{SYNAPSE}/_synapse/admin/v2/users/{uid}",
                  json={"password": pwd, "displayname": body.get("displayname", name)},
                  headers=admin_headers(), timeout=20)
    if r.status_code not in (200, 201): err(f"建号失败：{r.text}")
    return ok({"user_id": uid})

@app.post("/api/users/{user_id}/password")
def set_password(user_id: str, body: dict, authorization: str | None = Header(None)):
    auth(authorization)
    r = httpx.put(f"{SYNAPSE}/_synapse/admin/v2/users/{user_id}",
                  json={"password": body.get("password", "")},
                  headers=admin_headers(), timeout=20)
    if r.status_code != 200: err(f"改密码失败：{r.text}")
    return ok({"user_id": user_id})

@app.post("/api/users/{user_id}/deactivate")
def deactivate(user_id: str, authorization: str | None = Header(None)):
    auth(authorization)
    r = httpx.post(f"{SYNAPSE}/_synapse/admin/v1/deactivate/{user_id}",
                   json={"erase": False}, headers=admin_headers(), timeout=30)
    if r.status_code != 200: err(f"停用失败：{r.text}")
    return ok({"user_id": user_id})

# ---------- 注册窗口 ----------
HS_YAML = BASE / "synapse-data" / "homeserver.yaml"

def reg_open() -> bool:
    txt = HS_YAML.read_text(encoding="utf-8")
    for line in txt.splitlines():
        s = line.strip()
        if s.startswith("enable_registration:"):
            return "true" in s.lower()
    return False

@app.get("/api/register-window")
def get_window(authorization: str | None = Header(None)):
    auth(authorization)
    return ok({"open": reg_open()})

@app.post("/api/register-window")
def set_window(body: dict, authorization: str | None = Header(None)):
    auth(authorization)
    want = bool(body.get("open"))
    txt = HS_YAML.read_text(encoding="utf-8")
    out, done = [], False
    for line in txt.splitlines():
        s = line.strip()
        if s.startswith("enable_registration:"):
            out.append(f"enable_registration: {'true' if want else 'false'}")
            done = True
        elif s.startswith("enable_registration_without_verification:"):
            out.append(f"enable_registration_without_verification: {'true' if want else 'false'}")
        else:
            out.append(line)
    if not done:
        err("homeserver.yaml 里没找到 enable_registration")

    shutil.copy(HS_YAML, str(HS_YAML) + ".bak")
    HS_YAML.write_text("\n".join(out) + "\n", encoding="utf-8")

    # 重启 synapse（沿用现有脚本；没有的话用 watchdog）
    subprocess.run(["powershell", "-NoProfile", "-Command",
        "Get-CimInstance Win32_Process -Filter \"Name='python.exe'\" | "
        "Where-Object { $_.CommandLine -match 'synapse' } | "
        "ForEach-Object { Stop-Process -Id $_.ProcessId -Force }"], capture_output=True)
    time.sleep(2)
    subprocess.Popen(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass",
                      "-File", str(BASE / "start-synapse.ps1")],
                     creationflags=subprocess.CREATE_NO_WINDOW)

    time.sleep(8)
    return ok({"open": want, "synapseUp": port_up(8008)})
```

## 1.6 启动脚本

`C:\matrix-ai\start-console.ps1`

```powershell
cd C:\matrix-ai
Get-Content .env | ForEach-Object {
  if ($_ -match '^([^=]+)=(.*)$') {
    [Environment]::SetEnvironmentVariable($matches[1].Trim(), $matches[2].Trim(), 'Process')
  }
}
& C:\matrix-ai\synapse-venv\Scripts\python.exe -m uvicorn console:app `
  --host 0.0.0.0 --port 9200 *>> C:\matrix-ai\logs\console.log
```

## 1.7 防火墙 + 守护

```powershell
New-NetFirewallRule -DisplayName "Console 9200 LAN" -Direction Inbound `
  -Protocol TCP -LocalPort 9200 -Action Allow -Profile Private
```

把 9200 加进现有的 `watchdog.ps1`（30 秒巡检，挂了就拉起）。

## 1.8 后端验收（必须逐条跑）

```powershell
# 1 健康
curl.exe http://127.0.0.1:9200/api/ping
# → {"ok":true}

# 2 状态
curl.exe -H "Authorization: Bearer <TOKEN>" http://127.0.0.1:9200/api/status
# → synapse/bot/asr/ollama 都是 true，带磁盘和 CPU

# 3 模型列表
curl.exe -H "Authorization: Bearer <TOKEN>" http://127.0.0.1:9200/api/models

# 4 换模型
curl.exe -X POST http://127.0.0.1:9200/api/bot/model `
  -H "Authorization: Bearer <TOKEN>" -H "Content-Type: application/json" `
  -d "{\"model\":\"qwen3:14b\"}"
# → bot 重启，群里能回话，回复用的是新模型

# 5 用户列表
curl.exe -H "Authorization: Bearer <TOKEN>" http://127.0.0.1:9200/api/users

# 6 建号
curl.exe -X POST http://127.0.0.1:9200/api/users `
  -H "Authorization: Bearer <TOKEN>" -H "Content-Type: application/json" `
  -d "{\"username\":\"test01\",\"password\":\"Test123456\"}"

# 7 手机（同一 Wi-Fi）浏览器打开
# http://192.168.31.154:9200/api/ping
```

**7 条全过，后端才算完成。任何一条不过，先修，别去做 App。**

---

# 交付与纪律（后端）

## 交付要求

```
1. 后端 7 条验收的完整输出（curl 结果原文）
2. .env 新增了哪些键（不要贴 token 值）
3. 防火墙规则是否加好
4. 出任何问题，贴原文报错，不要只说"失败了"
```

## 安全红线

- 9200 只开内网/Tailscale，**绝不能走 Funnel 公网**
- 所有改动类接口必须校验 token
- 下载模型一次只允许一个
- `.env` 只改目标那一行，**不要整体重写**

## 分期

一期只做一件事：先把 `/api/ping` `/api/status` `/api/models` `/api/bot/model` 做出来并验收，
再做账号管理和注册窗口。做完一期验收再进下一期。
