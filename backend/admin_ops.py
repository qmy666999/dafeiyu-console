"""Synapse 管理操作：账号与群聊的查询 / 危险操作。

这一层只做「把 Synapse 管理接口包起来」，鉴权、确认、审计在 console.py 里做。
原则：
- 查询带 60 秒缓存（用户列表要循环调十几个接口，没缓存会卡）；
- 统计数字尽量从库里读（Synapse 1.67 没有按房间/按人统计消息数的管理接口），
  读不到就明确返回 None，由上层显示「无法估算」；
- 任何写操作都返回 Synapse 的原始结果，失败抛 AdminError 带上对方的话。
"""

from __future__ import annotations

import asyncio
import json
import time
from pathlib import Path
from datetime import datetime, timezone

import httpx

import access as access_rules
import synapse_stats

SYNAPSE = "http://127.0.0.1:8008"
ROOT_ENV = r"C:\matrix-ai\.env"
BOT_ENV = r"C:\matrix-ai\bot\bot.env"
AUDIT_LOG = r"C:\matrix-ai\logs\admin-audit.log"

CACHE_TTL = 60.0
_users_cache: dict = {"ts": 0.0, "data": None}
_rooms_cache: dict = {"ts": 0.0, "data": None}
_token_cache: dict = {}

OWNER = access_rules.OWNER_USER


class AdminError(RuntimeError):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.status = status


def _env(path: str, key: str) -> str:
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            for line in f:
                line = line.strip()
                if line.startswith(key + "="):
                    return line.split("=", 1)[1].strip()
    except OSError:
        return ""
    return ""


def admin_token() -> str:
    tok = _env(ROOT_ENV, "SYNAPSE_ADMIN_TOKEN")
    if not tok:
        raise AdminError("服务器没配 SYNAPSE_ADMIN_TOKEN", 500)
    return tok


def bot_user_id() -> str:
    uid = _env(BOT_ENV, "USER_ID")
    if uid:
        return uid
    return "@ai:" + (_env(ROOT_ENV, "SERVER_NAME") or "127.0.0.1")


def audit(kind: str, target: str, extra: str = "") -> None:
    line = "%s  %-12s %s  by=console%s\n" % (
        datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
        kind,
        target,
        ("  " + extra) if extra else "",
    )
    try:
        with open(AUDIT_LOG, "a", encoding="utf-8") as f:
            f.write(line)
    except OSError:
        pass


async def _req(method: str, path: str, *, token: str | None = None,
               json: dict | None = None, params: dict | None = None) -> dict:
    headers = {"Authorization": "Bearer " + (token or admin_token())}
    async with httpx.AsyncClient(timeout=25) as c:
        r = await c.request(method, SYNAPSE + path, headers=headers,
                            json=json, params=params or {})
    if r.status_code >= 400:
        detail = ""
        try:
            detail = (r.json() or {}).get("error") or ""
        except Exception:  # noqa: BLE001
            detail = (r.text or "")[:200]
        raise AdminError("Synapse 说：%s" % (detail or ("HTTP %d" % r.status_code)), r.status_code)
    if not r.content:
        return {}
    try:
        return r.json()
    except Exception:  # noqa: BLE001
        return {}

async def _get(path: str, params: dict | None = None) -> dict:
    return await _req("GET", path, params=params)


def room_admin_token() -> str:
    """房间内操作（踢人 / 改名 / 清历史）要用「人」的 token。

    这台机器的 SYNAPSE_ADMIN_TOKEN 本身就是房主 @me 的 access_token
    （Synapse 会拒绝 admin 接口「login as self」，也证明这一点），
    所以直接拿它当房主 token 用，不再多绕一次登录。
    """
    return admin_token()


def _q(uid: str) -> str:
    return uid.replace("%", "%25").replace("/", "%2F")


def _to_ms(ts: int | float | None) -> int | None:
    """Synapse 不同接口混着给秒和毫秒，按量级判断。"""
    if not ts:
        return None
    value = float(ts)
    if value < 100000000000:  # 1e11 以下当秒
        value *= 1000
    return int(value)


def _ms_to_iso(ts: int | None) -> str | None:
    ms = _to_ms(ts)
    if not ms:
        return None
    return datetime.fromtimestamp(ms / 1000, tz=timezone.utc).astimezone().strftime("%Y-%m-%d %H:%M")


