"""定时任务：让大肥鱼按点或按间隔在某个房间说句话。

配置在 C:\\matrix-ai\\tasks.json，结构：
  {"tasks":[{"id","name","enabled","room_id","room_name","text","schedule":{"type","at","minutes"},"last_run","last_result"}]}

schedule.type:
  daily  — at "HH:MM"，每天一次（按 last_run 的日期去重）
  every  — minutes 分钟一次（最少 5）
  once   — at "YYYY-MM-DD HH:MM"，只跑一次

发送者是大肥鱼本人：用 bot.env 里的 USER_ID/PASSWORD 登录拿 token（缓存），
然后 PUT /_matrix/client/v3/rooms/{room}/send/m.room.message/{txn}。
"""
from __future__ import annotations

import asyncio
import json
import os
import threading
import time
import uuid
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any

import httpx

TASKS_FILE = Path(os.environ.get("TASKS_FILE", r"C:\matrix-ai\tasks.json"))
HOMESERVER = os.environ.get("HOMESERVER", "http://127.0.0.1:8008")
BOT_ENV = Path(os.environ.get("BOT_ENV_FILE", r"C:\matrix-ai\bot\bot.env"))
MIN_EVERY_MINUTES = 5
TICK_SECONDS = 20
SEND_TIMEOUT = 10.0

_lock = threading.Lock()
_token_cache: dict[str, Any] = {"token": None, "user": None}


def _read_env(path: Path) -> dict[str, str]:
    data: dict[str, str] = {}
    try:
        for line in path.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            data[key.strip()] = value.strip().strip('"').strip("'")
    except OSError:
        pass
    return data


def empty_config() -> dict[str, Any]:
    return {"tasks": []}


def _clean_task(raw: dict[str, Any]) -> dict[str, Any] | None:
    name = str(raw.get("name") or "").strip()
    text = str(raw.get("text") or "").strip()
    room_id = str(raw.get("room_id") or "").strip()
    if not name or not text or not room_id:
        return None
    sched = raw.get("schedule") or {}
    kind = str(sched.get("type") or "daily").strip()
    if kind not in ("daily", "every", "once"):
        kind = "daily"
    item: dict[str, Any] = {
        "id": str(raw.get("id") or uuid.uuid4().hex[:8]),
        "name": name[:60],
        "enabled": bool(raw.get("enabled", True)),
        "room_id": room_id,
        "room_name": str(raw.get("room_name") or room_id.split(":")[0])[:60],
        "text": text[:2000],
        "schedule": {"type": kind},
        "last_run": raw.get("last_run"),
        "last_result": raw.get("last_result"),
    }
    if kind == "daily":
        at = str(sched.get("at") or "09:00").strip()
        try:
            datetime.strptime(at, "%H:%M")
        except ValueError:
            at = "09:00"
        item["schedule"]["at"] = at
    elif kind == "every":
        try:
            minutes = int(sched.get("minutes") or 60)
        except (TypeError, ValueError):
            minutes = 60
        item["schedule"]["minutes"] = max(MIN_EVERY_MINUTES, minutes)
    else:
        at = str(sched.get("at") or "").strip()
        try:
            datetime.strptime(at, "%Y-%m-%d %H:%M")
        except ValueError:
            at = (datetime.now() + timedelta(hours=1)).strftime("%Y-%m-%d %H:%M")
        item["schedule"]["at"] = at
    return item


def normalize(cfg: dict[str, Any] | None) -> dict[str, Any]:
    cfg = cfg if isinstance(cfg, dict) else empty_config()
    tasks = []
    seen = set()
    for raw in cfg.get("tasks") or []:
        if not isinstance(raw, dict):
            continue
        item = _clean_task(raw)
        if not item or item["id"] in seen:
            continue
        seen.add(item["id"])
        tasks.append(item)
    return {"tasks": tasks}


def load() -> dict[str, Any]:
    with _lock:
        if not TASKS_FILE.exists():
            return empty_config()
        try:
            return normalize(json.loads(TASKS_FILE.read_text(encoding="utf-8")))
        except (OSError, json.JSONDecodeError):
            return empty_config()


def save(cfg: dict[str, Any]) -> None:
    data = normalize(cfg)
    with _lock:
        TASKS_FILE.parent.mkdir(parents=True, exist_ok=True)
        payload = json.dumps(data, ensure_ascii=False, indent=2) + "\n"
        if not TASKS_FILE.exists() or TASKS_FILE.read_text(encoding="utf-8") != payload:
            TASKS_FILE.write_text(payload, encoding="utf-8")


def find(cfg: dict[str, Any], tid: str) -> dict[str, Any] | None:
    for task in cfg.get("tasks") or []:
        if task["id"] == tid:
            return task
    return None


def _parse_dt(text: str) -> datetime | None:
    for fmt in ("%Y-%m-%d %H:%M", "%Y-%m-%d %H:%M:%S"):
        try:
            return datetime.strptime(text, fmt)
        except ValueError:
            continue
    return None


def _last_run_dt(task: dict[str, Any]) -> datetime | None:
    value = task.get("last_run")
    if not value:
        return None
    try:
        return datetime.fromisoformat(str(value))
    except ValueError:
        return None


