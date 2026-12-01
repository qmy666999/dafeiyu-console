#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
大肥鱼控制台后端（给手机 App 用）
监听 0.0.0.0:9200，只在局域网 / Tailscale 上用，绝对不要挂到公网 Funnel。

启动：C:\\matrix-ai\\start-console.ps1（会先载入 C:\\matrix-ai\\.env）
日志：C:\\matrix-ai\\logs\\console.log

设计原则（和任务书一致）：
  - 不动 Synapse / bot / Ollama / ASR 的现有配置，只做"读状态 + 改 .env / 重启进程"
  - 统一响应 {"ok": true, "data": ...} / {"ok": false, "error": "人话"}
  - 除 /api/ping 外全部要 Authorization: Bearer <CONSOLE_TOKEN>
"""
from __future__ import annotations

import asyncio
import json
import os
import random
import re
import shutil
import socket
import string
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

import httpx
import psutil
from fastapi import FastAPI, Header, HTTPException, Query, Request
from fastapi.responses import JSONResponse, StreamingResponse

BASE = Path(r"C:\matrix-ai")
ROOT_ENV = BASE / ".env"
BOT_ENV = BASE / "bot" / "bot.env"
BOT_SETTINGS = BASE / "bot" / "settings.json"
HS_YAML = BASE / "synapse-data" / "homeserver.yaml"
LOGDIR = BASE / "logs"
CONSOLE_LOG = LOGDIR / "console.log"

VERSION = "0.10.0"

OLLAMA = "http://127.0.0.1:11434"
SYNAPSE = "http://127.0.0.1:8008"
ASR = "http://127.0.0.1:9100"

# bot 目录里放着 providers.py（机器人也用同一份），直接复用，避免两套读配置逻辑
sys.path.insert(0, str(BASE / "bot"))
import providers as prov  # noqa: E402

PY_SYNAPSE = str(BASE / "synapse-venv" / "Scripts" / "python.exe")
PY_BOT_VENV = str(BASE / "bot-venv" / "Scripts" / "python.exe")
SYNAPSE_CMD = [PY_SYNAPSE, "-m", "synapse.app.homeserver", "-c", str(HS_YAML)]

LOG_LOCK = asyncio.Lock()
PULL_LOCK = asyncio.Lock()

app = FastAPI(title="大肥鱼控制台后端", docs_url=None, redoc_url=None)


# ---------------------------------------------------------------- 基础设施
def log(msg: str) -> None:
    LOGDIR.mkdir(parents=True, exist_ok=True)
    line = "%s  %s\n" % (datetime.now().strftime("%Y-%m-%d %H:%M:%S"), msg)
    try:
        with open(CONSOLE_LOG, "a", encoding="utf-8") as f:
            f.write(line)
    except OSError:
        pass


def env_of(path: Path) -> dict:
    out = {}
    if not path.exists():
        return out
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        s = line.strip()
        if not s or s.startswith("#") or "=" not in s:
            continue
        k, v = s.split("=", 1)
        out[k.strip()] = v.strip()
    return out


def edit_env_line(path: Path, key: str, value: str) -> None:
    """只改目标那一行，其它内容一个字都不动。"""
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines() if path.exists() else []
    found = False
    for i, line in enumerate(lines):
        if re.match(r"^\s*%s\s*=" % re.escape(key), line):
            lines[i] = "%s=%s" % (key, value)
            found = True
            break
    if not found:
        lines.append("%s=%s" % (key, value))
    tmp = str(path) + ".tmp"
    Path(tmp).write_text("\n".join(lines) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def root_env(key: str) -> str:
    return env_of(ROOT_ENV).get(key, "")


def ok(data):
    return {"ok": True, "data": data}


def check_token(authorization: str | None) -> None:
    want = root_env("CONSOLE_TOKEN") or os.environ.get("CONSOLE_TOKEN", "")
    if not want:
        raise HTTPException(500, "服务器没配 CONSOLE_TOKEN")
    if authorization != "Bearer " + want:
        raise HTTPException(401, "token 无效")


def admin_headers() -> dict:
    tok = root_env("SYNAPSE_ADMIN_TOKEN") or os.environ.get("SYNAPSE_ADMIN_TOKEN", "")
    if not tok:
        raise HTTPException(500, "服务器没配 SYNAPSE_ADMIN_TOKEN")
    return {"Authorization": "Bearer " + tok}


@app.exception_handler(HTTPException)
async def http_error(_req: Request, exc: HTTPException):
    log("HTTP %s %s" % (exc.status_code, exc.detail))
    return JSONResponse({"ok": False, "error": str(exc.detail)}, status_code=exc.status_code)


@app.exception_handler(Exception)
async def any_error(_req: Request, exc: Exception):
    log("异常 %r" % (exc,))
    return JSONResponse({"ok": False, "error": "%s: %s" % (type(exc).__name__, exc)}, status_code=500)


def port_up(port: int, host: str = "127.0.0.1") -> bool:
    try:
        with socket.create_connection((host, port), timeout=1.0):
            return True
    except OSError:
        return False


def ps_count(pattern: str) -> int:
    script = (
        "Get-CimInstance Win32_Process -Filter \"Name='python.exe'\" | "
        "Where-Object { $_.CommandLine -match '%s' } | Measure-Object | "
        "Select-Object -ExpandProperty Count" % pattern
    )
    try:
        out = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command", script],
                             capture_output=True, text=True, timeout=25)
        return int((out.stdout or "0").strip() or 0)
    except Exception:  # noqa: BLE001
        return 0


def kill_by_pattern(pattern: str) -> int:
    script = (
        "Get-CimInstance Win32_Process -Filter \"Name='python.exe'\" | "
        "Where-Object { $_.CommandLine -match '%s' } | "
        "ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }" % pattern
    )
    try:
        subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command", script],
                       capture_output=True, text=True, timeout=30)
    except Exception:  # noqa: BLE001
        return 0
    return 1


BOT_RE = r"bot\\bot\.py"
SYNAPSE_RE = r"synapse\.app\.homeserver"


def bot_running() -> bool:
    return ps_count(BOT_RE) > 0


def synapse_running() -> bool:
    return port_up(8008)


async def wait_port(port: int, seconds: float) -> bool:
    deadline = time.time() + seconds
    while time.time() < deadline:
        if port_up(port):
            return True
        await asyncio.sleep(1.0)
    return port_up(port)


# ---------------------------------------------------------------- 服务重启
async def restart_bot() -> dict:
    """杀掉 bot，交给 supervisor 拉起来（supervisor 每轮都重读 bot.env）。"""
    before = ps_count(BOT_RE)
    # 先留标记，supervisor 看到就立刻重启、不计入崩溃退避（否则连点几次重启会退避到几分钟）
    try:
        (BASE / "bot" / "restart.request").write_text("console", encoding="utf-8")
    except OSError:
        pass
    kill_by_pattern(BOT_RE)
    log("restart bot: killed %s process(es)" % before)
    for _ in range(40):
        await asyncio.sleep(1.0)
        if bot_running():
            return {"running": True, "waited": True}
    # supervisor 没在跑 → 兜底自己起
    log("restart bot: supervisor 没拉起，自己起 start-bot.ps1")
    subprocess.Popen(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass",
                      "-File", str(BASE / "start-bot.ps1")],
                     creationflags=subprocess.CREATE_NO_WINDOW,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(30):
        await asyncio.sleep(1.0)
        if bot_running():
            return {"running": True, "waited": True}
    return {"running": False, "waited": True}


async def restart_synapse() -> bool:
    kill_by_pattern(SYNAPSE_RE)
    log("restart synapse: killed")
    # 优先让 watchdog 拉起（15 秒左右）；查不到就自己起
    if await wait_port(8008, 45):
        return True
    log("restart synapse: watchdog 没拉起，自己起")
    subprocess.Popen(SYNAPSE_CMD, cwd=str(BASE), creationflags=subprocess.CREATE_NO_WINDOW,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return await wait_port(8008, 60)


# ---------------------------------------------------------------- 健康
@app.get("/api/ping")
async def ping():
    return {"ok": True, "data": {"pong": True, "version": VERSION,
                                 "time": datetime.now().strftime("%Y-%m-%d %H:%M:%S")}}


_status_cache = {"ts": 0.0, "data": None}
_status_lock = asyncio.Lock()
STATUS_TTL = 3.0
PROBE_TIMEOUT = 1.0


async def _probe(name: str, fn):
    """跑一个探测，硬超时 1 秒，返回 (name, {up, ms, error?})。"""
    t0 = time.perf_counter()
    try:
        value = await asyncio.wait_for(fn(), timeout=PROBE_TIMEOUT)
        item = {"up": bool(value)}
        if isinstance(value, str):
            item["loaded"] = value
        return name, item, int((time.perf_counter() - t0) * 1000)
    except asyncio.TimeoutError:
        return name, {"up": False, "error": "超时"}, int(PROBE_TIMEOUT * 1000)
    except Exception as exc:  # noqa: BLE001
        return name, {"up": False, "error": str(exc)[:80]}, int((time.perf_counter() - t0) * 1000)


async def _probe_synapse():
    return await asyncio.to_thread(port_up, 8008)


async def _probe_asr():
    return await asyncio.to_thread(port_up, 9100)


def _heartbeat_age() -> int | None:
    beat_file = LOGDIR / "heartbeat.txt"
    if not beat_file.exists():
        return None
    try:
        txt = beat_file.read_text(encoding="utf-8", errors="replace")
        m = re.search(r"(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)", txt)
        if not m:
            return None
        return int((datetime.now() - datetime.strptime(m.group(1), "%Y-%m-%d %H:%M:%S")).total_seconds())
    except Exception:  # noqa: BLE001
        return None


async def _probe_bot():
    """有心跳文件就以心跳为准（几毫秒）；没有才去扫进程（慢，放到线程里）。"""
    age = await asyncio.to_thread(_heartbeat_age)
    if age is not None:
        return age <= 120
    return await asyncio.to_thread(bot_running)


async def _probe_ollama():
    """端口通不算通，顺手问一下 /api/ps 拿当前加载的模型；拿不到也不影响 up。"""
    if not await asyncio.to_thread(port_up, 11434):
        return False
    try:
        async with httpx.AsyncClient(timeout=0.8) as c:
            r = await c.get(OLLAMA + "/api/ps")
            models = r.json().get("models") or []
            return (models[0].get("name") or True) if models else True
    except Exception:  # noqa: BLE001
        return True


async def compute_status() -> dict:
    t0 = time.perf_counter()
    synapse, bot, asr, ollama = await asyncio.gather(
        _probe("synapse", _probe_synapse),
        _probe("bot", _probe_bot),
        _probe("asr", _probe_asr),
        _probe("ollama", _probe_ollama),
    )
    probes = {row[0]: row[1] for row in (synapse, bot, asr, ollama)}
    for row in (synapse, bot, asr, ollama):
        probes[row[0]]["ms"] = row[2]

    du = shutil.disk_usage("C:\\")
    beat = await asyncio.to_thread(_heartbeat_age)

    cfg = load_cfg()
    active = prov.active(cfg) or {}
    # cpu_percent(None) 立刻返回上一次采样，不阻塞事件循环；第一次调用返回 0
    cpu = psutil.cpu_percent(interval=None)
    if cpu == 0.0:
        cpu = psutil.cpu_percent(interval=0.05)
    data = {
        "synapse": probes["synapse"],
        "bot": {**probes["bot"], "heartbeatAge": beat},
        "asr": probes["asr"],
        "ollama": probes["ollama"],
        "model": {
            "provider": active.get("id") or "",
            "providerName": active.get("name") or "未配置",
            "model": prov.model_of(active) if active else "",
            "kind": provider_kind(active) if active else "",
            "vision": bool(active.get("vision")),
            "enabled": bool(active.get("enabled", True)),
        },
        "mediaProxy": {"up": await asyncio.to_thread(port_up, 8010)},
        "diskFree": "%.1f GB" % (du.free / 1024 ** 3),
        "diskTotal": "%.1f GB" % (du.total / 1024 ** 3),
        "cpu": cpu,
        "mem": psutil.virtual_memory().percent,
        "uptime": str(datetime.now() - datetime.fromtimestamp(psutil.boot_time())).split(".")[0],
        "probe_total_ms": int((time.perf_counter() - t0) * 1000),
    }
    return data


@app.get("/api/status")
async def status(authorization: str | None = Header(None)):
    check_token(authorization)
    if time.time() - _status_cache["ts"] < STATUS_TTL and _status_cache["data"]:
        return ok(_status_cache["data"])
    async with _status_lock:
        # 等锁期间可能别人算完了，再看一眼
        if time.time() - _status_cache["ts"] < STATUS_TTL and _status_cache["data"]:
            return ok(_status_cache["data"])
        data = await compute_status()
        _status_cache.update(ts=time.time(), data=data)
    return ok(data)


@app.get("/api/health")
async def health(authorization: str | None = Header(None)):
    """轻量探活：只校验 token + 回服务器时间，不探测任何服务。"""
    check_token(authorization)
    return ok({
        "server_time": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
        "version": VERSION,
    })


# ---------------------------------------------------------------- 模型
@app.get("/api/models")
async def models(authorization: str | None = Header(None)):
    check_token(authorization)
    async with httpx.AsyncClient(timeout=20) as c:
        r = await c.get(OLLAMA + "/api/tags")
    data = r.json()
    loaded = set()
    try:
        async with httpx.AsyncClient(timeout=5) as c:
            ps = await c.get(OLLAMA + "/api/ps")
            loaded = {m.get("name") for m in (ps.json().get("models") or [])}
    except Exception:  # noqa: BLE001
        pass
    out = []
    for m in data.get("models", []):
        name = m.get("name")
        out.append({
            "name": name,
            "size": m.get("size"),
            "sizeGB": round((m.get("size") or 0) / 1024 ** 3, 2),
            "params": (m.get("details") or {}).get("parameter_size"),
            "quant": (m.get("details") or {}).get("quantization_level"),
            "loaded": name in loaded,
            "modified": m.get("modified_at"),
        })
    out.sort(key=lambda x: -(x["size"] or 0))
    return ok(out)


@app.post("/api/models/pull")
async def pull(body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    name = (body or {}).get("model")
    if not name:
        raise HTTPException(400, "缺少 model")
    if PULL_LOCK.locked():
        raise HTTPException(429, "已经有一个模型在下载了，等它下完")

    async def gen():
        async with PULL_LOCK:
            try:
                async with httpx.AsyncClient(timeout=httpx.Timeout(None, connect=30)) as c:
                    async with c.stream("POST", OLLAMA + "/api/pull",
                                        json={"model": name, "stream": True}) as r:
                        async for line in r.aiter_lines():
                            if line.strip():
                                yield "data: %s\n\n" % line.strip()
            except Exception as exc:  # noqa: BLE001
                log("pull 失败 %r" % (exc,))
                yield "data: %s\n\n" % json.dumps({"error": str(exc)}, ensure_ascii=False)
            yield "data: {\"status\":\"done\"}\n\n"

    log("pull 模型 %s" % name)
    return StreamingResponse(gen(), media_type="text/event-stream",
                             headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})


@app.delete("/api/models/{name:path}")
async def delete_model(name: str, authorization: str | None = Header(None)):
    check_token(authorization)
    async with httpx.AsyncClient(timeout=40) as c:
        r = await c.request("DELETE", OLLAMA + "/api/delete", json={"model": name})
    if r.status_code != 200:
        raise HTTPException(400, "删除失败：%s" % r.text[:200])
    log("删除模型 %s" % name)
    return ok({"deleted": name})


# ---------------------------------------------------------------- 供应商
def provider_kind(p: dict) -> str:
    url = (p or {}).get("base_url") or ""
    return "本机" if ("127.0.0.1" in url or "localhost" in url or "192.168." in url) else "云端"


def provider_view(p: dict, active_id: str) -> dict:
    """对外视图：key 只给前 6 后 4，任何时候都不返回完整 key。"""
    key = p.get("api_key") or ""
    return {
        "id": p.get("id"),
        "name": p.get("name") or p.get("id"),
        "baseUrl": p.get("base_url") or "",
        "kind": provider_kind(p),
        "models": list(p.get("models") or []),
        "activeModel": prov.model_of(p),
        "vision": bool(p.get("vision")),
        "visionModel": p.get("vision_model") or "",
        "enabled": bool(p.get("enabled", True)),
        "hasKey": bool(key),
        "keyMasked": prov.mask_key(key) if key else "",
        "active": p.get("id") == active_id,
    }


def load_cfg() -> dict:
    cfg = prov.load()
    if not isinstance(cfg.get("providers"), list):
        cfg["providers"] = []
    return cfg


def save_cfg(cfg: dict) -> None:
    prov.save(cfg)


def norm_base_url(url: str) -> str:
    """结尾去掉 /，并把误填的 /chat/completions 砍掉。"""
    u = (url or "").strip().rstrip("/")
    for tail in ("/chat/completions", "/models"):
        if u.endswith(tail):
            u = u[: -len(tail)]
    return u


def slugify(name: str) -> str:
    s = (name or "").strip().lower()
    s = re.sub(r"[^a-z0-9]+", "-", s).strip("-")
    return s[:24] or "provider"


def provider_conflict(cfg: dict, pid: str) -> dict:
    p = prov.find(cfg, pid)
    if p is None:
        raise HTTPException(404, "没有这个供应商：%s" % pid)
    return p


@app.get("/api/providers")
async def list_providers(authorization: str | None = Header(None)):
    check_token(authorization)
    cfg = load_cfg()
    active_id = cfg.get("active_provider") or ""
    active = prov.active(cfg) or {}
    return ok({
        "active": active_id,
        "activeName": active.get("name") or "",
        "activeModel": prov.model_of(active) if active else "",
        "file": str(prov.PROVIDERS_FILE),
        "providers": [provider_view(p, active_id) for p in cfg.get("providers") or []],
    })


@app.post("/api/providers")
async def add_provider(body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    body = body or {}
    name = (body.get("name") or "").strip()
    url = norm_base_url(body.get("baseUrl") or body.get("base_url") or "")
    if not name:
        raise HTTPException(400, "缺少 name")
    if not url.startswith(("http://", "https://")):
        raise HTTPException(400, "接口地址要以 http:// 或 https:// 开头")
    if not (url.endswith("/v1") or url.endswith("/v4") or "/compatible-mode" in url
            or url.endswith("/paas/v4")):
        # 不硬拦，只提示：很多兼容地址本来就以 /v1 结尾
        log("提示：供应商 %s 的地址 %s 不是常见的 /v1 结尾" % (name, url))

    cfg = load_cfg()
    pid = (body.get("id") or "").strip() or slugify(name)
    if prov.find(cfg, pid) is not None:
        base, n = pid, 2
        while prov.find(cfg, "%s-%d" % (base, n)) is not None:
            n += 1
        pid = "%s-%d" % (base, n)

    models = [str(m).strip() for m in (body.get("models") or []) if str(m).strip()]
    p = {
        "id": pid,
        "name": name,
        "base_url": url,
        "api_key": (body.get("apiKey") or body.get("api_key") or "").strip(),
        "models": models,
        "active_model": (body.get("activeModel") or body.get("active_model") or
                         (models[0] if models else "")),
        # 没勾「支持看图」就一定是 false；没传的话按已知模型表猜（默认 false）
        "vision": bool(body.get("vision")) if body.get("vision") is not None
                  else prov.default_vision((body.get("activeModel") or body.get("active_model")
                                            or (models[0] if models else ""))),
        "vision_model": (body.get("visionModel") or body.get("vision_model") or "").strip(),
        "enabled": bool(body.get("enabled", True)),
    }
    cfg["providers"].append(p)
    if not cfg.get("active_provider"):
        cfg["active_provider"] = pid
    save_cfg(cfg)
    log("新增供应商 %s（%s，%s）" % (pid, name, url))
    return ok(provider_view(p, cfg.get("active_provider") or ""))


@app.patch("/api/providers/{pid}")
async def edit_provider(pid: str, body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    body = body or {}
    cfg = load_cfg()
    p = provider_conflict(cfg, pid)

    if body.get("name"):
        p["name"] = str(body["name"]).strip()
    url = body.get("baseUrl") or body.get("base_url")
    if url:
        u = norm_base_url(str(url))
        if not u.startswith(("http://", "https://")):
            raise HTTPException(400, "接口地址要以 http:// 或 https:// 开头")
        p["base_url"] = u
    # 空 key 表示「不变」；显式 null/"" 也一样，只有非空才覆盖
    key = body.get("apiKey") or body.get("api_key")
    if key:
        p["api_key"] = str(key).strip()
    if body.get("models") is not None:
        p["models"] = [str(m).strip() for m in body["models"] if str(m).strip()]
    am = body.get("activeModel") or body.get("active_model")
    if am:
        p["active_model"] = str(am).strip()
    if body.get("vision") is not None:
        p["vision"] = bool(body["vision"])
    if body.get("visionModel") is not None or body.get("vision_model") is not None:
        p["vision_model"] = str(body.get("visionModel") or body.get("vision_model") or "").strip()
    if body.get("enabled") is not None:
        p["enabled"] = bool(body["enabled"])
    # 上下文长度：0 或空表示「按接口/内置表自动判断」
    if body.get("ctxOverride") is not None or body.get("ctx_override") is not None:
        raw = body.get("ctxOverride") if body.get("ctxOverride") is not None else body.get("ctx_override")
        try:
            value = int(raw or 0)
        except (TypeError, ValueError):
            raise HTTPException(400, "上下文长度要填数字（token 数）")
        if value < 0:
            raise HTTPException(400, "上下文长度不能是负数")
        p["ctx_override"] = value or None
    if body.get("balanceAdapter") is not None or body.get("balance_adapter") is not None:
        raw = body.get("balanceAdapter") if body.get("balanceAdapter") is not None else body.get("balance_adapter")
        p["balance_adapter"] = str(raw or "").strip() or None

    save_cfg(cfg)
    log("修改供应商 %s" % pid)
    return ok(provider_view(p, cfg.get("active_provider") or ""))



@app.get("/api/providers/{pid}/meta")
async def provider_meta(pid: str, refresh: int = 0, authorization: str | None = Header(None)):
    """上下文长度 + 余额。两条路各自独立，谁挂了都不影响另一个。"""
    check_token(authorization)
    cfg = load_cfg()
    p = provider_conflict(cfg, pid)
    try:
        data = await provider_meta_mod.meta(p, force=bool(refresh))
    except Exception as exc:  # noqa: BLE001
        log("查供应商 %s 的上下文/余额失败：%s" % (pid, exc))
        raise HTTPException(400, "查上下文/余额失败：%s" % exc) from exc
    return ok(data)


@app.delete("/api/providers/{pid}")
async def delete_provider(pid: str, authorization: str | None = Header(None)):
    check_token(authorization)
    cfg = load_cfg()
    provider_conflict(cfg, pid)
    if pid == (cfg.get("active_provider") or ""):
        raise HTTPException(400, "这是当前在用的供应商，先把大肥鱼切到别的再删")
    if len(cfg.get("providers") or []) <= 1:
        raise HTTPException(400, "至少要留一个供应商")
    cfg["providers"] = [x for x in cfg["providers"] if x.get("id") != pid]
    save_cfg(cfg)
    log("删除供应商 %s" % pid)
    return ok({"deleted": pid})


@app.post("/api/providers/{pid}/test")
async def test_provider(pid: str, authorization: str | None = Header(None)):
    check_token(authorization)
    cfg = load_cfg()
    p = provider_conflict(cfg, pid)
    try:
        info = await prov.test(p)
    except prov.ProviderError as exc:
        log("供应商 %s 测试失败：%s" % (pid, exc))
        # 供应商自己的 401/429 不是控制台 Token 的问题，统一用 400 回，
        # 具体状态码和对方原话都在 message 里，App 才不会再误报“Token 无效”。
        raise HTTPException(400, str(exc)) from exc
    log("供应商 %s 测试成功：%s ms" % (pid, info.get("latency_ms")))
    return ok(info)


@app.get("/api/providers/{pid}/models")
async def provider_models(pid: str, authorization: str | None = Header(None)):
    check_token(authorization)
    cfg = load_cfg()
    p = provider_conflict(cfg, pid)
    names = await prov.list_models(p)
    if names:
        # 拉到了就顺手记进配置，机器人那边也能直接用
        p["models"] = names
        if not prov.model_of(p):
            p["active_model"] = names[0]
        save_cfg(cfg)
    return ok({"models": names, "source": "remote" if names else "none"})


@app.post("/api/bot/provider")
async def set_bot_provider(body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    body = body or {}
    pid = (body.get("provider") or "").strip()
    if not pid:
        raise HTTPException(400, "缺少 provider")
    cfg = load_cfg()
    p = provider_conflict(cfg, pid)
    if not p.get("enabled", True):
        raise HTTPException(400, "供应商 %s 已停用，先启用再切" % pid)

    model = (body.get("model") or prov.model_of(p) or "").strip()
    if not model:
        raise HTTPException(400, "这个供应商还没有模型，先选一个或拉一下列表")

    # 切换 = 只改配置，不重启：机器人每条消息都重读 providers.json，
    # 下一条消息就用新模型/新供应商。整个请求应该在 100ms 以内。
    cfg["active_provider"] = pid
    p["active_model"] = model
    prov.normalize_provider(p)
    save_cfg(cfg)

    # settings.json 的 model 会热覆盖 env。机器人已经不看它了，但留着两边一致，别的地方好排查。
    edit_env_line(BOT_ENV, bot_model_key(), model)
    settings = {}
    if BOT_SETTINGS.exists():
        try:
            settings = json.loads(BOT_SETTINGS.read_text(encoding="utf-8"))
        except Exception:  # noqa: BLE001
            settings = {}
    settings["model"] = model
    tmp = str(BOT_SETTINGS) + ".tmp"
    Path(tmp).write_text(json.dumps(settings, ensure_ascii=False, indent=2), encoding="utf-8")
    os.replace(tmp, BOT_SETTINGS)

    log("切供应商 -> %s / %s（不重启，下一条消息生效）" % (pid, model))
    return ok({"provider": pid, "name": p.get("name"), "model": model,
               "vision": bool(p.get("vision")), "restarted": False})


# ---------------------------------------------------------------- 大肥鱼
def bot_model_key() -> str:
    env = env_of(BOT_ENV)
    for k in ("DEFAULT_MODEL", "BOT_MODEL", "OLLAMA_MODEL"):
        if k in env:
            return k
    return "DEFAULT_MODEL"


@app.get("/api/bot")
async def bot_info(authorization: str | None = Header(None)):
    check_token(authorization)
    env = env_of(BOT_ENV)
    settings = {}
    if BOT_SETTINGS.exists():
        try:
            settings = json.loads(BOT_SETTINGS.read_text(encoding="utf-8"))
        except Exception:  # noqa: BLE001
            settings = {}
    key = bot_model_key()
    cfg = load_cfg()
    active = prov.active(cfg) or {}
    state = prov.vision_state(cfg)
    chat_p = prov.find(cfg, state["chat"]["provider"]) or active
    vis_p = prov.find(cfg, state["vision"]["provider"])
    ctx = None
    try:
        ctx = provider_meta_mod.CONTEXT_TABLE.get(state["chat"]["model"]) or None
    except Exception:  # noqa: BLE001
        ctx = None
    reachable = False
    if vis_p is not None and state["vision"]["model"]:
        if provider_kind(vis_p) == "本机":
            try:
                async with httpx.AsyncClient(timeout=5) as c:
                    tags = (await c.get(OLLAMA + "/api/tags")).json()
                reachable = any(m.get("name") == state["vision"]["model"] for m in tags.get("models", []))
            except Exception:  # noqa: BLE001
                reachable = False
        else:
            reachable = bool(vis_p.get("base_url"))
    state["chat"].update({
        "providerName": (chat_p or {}).get("name") or "未配置",
        "kind": provider_kind(chat_p) if chat_p else "",
        "contextWindow": ctx,
    })
    state["vision"].update({
        "providerName": (vis_p or {}).get("name") or "",
        "kind": provider_kind(vis_p) if vis_p else "",
        "reachable": reachable,
    })
    return ok({
        "model": settings.get("model") or env.get(key, prov.model_of(active) or "未知"),
        "chat": state["chat"],
        "vision": state["vision"],
        "mode": state["mode"],
        "provider": active.get("id") or "",
        "providerName": active.get("name") or "未配置",
        "providerKind": provider_kind(active) if active else "",
        "visionCapable": bool(active.get("vision")),
        "persona": env.get("BOT_DISPLAY_NAME") or "大肥鱼",
        "personaFile": str(BASE / "bot" / "feiyu_persona.py"),
        "running": bot_running(),
        "modelKey": key,
        "temperature": settings.get("temperature"),
        "voice_prob": settings.get("voice_prob"),
        "sticker_prob": settings.get("sticker_prob"),
        "envKeys": [k for k in env if "MODEL" in k.upper()],
        "settingsFile": str(BOT_SETTINGS),
    })


@app.post("/api/bot/model")
async def set_bot_model(body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    model = (body or {}).get("model")
    if not model:
        raise HTTPException(400, "缺少 model")
    role = ((body or {}).get("role") or "chat").strip()
    if role not in ("chat", "vision"):
        raise HTTPException(400, "role 只能是 chat 或 vision")

    cfg = load_cfg()
    pid = ((body or {}).get("provider") or cfg.get("active_provider") or "").strip()
    if not pid:
        raise HTTPException(400, "没有可切换的供应商：先加一个")
    p = provider_conflict(cfg, pid)
    if not p.get("enabled", True):
        raise HTTPException(400, "供应商 %s 已停用，先启用再切" % pid)
    prov.normalize_provider(p)

    # 本机的模型必须先下好；云端只要求它在列表里（列表空就信任用户填的）
    if provider_kind(p) == "本机":
        async with httpx.AsyncClient(timeout=20) as c:
            tags = (await c.get(OLLAMA + "/api/tags")).json()
        names = [m.get("name") for m in tags.get("models", [])]
        if model not in names:
            raise HTTPException(400, "模型 %s 还没下载（本机有：%s）" % (model, "、".join(names[:8])))
    elif p.get("models") and model not in p["models"]:
        raise HTTPException(400, "%s 没有模型 %s（它有：%s）" % (p.get("name") or pid, model, "、".join(p["models"][:8])))

    roles = cfg.get("roles")
    if not isinstance(roles, dict):
        roles = prov.default_roles(cfg)
    roles[role] = {"provider": pid, "model": model}
    if role == "vision":
        roles["vision"]["enabled"] = True
    else:
        cfg["active_provider"] = pid
        p["active_model"] = model
    cfg["roles"] = roles
    save_cfg(cfg)
    if role == "vision":
        log("切看图模型 -> %s / %s（不重启，下一条消息生效）" % (pid, model))
        return ok({"role": "vision", "provider": pid, "name": p.get("name"),
                   "model": model, "enabled": True, "restarted": False})

    key = bot_model_key()
    edit_env_line(BOT_ENV, key, model)
    # settings.json 里的 model 会热覆盖 env，两边一起改才一致
    settings = {}
    if BOT_SETTINGS.exists():
        try:
            settings = json.loads(BOT_SETTINGS.read_text(encoding="utf-8"))
        except Exception:  # noqa: BLE001
            settings = {}
    settings["model"] = model
    tmp = str(BOT_SETTINGS) + ".tmp"
    Path(tmp).write_text(json.dumps(settings, ensure_ascii=False, indent=2), encoding="utf-8")
    os.replace(tmp, BOT_SETTINGS)

    log("切模型 -> %s / %s（不重启，下一条消息生效）" % (pid, model))
    return ok({"provider": pid, "name": p.get("name"), "model": model,
               "vision": bool(p.get("vision")), "key": key, "restarted": False})


@app.post("/api/bot/vision")
async def set_bot_vision(body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    enabled = (body or {}).get("enabled")
    if enabled is None:
        raise HTTPException(400, "缺少 enabled")
    cfg = load_cfg()
    roles = cfg.get("roles")
    if not isinstance(roles, dict):
        roles = prov.default_roles(cfg)
    vision = roles.get("vision") if isinstance(roles.get("vision"), dict) else {}
    vision["enabled"] = bool(enabled)
    vision.setdefault("provider", "")
    vision.setdefault("model", "")
    roles["vision"] = vision
    cfg["roles"] = roles
    save_cfg(cfg)
    log("看图模型开关 -> %s（不重启）" % ("开" if enabled else "关"))
    return ok({"enabled": bool(enabled)})


_VISION_TEST_PNG = None


def _vision_test_png() -> bytes:
    """内置测试图：白底 + 红圆 + 蓝方块，纯 stdlib 生成，不落盘。"""
    global _VISION_TEST_PNG
    if _VISION_TEST_PNG is not None:
        return _VISION_TEST_PNG
    import struct as _struct
    import zlib as _zlib

    w = h = 240
    px = [[(255, 255, 255) for _ in range(w)] for _ in range(h)]
    cx, cy, r2 = 90, 90, 50 * 50
    for y in range(h):
        for x in range(w):
            if (x - cx) ** 2 + (y - cy) ** 2 <= r2:
                px[y][x] = (220, 40, 40)
    for y in range(130, 210):
        for x in range(140, 220):
            px[y][x] = (40, 80, 220)
    raw = b"".join(b"\x00" + bytes(v for p in row for v in p) for row in px)

    def chunk(t, d):
        return _struct.pack(">I", len(d)) + t + d + _struct.pack(">I", _zlib.crc32(t + d) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", _struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", _zlib.compress(raw, 9))
    png += chunk(b"IEND", b"")
    _VISION_TEST_PNG = png
    return png


@app.post("/api/bot/vision/test")
async def test_bot_vision(authorization: str | None = Header(None)):
    check_token(authorization)
    cfg = load_cfg()
    state = prov.vision_state(cfg)
    vis_p = prov.find(cfg, state["vision"]["provider"])
    model = state["vision"]["model"]
    if vis_p is None or not model:
        raise HTTPException(400, "还没配看图模型：先在「看图模型」里选一个")
    image = _vision_test_png()
    b64 = __import__("base64").b64encode(image).decode()
    messages = [{
        "role": "user",
        "content": [
            {"type": "text", "text": "只描述你在图里直接看到的东西，一句话，不超过 30 个字。看不清就说「看不清」。"},
            {"type": "image_url", "image_url": {"url": "data:image/png;base64," + b64}},
        ],
    }]
    started = time.time()
    try:
        text = await prov.chat_once(vis_p, messages, model=model, timeout=30)
    except prov.ProviderError as exc:
        raise HTTPException(400, str(exc)) from exc
    ms = int((time.time() - started) * 1000)
    log("测试看图 -> %s / %s：%d ms" % (vis_p.get("id"), model, ms))
    return ok({"description": (text or "").strip(), "ms": ms, "provider": vis_p.get("id"), "model": model})


@app.post("/api/bot/restart")
async def api_restart_bot(authorization: str | None = Header(None)):
    check_token(authorization)
    res = await restart_bot()
    log("手动重启 bot -> %s" % res)
    return ok(res)


# ---------------------------------------------------------------- Matrix 用户
# ---------- 大肥鱼性格（人设） ----------
# 人设正文唯一来源：C:\matrix-ai\persona.md（UTF-8 无 BOM）。
# 机器人每次请求都读这个文件，所以这里改完下一条消息就生效，不用重启。
PERSONA_FILE = BASE / "persona.md"
PERSONA_MAX_CHARS = 20000
PERSONA_KEEP_BACKUPS = 20


def persona_default_text() -> str:
    """内置默认人设（从 feiyu_persona.FALLBACK_PERSONA 拿，保证和机器人兜底一致）。"""
    try:
        import feiyu_persona  # noqa: WPS433  (运行时导入，避免影响启动)
        return feiyu_persona.FALLBACK_PERSONA
    except Exception as exc:  # pragma: no cover
        log("读内置人设失败：%s" % exc)
        return ""


def read_persona() -> str:
    with open(PERSONA_FILE, "r", encoding="utf-8") as f:
        return f.read()


def write_persona(text: str) -> None:
    """原子写：先写 .tmp 再 os.replace，显式 utf-8。"""
    PERSONA_FILE.parent.mkdir(parents=True, exist_ok=True)
    tmp = PERSONA_FILE.with_suffix(PERSONA_FILE.suffix + ".tmp")
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    os.replace(tmp, PERSONA_FILE)


def persona_backup_suffix() -> str:
    return datetime.now().strftime("%Y%m%d-%H%M%S")


def backup_persona() -> str:
    """保存前先备份一份，保留最近 20 份。"""
    if not PERSONA_FILE.exists():
        return ""
    name = "%s.bak-%s" % (PERSONA_FILE.name, persona_backup_suffix())
    target = PERSONA_FILE.parent / name
    i = 2
    while target.exists():
        target = PERSONA_FILE.parent / ("%s-%d" % (name, i))
        i += 1
    shutil.copy2(PERSONA_FILE, target)
    prune_persona_backups()
    return target.name


def prune_persona_backups() -> None:
    files = sorted(
        PERSONA_FILE.parent.glob(PERSONA_FILE.name + ".bak-*"),
        key=lambda p: p.stat().st_mtime,
        reverse=True,
    )
    for old in files[PERSONA_KEEP_BACKUPS:]:
        try:
            old.unlink()
        except OSError as exc:
            log("删旧人设备份失败 %s：%s" % (old.name, exc))


def persona_payload() -> dict:
    exists = PERSONA_FILE.exists()
    text = read_persona() if exists else persona_default_text()
    default = persona_default_text()
    mtime = PERSONA_FILE.stat().st_mtime if exists else 0
    return {
        "content": text,
        "length": len(text.strip()),
        "updated_at": datetime.fromtimestamp(mtime).strftime("%Y-%m-%d %H:%M:%S") if mtime else "",
        "path": str(PERSONA_FILE),
        "is_default": (not exists) or (text.strip() == default.strip()),
    }


@app.get("/api/persona")
async def get_persona(authorization: str | None = Header(None)):
    check_token(authorization)
    try:
        return ok(persona_payload())
    except Exception as exc:
        log("读人设失败：%s" % exc)
        raise HTTPException(500, "读人设失败：%s" % exc) from exc


@app.put("/api/persona")
async def put_persona(body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    content = body.get("content")
    if not isinstance(content, str):
        raise HTTPException(400, "content 必须是字符串")
    text = content.strip()
    if not text:
        raise HTTPException(400, "人设不能为空")
    if len(text) > PERSONA_MAX_CHARS:
        raise HTTPException(400, "超过 %d 字上限（现在 %d 字）" % (PERSONA_MAX_CHARS, len(text)))
    try:
        backup = backup_persona()
        write_persona(text)
    except Exception as exc:
        log("保存人设失败：%s" % exc)
        raise HTTPException(500, "保存失败：%s" % exc) from exc
    log("人设已保存：%d 字，备份 %s" % (len(text), backup or "（首次）"))
    data = persona_payload()
    data["backup"] = backup
    return ok(data)


@app.get("/api/persona/backups")
async def persona_backups(authorization: str | None = Header(None)):
    check_token(authorization)
    items = []
    for p in sorted(
        PERSONA_FILE.parent.glob(PERSONA_FILE.name + ".bak-*"),
        key=lambda x: x.stat().st_mtime,
        reverse=True,
    ):
        st = p.stat()
        items.append(
            {
                "name": p.name,
                "size": st.st_size,
                "updated_at": datetime.fromtimestamp(st.st_mtime).strftime("%Y-%m-%d %H:%M:%S"),
            }
        )
    return ok({"items": items})


@app.post("/api/persona/restore")
async def restore_persona(body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    name = str(body.get("name") or "")
    if not name.startswith(PERSONA_FILE.name + ".bak-"):
        raise HTTPException(400, "备份文件名不对")
    source = PERSONA_FILE.parent / name
    if not source.exists():
        raise HTTPException(404, "找不到这份备份：%s" % name)
    try:
        content = source.read_text(encoding="utf-8").strip()
        if not content:
            raise HTTPException(400, "这份备份是空的")
        backup_persona()
        write_persona(content)
    except HTTPException:
        raise
    except Exception as exc:
        log("恢复人设失败：%s" % exc)
        raise HTTPException(500, "恢复失败：%s" % exc) from exc
    log("人设已恢复到备份 %s" % name)
    data = persona_payload()
    data["restored_from"] = name
    return ok(data)


@app.post("/api/persona/reset")
async def reset_persona(authorization: str | None = Header(None)):
    check_token(authorization)
    default = persona_default_text()
    if not default.strip():
        raise HTTPException(500, "拿不到内置默认人设")
    try:
        backup = backup_persona()
        write_persona(default)
    except Exception as exc:
        log("恢复默认人设失败：%s" % exc)
        raise HTTPException(500, "恢复失败：%s" % exc) from exc
    log("人设已恢复默认，备份 %s" % (backup or "（首次）"))
    data = persona_payload()
    data["backup"] = backup
    return ok(data)



# ---------- 对话规则：谁能和它说话、聊什么 ----------

import access as access_rules  # noqa: E402  和机器人共用同一份读写逻辑

DIRECTORY_TTL = 300.0
_directory_cache = {"ts": 0.0, "data": None}


def bot_user_id() -> str:
    return env_of(BOT_ENV).get("USER_ID") or ("@ai:" + (root_env("SERVER_NAME") or "127.0.0.1"))


async def _admin_json(path: str, params: dict | None = None):
    async with httpx.AsyncClient(timeout=20) as c:
        r = await c.get(SYNAPSE + path, params=params or {}, headers=admin_headers())
    if r.status_code != 200:
        raise HTTPException(400, "查询 Synapse 失败：%s" % r.text[:200])
    return r.json()


async def build_directory(force: bool = False) -> list:
    """全服务器用户（带显示名）；按 5 分钟缓存，别每次刷新都打一遍。"""
    now = time.time()
    if not force and _directory_cache["data"] is not None and now - _directory_cache["ts"] < DIRECTORY_TTL:
        return _directory_cache["data"]

    users = []
    start = 0
    while True:
        page = await _admin_json("/_synapse/admin/v2/users",
                                 {"from": start, "limit": 100, "guests": "false"})
        batch = page.get("users") or []
        users.extend(batch)
        start += len(batch)
        if not batch or start >= int(page.get("total") or 0) or start >= 500:
            break

    bot_id = bot_user_id()
    out = []
    for u in users:
        uid = u.get("name") or ""
        if not uid or u.get("deactivated"):
            continue
        localpart = uid.split(":")[0].lstrip("@")
        display = (u.get("displayname") or "").strip() or localpart
        rooms = 0
        try:
            enc = uid.replace("%", "%25").replace("/", "%2F")
            data = await _admin_json("/_synapse/admin/v1/users/%s/joined_rooms" % enc)
            rooms = len(data.get("joined_rooms") or [])
        except Exception:
            rooms = 0
        out.append({
            "user_id": uid,
            "display_name": display,
            "avatar_url": u.get("avatar_url") or "",
            "room_count": rooms,
            "is_self": uid == access_rules.OWNER_USER,
            "is_bot": uid == bot_id,
        })
    out.sort(key=lambda x: (not x["is_self"], x["display_name"].lower()))
    _directory_cache["ts"] = now
    _directory_cache["data"] = out
    return out


async def _require_known(uid: str, directory: list) -> dict:
    for item in directory:
        if item["user_id"] == uid:
            return item
    raise HTTPException(400, "没有这个用户：%s" % uid)


def _access_payload(directory: list) -> dict:
    cfg = access_rules.load()
    names = {u["user_id"]: u["display_name"] for u in directory}
    per_user = []
    for rule in cfg["per_user"]:
        item = dict(rule)
        item["display_name"] = names.get(rule["user_id"]) or rule.get("display_name") or rule["user_id"].split(":")[0].lstrip("@")
        per_user.append(item)
    return {
        "global": cfg["global"],
        "per_user": per_user,
        "owner": access_rules.OWNER_USER,
        "summary": access_rules.summary(),
        "modeLabels": access_rules.MODE_LABELS,
    }


@app.get("/api/directory/users")
async def directory_users(authorization: str | None = Header(None), refresh: int = 0):
    check_token(authorization)
    data = await build_directory(force=bool(refresh))
    return ok({"users": data, "total": len(data)})


@app.get("/api/access")
async def get_access(authorization: str | None = Header(None)):
    check_token(authorization)
    directory = await build_directory()
    return ok(_access_payload(directory))


@app.put("/api/access/global")
async def set_access_global(body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    body = body or {}
    directory = await build_directory()
    cfg = access_rules.load()
    mode = (body.get("mode") or cfg["global"]["mode"]).strip()
    if mode not in access_rules.MODES:
        raise HTTPException(400, "模式只能是 everyone / whitelist / blacklist")
    if "whitelist" in body:
        for uid in body.get("whitelist") or []:
            await _require_known(str(uid), directory)
        cfg["global"]["whitelist"] = list(body.get("whitelist") or [])
    if "blacklist" in body:
        for uid in body.get("blacklist") or []:
            await _require_known(str(uid), directory)
        cfg["global"]["blacklist"] = list(body.get("blacklist") or [])
    cfg["global"]["mode"] = mode
    saved = access_rules.save(cfg)
    log("对话规则：模式 %s，白名单 %d，黑名单 %d（%s）" % (
        mode, len(saved["global"]["whitelist"]), len(saved["global"]["blacklist"]), access_rules.ACCESS_FILE))
    return ok(_access_payload(directory))


@app.put("/api/access/user/{user_id:path}")
async def set_access_user(user_id: str, body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    body = body or {}
    directory = await build_directory()
    known = await _require_known(user_id, directory)
    cfg = access_rules.load()
    rule = access_rules.find_user(cfg, user_id)
    if rule is None:
        rule = access_rules.default_rule(user_id)
        cfg["per_user"].append(rule)
    for key in ("enabled", "proactive", "voice", "stickers"):
        if key in body:
            rule[key] = bool(body[key])
    for key in ("topics", "blocked_topics"):
        if key in body:
            rule[key] = [str(x).strip() for x in (body.get(key) or []) if str(x).strip()]
    if "extra_prompt" in body:
        rule["extra_prompt"] = str(body.get("extra_prompt") or "").strip()
    rule["display_name"] = known["display_name"]
    if user_id == access_rules.OWNER_USER and not rule["enabled"]:
        raise HTTPException(400, "房主不能被禁止")
    access_rules.save(cfg)
    log("对话规则：更新 %s（enabled=%s topics=%s）" % (user_id, rule["enabled"], rule["topics"]))
    return ok(_access_payload(directory))


@app.delete("/api/access/user/{user_id:path}")
async def delete_access_user(user_id: str, authorization: str | None = Header(None)):
    check_token(authorization)
    directory = await build_directory()
    if user_id == access_rules.OWNER_USER:
        raise HTTPException(400, "房主的规则不能删")
    cfg = access_rules.load()
    before = len(cfg["per_user"])
    cfg["per_user"] = [r for r in cfg["per_user"] if r["user_id"] != user_id]
    if len(cfg["per_user"]) == before:
        raise HTTPException(404, "这个人没有单独规则：%s" % user_id)
    access_rules.save(cfg)
    log("对话规则：删除 %s 的规则" % user_id)
    return ok(_access_payload(directory))

@app.get("/api/users")
async def users(authorization: str | None = Header(None), from_: int = 0, limit: int = 50):
    check_token(authorization)
    async with httpx.AsyncClient(timeout=25) as c:
        r = await c.get(SYNAPSE + "/_synapse/admin/v2/users",
                        params={"from": from_, "limit": limit, "guests": "false"},
                        headers=admin_headers())
    if r.status_code != 200:
        raise HTTPException(400, "查询失败：%s" % r.text[:300])
    d = r.json()
    return ok({
        "total": d.get("total"),
        "next": d.get("next_token"),
        "users": [{
            "user_id": u.get("name"),
            "displayname": u.get("displayname") or "",
            "admin": bool(u.get("admin")),
            "deactivated": bool(u.get("deactivated")),
            "avatar": u.get("avatar_url") or "",
            "created": u.get("creation_ts"),
        } for u in d.get("users", [])],
    })


@app.post("/api/users")
async def create_user(body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    body = body or {}
    name = (body.get("username") or "").strip()
    pwd = body.get("password") or ""
    if not name or not pwd:
        raise HTTPException(400, "缺少用户名或密码")
    if not re.match(r"^[a-z0-9._=\-/]+$", name):
        raise HTTPException(400, "用户名只能用 a-z 0-9 . _ - = /")
    server = root_env("SERVER_NAME") or "qmypc.tail7337aa.ts.net"
    uid = body.get("user_id") or "@%s:%s" % (name, server)
    async with httpx.AsyncClient(timeout=25) as c:
        r = await c.put(SYNAPSE + "/_synapse/admin/v2/users/" + uid,
                        json={"password": pwd, "displayname": body.get("displayname", name)},
                        headers=admin_headers())
    if r.status_code not in (200, 201):
        raise HTTPException(400, "建号失败：%s" % r.text[:300])
    log("建号 %s" % uid)
    return ok({"user_id": uid})


@app.post("/api/users/{user_id}/password")
async def set_password(user_id: str, body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    pwd = (body or {}).get("password") or ""
    if not pwd:
        raise HTTPException(400, "缺少 password")
    async with httpx.AsyncClient(timeout=25) as c:
        r = await c.put(SYNAPSE + "/_synapse/admin/v2/users/" + user_id,
                        json={"password": pwd}, headers=admin_headers())
    if r.status_code != 200:
        raise HTTPException(400, "改密码失败：%s" % r.text[:300])
    log("改密码 %s" % user_id)
    return ok({"user_id": user_id})


@app.post("/api/users/{user_id}/deactivate")
async def deactivate(user_id: str, authorization: str | None = Header(None)):
    check_token(authorization)
    async with httpx.AsyncClient(timeout=40) as c:
        r = await c.post(SYNAPSE + "/_synapse/admin/v1/deactivate/" + user_id,
                         json={"erase": False}, headers=admin_headers())
    if r.status_code != 200:
        raise HTTPException(400, "停用失败：%s" % r.text[:300])
    log("停用 %s" % user_id)
    return ok({"user_id": user_id})


# ---------------------------------------------------------------- 注册窗口
def reg_state() -> dict:
    txt = HS_YAML.read_text(encoding="utf-8", errors="replace")
    out = {"open": False, "withoutVerification": False}
    for line in txt.splitlines():
        s = line.strip()
        if s.startswith("enable_registration:"):
            out["open"] = s.split(":", 1)[1].strip().lower() == "true"
        elif s.startswith("enable_registration_without_verification:"):
            out["withoutVerification"] = s.split(":", 1)[1].strip().lower() == "true"
    return out


@app.get("/api/register-window")
async def get_window(authorization: str | None = Header(None)):
    check_token(authorization)
    d = reg_state()
    d["synapseUp"] = port_up(8008)
    return ok(d)


@app.post("/api/register-window")
async def set_window(body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    want = bool((body or {}).get("open"))
    txt = HS_YAML.read_text(encoding="utf-8", errors="replace")
    lines, done = [], False
    for line in txt.splitlines():
        s = line.strip()
        if s.startswith("enable_registration:"):
            lines.append("enable_registration: %s" % ("true" if want else "false"))
            done = True
        elif s.startswith("enable_registration_without_verification:"):
            lines.append("enable_registration_without_verification: %s" % ("true" if want else "false"))
        else:
            lines.append(line)
    if not done:
        raise HTTPException(400, "homeserver.yaml 里没找到 enable_registration")

    shutil.copy(HS_YAML, str(HS_YAML) + ".bak")
    tmp = str(HS_YAML) + ".tmp"
    Path(tmp).write_text("\n".join(lines) + "\n", encoding="utf-8")
    os.replace(tmp, HS_YAML)
    log("注册窗口 -> %s，重启 synapse" % want)

    up = await restart_synapse()
    d = reg_state()
    d["synapseUp"] = up
    return ok(d)



# ---------------------------------------------------------------- 管理：账号与群聊
import admin_ops
import provider_meta as provider_meta_mod  # noqa: E402  Synapse 管理操作都收在那一个文件里


def _admin_error(exc):
    status = getattr(exc, "status", 400)
    if status < 400 or status > 499:
        status = 400
    return HTTPException(status, str(exc))


@app.get("/api/admin/health")
async def admin_health(authorization: str | None = Header(None)):
    check_token(authorization)
    try:
        data = await admin_ops._get("/_synapse/admin/v1/server_version")
        return ok({"available": True, "synapse": data.get("server_version") or ""})
    except admin_ops.AdminError as exc:
        return ok({"available": False, "error": str(exc)})


@app.get("/api/admin/users")
async def admin_users(limit: int = 50, from_: int = Query(0, alias="from"),
                      refresh: int = 0, authorization: str | None = Header(None)):
    check_token(authorization)
    try:
        page = await admin_ops.users(limit=limit, offset=from_, force=bool(refresh))
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc
    page["suspicious"] = sum(1 for u in page["users"] if u["suspicious"])
    return ok(page)


@app.get("/api/admin/users/{uid:path}")
async def admin_user_detail(uid: str, authorization: str | None = Header(None)):
    check_token(authorization)
    try:
        return ok(await admin_ops.user_detail(uid))
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc


@app.post("/api/admin/users/{uid:path}/password")
async def admin_user_password(uid: str, body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    password = str((body or {}).get("password") or "")
    try:
        return ok(await admin_ops.set_password(uid, password))
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc


@app.post("/api/admin/users/{uid:path}/displayname")
async def admin_user_displayname(uid: str, body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    try:
        return ok(await admin_ops.set_displayname(uid, str((body or {}).get("displayname") or "")))
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc


@app.post("/api/admin/users/{uid:path}/admin")
async def admin_user_admin(uid: str, body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    try:
        return ok(await admin_ops.set_admin(uid, bool((body or {}).get("admin"))))
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc


@app.post("/api/admin/users/{uid:path}/disable")
async def admin_user_disable(uid: str, authorization: str | None = Header(None)):
    check_token(authorization)
    try:
        return ok(await admin_ops.disable(uid))
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc


@app.post("/api/admin/users/{uid:path}/enable")
async def admin_user_enable(uid: str, authorization: str | None = Header(None)):
    check_token(authorization)
    try:
        return ok(await admin_ops.enable(uid))
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc


@app.delete("/api/admin/users/{uid:path}")
async def admin_user_delete(uid: str, confirm: str = "", authorization: str | None = Header(None)):
    check_token(authorization)
    if confirm.strip() != uid:
        raise HTTPException(400, "确认文本对不上，没有删除（要原样输入 %s）" % uid)
    try:
        return ok(await admin_ops.delete_user(uid))
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc


@app.get("/api/admin/rooms")
async def admin_rooms(limit: int = 50, from_: int = Query(0, alias="from"),
                      refresh: int = 0, authorization: str | None = Header(None)):
    check_token(authorization)
    try:
        page = await admin_ops.rooms(limit=limit, offset=from_, force=bool(refresh))
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc
    page["suspicious"] = sum(1 for r in page["rooms"] if r["suspicious"])
    return ok(page)


@app.get("/api/admin/rooms/{rid:path}")
async def admin_room_detail(rid: str, authorization: str | None = Header(None)):
    check_token(authorization)
    try:
        return ok(await admin_ops.room_detail(rid))
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc


@app.post("/api/admin/rooms/{rid:path}/kick")
async def admin_room_kick(rid: str, body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    member = str((body or {}).get("user_id") or "")
    if not member:
        raise HTTPException(400, "要踢谁？")
    try:
        return ok(await admin_ops.kick(rid, member))
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc


@app.post("/api/admin/rooms/{rid:path}/name")
async def admin_room_name(rid: str, body: dict, authorization: str | None = Header(None)):
    check_token(authorization)
    try:
        return ok(await admin_ops.set_room_name(rid, str((body or {}).get("name") or "")))
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc


@app.post("/api/admin/rooms/{rid:path}/purge")
async def admin_room_purge(rid: str, authorization: str | None = Header(None)):
    check_token(authorization)
    try:
        return ok(await admin_ops.purge_history(rid))
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc


@app.delete("/api/admin/rooms/{rid:path}")
async def admin_room_delete(rid: str, confirm: str = "", authorization: str | None = Header(None)):
    check_token(authorization)
    try:
        detail = await admin_ops.room_detail(rid)
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc
    want = detail.get("raw_name") or "(没有名字)"
    if confirm.strip() not in (want, detail.get("name")):
        raise HTTPException(400, "确认文本对不上，没有解散（要原样输入 %s）" % want)
    try:
        return ok(await admin_ops.delete_room(rid))
    except admin_ops.AdminError as exc:
        raise _admin_error(exc) from exc



# ---------------------------------------------------------------- 搜索 & 定时任务
import uuid  # noqa: E402
import message_search  # noqa: E402
import task_runner  # noqa: E402

task_runner.start_background_loop()


@app.get("/api/search")
async def api_search(
    q: str = "",
    room: str | None = None,
    sender: str | None = None,
    from_ts: int | None = Query(None, alias="from"),
    to_ts: int | None = Query(None, alias="to"),
    limit: int = 30,
    offset: int = 0,
    authorization: str | None = Header(None),
):
    check_token(authorization)
    keyword = (q or "").strip()
    if len(keyword) == 1:
        raise HTTPException(400, "关键字太短了，至少两个字")
    try:
        data = await message_search.search(keyword, room=room, sender=sender, from_ts=from_ts, to_ts=to_ts, limit=limit, offset=offset)
    except TimeoutError as exc:
        raise HTTPException(400, str(exc)) from exc
    except Exception as exc:  # noqa: BLE001
        raise HTTPException(400, "搜索失败：%s" % exc) from exc
    return ok(data)


@app.get("/api/tasks")
async def api_tasks(authorization: str | None = Header(None)):
    check_token(authorization)
    cfg = task_runner.load()
    rows = [task_runner.public_view(t) for t in cfg.get("tasks") or []]
    return ok({"tasks": rows, "file": str(task_runner.TASKS_FILE)})


@app.post("/api/tasks")
async def api_task_create(body: dict | None = None, authorization: str | None = Header(None)):
    check_token(authorization)
    cfg = task_runner.load()
    merged = dict(body or {})
    merged.setdefault("id", uuid.uuid4().hex[:8])
    item = task_runner._clean_task(merged)
    if not item:
        raise HTTPException(400, "名字、内容和房间都得填")
    if task_runner.find(cfg, item["id"]):
        raise HTTPException(400, "这个任务 id 已经存在")
    cfg["tasks"].append(item)
    task_runner.save(cfg)
    return ok(task_runner.public_view(item))


@app.patch("/api/tasks/{tid}")
async def api_task_update(tid: str, body: dict | None = None, authorization: str | None = Header(None)):
    check_token(authorization)
    cfg = task_runner.load()
    task = task_runner.find(cfg, tid)
    if not task:
        raise HTTPException(404, "没有这个任务：%s" % tid)
    merged = {**task, **(body or {})}
    merged["id"] = tid
    item = task_runner._clean_task(merged)
    if not item:
        raise HTTPException(400, "名字、内容和房间都得填")
    cfg["tasks"] = [item if t["id"] == tid else t for t in cfg["tasks"]]
    task_runner.save(cfg)
    return ok(task_runner.public_view(item))


@app.delete("/api/tasks/{tid}")
async def api_task_delete(tid: str, authorization: str | None = Header(None)):
    check_token(authorization)
    cfg = task_runner.load()
    if not task_runner.find(cfg, tid):
        raise HTTPException(404, "没有这个任务：%s" % tid)
    cfg["tasks"] = [t for t in cfg["tasks"] if t["id"] != tid]
    task_runner.save(cfg)
    return ok({"deleted": tid})


@app.post("/api/tasks/{tid}/run")
async def api_task_run(tid: str, authorization: str | None = Header(None)):
    check_token(authorization)
    cfg = task_runner.load()
    task = task_runner.find(cfg, tid)
    if not task:
        raise HTTPException(404, "没有这个任务：%s" % tid)
    result = await task_runner.run_task(task)
    task_runner.mark_run(task, result)
    task_runner.save(cfg)
    return ok({"id": tid, "name": task["name"], **result})

# ---------------------------------------------------------------- 启动
if __name__ == "__main__":
    import uvicorn
    log("控制台后端启动 http://0.0.0.0:9200")
    uvicorn.run(app, host="0.0.0.0", port=9200, log_level="warning")