def _days_since(ts: int | None) -> int | None:
    ms = _to_ms(ts)
    if not ms:
        return None
    return max(0, int((time.time() * 1000 - ms) / 86400000))


async def _all_users() -> list[dict]:
    users, start = [], 0
    while True:
        page = await _get("/_synapse/admin/v2/users",
                          {"from": start, "limit": 100, "guests": "false"})
        batch = page.get("users") or []
        users.extend(batch)
        start += len(batch)
        if not batch or start >= int(page.get("total") or 0) or start >= 500:
            break
    return users


async def _joined_rooms(uid: str) -> int:
    try:
        data = await _get("/_synapse/admin/v1/users/%s/joined_rooms" % _q(uid))
        return len(data.get("joined_rooms") or [])
    except AdminError:
        return 0


async def users(force: bool = False) -> list[dict]:
    now = time.time()
    if not force and _users_cache["data"] is not None and now - _users_cache["ts"] < CACHE_TTL:
        return _users_cache["data"]

    raw = await _all_users()
    msgs = synapse_stats.user_messages()
    bot_id = bot_user_id()
    out = []
    gone = deleted_users()
    for u in raw:
        uid = u.get("name") or ""
        if not uid:
            continue
        if uid in gone:
            # 同一个 id 又被重新注册出来了，说明「已删」的记录过期了
            if u.get("deactivated"):
                continue
            _forget_deleted(uid)
            gone.discard(uid)
        local = uid.split(":")[0].lstrip("@")
        display = (u.get("displayname") or "").strip() or local
        rooms = await _joined_rooms(uid)
        sent = msgs.get(uid, 0) if msgs else None
        last_seen = u.get("last_seen_ts")
        created = u.get("creation_ts")
        flags = []
        if rooms == 0:
            flags.append("没有房间")
        if sent == 0:
            flags.append("没发过消息")
        if not last_seen:
            flags.append("没登录过")
        elif _days_since(last_seen) is not None and _days_since(last_seen) > 60:
            flags.append("60 天没活跃")
        if sent is None and not last_seen:
            flags.append("没发过消息")
        suspicious = uid != OWNER and len(set(flags)) >= 2
        out.append({
            "user_id": uid,
            "display_name": display,
            "avatar_url": u.get("avatar_url") or "",
            "room_count": rooms,
            "message_count": sent,
            "created_at": _ms_to_iso(created),
            "last_seen_at": _ms_to_iso(last_seen),
            "last_seen_days": _days_since(last_seen),
            "is_owner": uid == OWNER,
            "is_bot": uid == bot_id,
            "is_admin": bool(u.get("admin")),
            "deactivated": bool(u.get("deactivated")),
            "flags": flags,
            "suspicious": suspicious,
        })
    out.sort(key=lambda x: (not x["is_owner"], -(x["message_count"] or 0), x["display_name"].lower()))
    _users_cache["ts"] = now
    _users_cache["data"] = out
    return out


DELETED_LOG = Path(r"C:\matrix-ai\logs\deleted-users.json")


def deleted_users() -> set[str]:
    try:
        if not DELETED_LOG.exists():
            return set()
        data = json.loads(DELETED_LOG.read_text(encoding="utf-8"))
        return set(x for x in data if isinstance(x, str))
    except (OSError, ValueError):
        return set()


def _forget_deleted(uid: str) -> None:
    gone = deleted_users()
    if uid not in gone:
        return
    gone.discard(uid)
    try:
        DELETED_LOG.write_text(json.dumps(sorted(gone), ensure_ascii=False, indent=2) + "\n",
                               encoding="utf-8")
    except OSError:
        pass


def _mark_deleted(uid: str) -> None:
    gone = deleted_users()
    gone.add(uid)
    try:
        DELETED_LOG.parent.mkdir(parents=True, exist_ok=True)
        DELETED_LOG.write_text(json.dumps(sorted(gone), ensure_ascii=False, indent=2) + "\n",
                               encoding="utf-8")
    except OSError:
        pass