def next_run(task: dict[str, Any], now: datetime | None = None) -> datetime | None:
    now = now or datetime.now()
    sched = task.get("schedule") or {}
    kind = sched.get("type")
    last = _last_run_dt(task)
    if kind == "daily":
        at = sched.get("at", "09:00")
        hh, mm = (int(x) for x in at.split(":"))
        candidate = now.replace(hour=hh, minute=mm, second=0, microsecond=0)
        if last and last.date() == now.date():
            candidate += timedelta(days=1)
        elif candidate <= now:
            candidate += timedelta(days=1)
        return candidate
    if kind == "every":
        minutes = int(sched.get("minutes") or 60)
        base = last or (now - timedelta(minutes=minutes))
        candidate = base + timedelta(minutes=minutes)
        if candidate <= now:
            return now + timedelta(minutes=minutes) if last else now
        return candidate
    if kind == "once":
        at = _parse_dt(sched.get("at", ""))
        if at is None or last:
            return None
        return at
    return None


def is_due(task: dict[str, Any], now: datetime | None = None) -> bool:
    if not task.get("enabled", True):
        return False
    now = now or datetime.now()
    sched = task.get("schedule") or {}
    kind = sched.get("type")
    last = _last_run_dt(task)
    if kind == "daily":
        at = sched.get("at", "09:00")
        hh, mm = (int(x) for x in at.split(":"))
        target = now.replace(hour=hh, minute=mm, second=0, microsecond=0)
        if now < target:
            return False
        return not (last and last.date() == now.date())
    if kind == "every":
        minutes = int(sched.get("minutes") or 60)
        if last is None:
            return True
        return now - last >= timedelta(minutes=minutes)
    if kind == "once":
        at = _parse_dt(sched.get("at", ""))
        return bool(at and not last and now >= at)
    return False


async def _bot_token() -> tuple[str, str]:
    if _token_cache.get("token"):
        return _token_cache["token"], _token_cache["user"]
    env = _read_env(BOT_ENV)
    user = env.get("USER_ID") or os.environ.get("BOT_USER_ID") or ""
    password = env.get("PASSWORD") or os.environ.get("BOT_PASSWORD") or ""
    if not user or not password:
        raise RuntimeError("没有机器人账号密码，发不出去")
    async with httpx.AsyncClient(timeout=SEND_TIMEOUT) as client:
        resp = await client.post(
            HOMESERVER + "/_matrix/client/v3/login",
            json={"type": "m.login.password", "identifier": {"type": "m.id.user", "user": user}, "password": password},
        )
        if resp.status_code != 200:
            raise RuntimeError("机器人登录失败：HTTP %s" % resp.status_code)
        token = resp.json().get("access_token") or ""
    _token_cache["token"] = token
    _token_cache["user"] = user
    return token, user


async def run_task(task: dict[str, Any]) -> dict[str, Any]:
    """跑一次，返回 {ok, message, at}。发不出去也把原因记下来。"""
    started = time.time()
    try:
        token, _user = await _bot_token()
        txn = "m%s%s" % (int(started * 1000), uuid.uuid4().hex[:6])
        room = task["room_id"].replace("/", "%2F")
        async with httpx.AsyncClient(timeout=SEND_TIMEOUT) as client:
            resp = await client.put(
                "%s/_matrix/client/v3/rooms/%s/send/m.room.message/%s" % (HOMESERVER, room, txn),
                headers={"Authorization": "Bearer " + token},
                json={"msgtype": "m.text", "body": task["text"]},
            )
        if resp.status_code != 200:
            raise RuntimeError("发消息失败：HTTP %s" % resp.status_code)
        return {"ok": True, "message": "已发送", "at": datetime.now().isoformat(timespec="seconds"), "ms": int((time.time() - started) * 1000)}
    except Exception as exc:  # noqa: BLE001
        return {"ok": False, "message": str(exc), "at": datetime.now().isoformat(timespec="seconds"), "ms": int((time.time() - started) * 1000)}


def mark_run(task: dict[str, Any], result: dict[str, Any]) -> None:
    task["last_run"] = result.get("at") or datetime.now().isoformat(timespec="seconds")
    task["last_result"] = ("成功：" if result.get("ok") else "失败：") + str(result.get("message") or "")


async def tick() -> list[dict[str, Any]]:
    cfg = load()
    now = datetime.now()
    ran = []
    changed = False
    for task in cfg.get("tasks") or []:
        if not is_due(task, now):
            continue
        result = await run_task(task)
        mark_run(task, result)
        ran.append({"id": task["id"], "name": task["name"], **result})
        changed = True
        if (task.get("schedule") or {}).get("type") == "once":
            task["enabled"] = False
    if changed:
        save(cfg)
    return ran


def _loop() -> None:
    while True:
        try:
            asyncio.run(tick())
        except Exception:  # noqa: BLE001
            pass
        time.sleep(TICK_SECONDS)


def start_background_loop() -> None:
    thread = threading.Thread(target=_loop, name="task-runner", daemon=True)
    thread.start()


def public_view(task: dict[str, Any]) -> dict[str, Any]:
    nxt = next_run(task)
    return {
        "id": task["id"],
        "name": task["name"],
        "enabled": task["enabled"],
        "roomId": task["room_id"],
        "roomName": task["room_name"],
        "text": task["text"],
        "schedule": task["schedule"],
        "scheduleLabel": schedule_label(task),
        "lastRun": task.get("last_run"),
        "lastResult": task.get("last_result"),
        "nextRun": nxt.isoformat(timespec="seconds") if nxt else None,
        "nextRunLabel": nxt.strftime("%m-%d %H:%M") if nxt else "不会自动跑",
    }


def schedule_label(task: dict[str, Any]) -> str:
    sched = task.get("schedule") or {}
    kind = sched.get("type")
    if kind == "daily":
        return "每天 %s" % sched.get("at", "09:00")
    if kind == "every":
        return "每 %s 分钟" % sched.get("minutes", 60)
    if kind == "once":
        return "一次 · %s" % sched.get("at", "")
    return "未设置"