async def user_detail(uid: str) -> dict:
    data = await _get("/_synapse/admin/v2/users/%s" % _q(uid))
    if uid in deleted_users():
        if data.get("deactivated"):
            raise AdminError("这个账号已经删了", 404)
        _forget_deleted(uid)
    name = data.get("name") or uid
    local = name.split(":")[0].lstrip("@")
    msgs = synapse_stats.user_messages()
    rooms = await _joined_rooms(uid)
    return {
        "user_id": name,
        "display_name": (data.get("displayname") or "").strip() or local,
        "avatar_url": data.get("avatar_url") or "",
        "is_owner": name == OWNER,
        "is_bot": name == bot_user_id(),
        "is_admin": bool(data.get("admin")),
        "deactivated": bool(data.get("deactivated")),
        "created_at": _ms_to_iso(data.get("creation_ts")),
        "last_seen_at": _ms_to_iso(data.get("last_seen_ts")),
        "last_seen_days": _days_since(data.get("last_seen_ts")),
        "room_count": rooms,
        "message_count": msgs.get(name) if msgs else None,
        "threepids": [t.get("address") for t in (data.get("threepids") or [])],
    }


def _guard_owner(uid: str, what: str) -> None:
    if uid == OWNER:
        raise AdminError("不能对房主执行这个操作（%s）" % what, 400)


async def set_password(uid: str, password: str) -> dict:
    _guard_owner(uid, "重置密码")
    if len(password) < 6:
        raise AdminError("密码至少 6 位", 400)
    await _req("POST", "/_synapse/admin/v1/reset_password/%s" % _q(uid),
               json={"new_password": password, "logout_devices": True})
    audit("RESET_PASS", uid)
    return {"user_id": uid, "password": password}


async def set_displayname(uid: str, displayname: str) -> dict:
    name = (displayname or "").strip()
    if not name:
        raise AdminError("显示名不能为空", 400)
    await _req("PUT", "/_synapse/admin/v2/users/%s" % _q(uid), json={"displayname": name})
    audit("SET_NAME", uid, "name=%s" % name)
    return {"user_id": uid, "display_name": name}


async def set_admin(uid: str, flag: bool) -> dict:
    if uid == OWNER and not flag:
        raise AdminError("不能取消房主的管理员权限", 400)
    await _req("PUT", "/_synapse/admin/v2/users/%s" % _q(uid), json={"admin": bool(flag)})
    audit("SET_ADMIN", uid, "admin=%s" % bool(flag))
    return {"user_id": uid, "is_admin": bool(flag)}


async def disable(uid: str) -> dict:
    _guard_owner(uid, "禁用")
    await _req("POST", "/_synapse/admin/v1/deactivate/%s" % _q(uid), json={"erase": False})
    audit("DISABLE_USER", uid)
    return {"user_id": uid, "deactivated": True}


async def enable(uid: str) -> dict:
    """Synapse 1.67 没有「反激活」接口，只能把 users.deactivated 改回 0（数据没动过）。"""
    import sync_admin_db  # 局部导入：只有这个操作需要写库
    sync_admin_db.reactivate(uid)
    audit("ENABLE_USER", uid)
    return {"user_id": uid, "deactivated": False}


async def delete_user(uid: str) -> dict:
    _guard_owner(uid, "删除")
    if uid == bot_user_id():
        raise AdminError("不能删除机器人账号", 400)
    await _req("POST", "/_synapse/admin/v1/deactivate/%s" % _q(uid), json={"erase": True})
    _mark_deleted(uid)
    audit("DELETE_USER", uid, "erase=true")
    return {"user_id": uid, "erased": True}


async def rooms(force: bool = False) -> list[dict]:
    now = time.time()
    if not force and _rooms_cache["data"] is not None and now - _rooms_cache["ts"] < CACHE_TTL:
        return _rooms_cache["data"]

    data = await _get("/_synapse/admin/v1/rooms", {"limit": 500})
    raw = data.get("rooms") or []
    stats = synapse_stats.room_messages()

    out = []
    for r in raw:
        rid = r.get("room_id")
        if not rid:
            continue
        detail = {}
        try:
            detail = await _get("/_synapse/admin/v1/rooms/%s" % _q(rid))
        except AdminError:
            detail = {}
        name = (detail.get("name") or r.get("name") or "").strip()
        members = int(detail.get("joined_members") or r.get("joined_members") or 0)
        st = stats.get(rid) or {}
        count = st.get("count", 0) if stats else None
        last_ts = st.get("last_ts")
        flags = []
        if count == 0:
            flags.append("没有消息")
        if members == 0:
            flags.append("没有成员")
        elif members == 1:
            flags.append("只有一个人")
        if last_ts and _days_since(last_ts) is not None and _days_since(last_ts) > 90:
            flags.append("90 天没消息")
        if name and set(name) <= {"?", "？", " ", "\uFFFD"}:
            flags.append("名字乱码")
        out.append({
            "room_id": rid,
            "name": name or "(没有名字)",
            "raw_name": name,
            "members": members,
            "messages": count,
            "last_message_at": _ms_to_iso(last_ts),
            "last_message_days": _days_since(last_ts),
            "creator": detail.get("creator") or "",
            "public": bool(detail.get("public") or r.get("public")),
            "flags": flags,
            "suspicious": len(flags) >= 1,
        })
    out.sort(key=lambda x: (not x["suspicious"], x["name"].lower()))
    _rooms_cache["ts"] = now
    _rooms_cache["data"] = out
    return out


async def room_detail(rid: str) -> dict:
    detail = await _get("/_synapse/admin/v1/rooms/%s" % _q(rid))
    members = await _get("/_synapse/admin/v1/rooms/%s/members" % _q(rid))
    names = await users(force=False)
    label = {u["user_id"]: u["display_name"] for u in names}
    st = (synapse_stats.room_messages().get(rid) or {})
    media = synapse_stats.room_media().get(rid)
    name = (detail.get("name") or "").strip()
    member_ids = members.get("members") or []
    return {
        "room_id": rid,
        "name": name or "(没有名字)",
        "raw_name": name,
        "members": int(detail.get("joined_members") or len(member_ids)),
        "member_list": [
            {"user_id": m, "display_name": label.get(m) or m.split(":")[0].lstrip("@"),
             "is_owner": m == OWNER, "is_bot": m == bot_user_id()}
            for m in member_ids
        ],
        "messages": st.get("count"),
        "last_message_at": _ms_to_iso(st.get("last_ts")),
        "created_at": _ms_to_iso(detail.get("creation_ts")),
        "creator": detail.get("creator") or "",
        "public": bool(detail.get("public")),
        "state_events": int(detail.get("state_events") or 0),
        "media_count": media,
        "media_bytes": None,  # 库里没有字节数，前端显示「无法估算」
    }


async def kick(rid: str, uid: str) -> dict:
    _guard_owner(uid, "踢出")
    tok = room_admin_token()
    await _req("POST", "/_matrix/client/v3/rooms/%s/kick" % _q(rid),
               token=tok, json={"user_id": uid, "reason": "管理员操作"})
    audit("KICK_USER", rid, "user=%s" % uid)
    return {"room_id": rid, "kicked": uid}


async def set_room_name(rid: str, name: str) -> dict:
    new = (name or "").strip()
    if not new:
        raise AdminError("房间名不能为空", 400)
    tok = room_admin_token()
    await _req("PUT", "/_matrix/client/v3/rooms/%s/state/m.room.name/" % _q(rid),
               token=tok, json={"name": new})
    audit("SET_ROOM_NAME", rid, "name=%s" % new)
    return {"room_id": rid, "name": new}


async def purge_history(rid: str) -> dict:
    tok = room_admin_token()
    # 不给 purge_up_to_ts 的话 Synapse 会报 must specify purge_up_to_event_id or purge_up_to_ts
    data = await _req("POST", "/_synapse/admin/v1/purge_history/%s" % _q(rid), token=tok,
                      json={"purge_up_to_ts": int(time.time() * 1000)})
    audit("PURGE_ROOM", rid)
    return {"room_id": rid, "purge_id": data.get("purge_id")}


async def delete_room(rid: str) -> dict:
    await _req("DELETE", "/_synapse/admin/v1/rooms/%s?purge=true" % _q(rid), json={})
    audit("DELETE_ROOM", rid, "purge=true")
    return {"room_id": rid, "deleted": True}


async def warm() -> None:
    """后台预热，别让第一屏等十几秒。"""
    try:
        await users(force=True)
        await rooms(force=True)
    except Exception:  # noqa: BLE001
        pass
