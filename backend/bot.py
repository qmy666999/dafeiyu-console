#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""本地大模型 x Matrix 机器人

把一个自建 Matrix 服务器上的机器人账号，接到本机 Ollama 上。

特性：
  - 群里 @ 它 / 私聊它 都会回复
  - 边生成边编辑同一条消息（打字机效果）
  - 按房间记忆上下文，可随时清空
  - 可以按房间切换模型（比如这个房间用 qwen3:14b，那个用 deepseek-r1:8b）
  - 自动接受邀请
"""

import asyncio
import base64
from collections import OrderedDict
import json
import logging
import os
import random
import re
import time
from collections import defaultdict, deque
from datetime import datetime, timedelta

import httpx
from markdown import markdown as md_render
from nio import (
    AsyncClient,
    Event,
    InviteMemberEvent,
    LoginResponse,
    MatrixRoom,
    RoomMessageImage,
    RoomMessageText,
)

try:  # 大肥鱼人格包（可选；没有这个文件时行为与原来完全一致）
    import feiyu_persona
except Exception:  # pragma: no cover
    feiyu_persona = None

try:  # 语音合成（edge-tts，可选）
    import tts as tts_mod
except Exception:  # pragma: no cover
    tts_mod = None

try:  # 文件式记忆本（日记）
    import memory as mem
except Exception:  # pragma: no cover
    mem = None

try:  # 全量存档导出（我们的记忆）
    import archive as archive_mod
except Exception:  # pragma: no cover
    archive_mod = None

try:  # 模型供应商（providers.json + 统一 OpenAI 兼容调用）
    import providers as prov
except Exception:  # pragma: no cover
    prov = None

try:  # 和谁聊、聊什么（access_rules.json）
    import access as access_rules
except Exception:  # pragma: no cover
    access_rules = None

try:  # 令牌缓存：同一个账号只登录一次，避免设备列表被撑爆
    from matrix_token import load as tok_load, save as tok_save, valid as tok_valid
except Exception:  # pragma: no cover
    tok_load = tok_save = tok_valid = None

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(name)s: %(message)s",
)
log = logging.getLogger("ai-bot")

# 本机服务（Synapse / Ollama）一律不走系统代理：
# 电脑上开着 Clash 之类时，httpx 会读到系统代理，连 127.0.0.1 都被接走 → 502 Bad Gateway。
def _http(timeout):
    return httpx.AsyncClient(timeout=timeout, trust_env=False)


START_TS = int(time.time() * 1000)   # 启动时刻：比它早的消息当成历史，不回复

HOMESERVER = os.environ.get("HOMESERVER", "http://synapse:8008")
USER_ID = os.environ.get("USER_ID", "")
PASSWORD = os.environ.get("PASSWORD", "")
BOT_DISPLAY_NAME = os.environ.get("BOT_DISPLAY_NAME", "AI助手")
OLLAMA_URL = os.environ.get("OLLAMA_URL", "http://host.docker.internal:11434").rstrip("/")

# ---------- 供应商 ----------
# 所有模型调用都走 OpenAI 兼容协议（云端和本机 Ollama 一样），
# 具体用哪家、哪个模型，看 providers.json 的 active_provider / active_model。
# 切换模型/供应商不重启进程：每条消息都调 current_provider() 重新读（providers.load 有 mtime 缓存）。
def current_provider():
    if prov is None:
        return None
    try:
        return prov.active()
    except Exception:  # noqa: BLE001
        log.warning("读 providers.json 失败，沿用上一次能用的配置", exc_info=True)
        return None


def _provider_kind(p):
    """本机 / 云端：看 base_url 是不是内网地址。"""
    url = (p or {}).get("base_url") or ""
    return "本机" if ("127.0.0.1" in url or "localhost" in url or "192.168." in url) else "云端"


_BOOT_PROVIDER = current_provider()
PROVIDER_NAME = ((_BOOT_PROVIDER or {}).get("name") or (_BOOT_PROVIDER or {}).get("id") or "未配置")
PROVIDER_KIND = _provider_kind(_BOOT_PROVIDER) if _BOOT_PROVIDER else "?"

DEFAULT_MODEL = (
    (prov.model_of(_BOOT_PROVIDER) if (prov is not None and _BOOT_PROVIDER is not None) else "")
    or os.environ.get("DEFAULT_MODEL", "qwen3:14b")
)
VISION_UNSUPPORTED_REPLY = "我现在用的这个模型看不了图，换回本地的就能看。"


# ---------- 双槽位：对话模型 / 看图模型 ----------
# 看图模型的提示词写死，不给用户改：一改就容易开始脑补。
VISION_DESC_PROMPT = (
    "只描述你在图里直接看到的东西，一句话，不超过 30 个字。"
    "不要推测用途、不要补充背景、不要编造文字内容。看不清就直接说「看不清」。"
)
VISION_TIMEOUT = 20.0
VISION_DESC_CACHE = OrderedDict()  # mxc -> 描述，LRU 128
VISION_DESC_MAX = 128
VISION_BLIND_TEXT = "[用户发了一张图片，但我这会儿看不清]"


def _vision_cache_get(key):
    if not key:
        return None
    value = VISION_DESC_CACHE.get(key)
    if value is None:
        return None
    VISION_DESC_CACHE.move_to_end(key)
    return value


def _vision_cache_put(key, value):
    if not key or not value:
        return
    VISION_DESC_CACHE[key] = value
    VISION_DESC_CACHE.move_to_end(key)
    while len(VISION_DESC_CACHE) > VISION_DESC_MAX:
        VISION_DESC_CACHE.popitem(last=False)


def vision_slots():
    """读一次配置，返回 (chat_p, chat_model, vis_p, vis_model, enabled, mode)。"""
    cfg = prov.load() if prov is not None else {}
    chat_p, chat_model = prov.role_target(cfg, "chat")
    roles = prov.roles_of(cfg)
    vis_p, vis_model = prov.role_target(cfg, "vision")
    enabled = bool(roles["vision"]["enabled"])
    state = prov.vision_state(cfg)
    return chat_p, chat_model, vis_p, vis_model, enabled, state["mode"]


async def describe_image(p, model, img):
    """调看图模型拿一句话描述；失败就抛，调用方负责降级。"""
    b64 = base64.b64encode(img).decode()
    messages = [{
        "role": "user",
        "content": [
            {"type": "text", "text": VISION_DESC_PROMPT},
            {"type": "image_url", "image_url": {"url": "data:image/jpeg;base64," + b64}},
        ],
    }]
    text = await prov.chat_once(p, messages, model=model, timeout=VISION_TIMEOUT)
    return (text or "").strip()


async def image_answer(chat_p, chat_model, vis_p, vis_model, enabled, mode, img, caption, mxc_key):
    """按三种情况决定怎么回答一张图，永远返回一段可以发出去的文本。"""
    if mode == "direct":
        # 主模型自己就能看图：原图直接发进去，不走转述
        b64 = base64.b64encode(img).decode()
        messages = [{
            "role": "user",
            "content": [
                {"type": "text", "text": caption or "用中文说说这张图里有什么，重点说人/物品/文字，简短一点。"},
                {"type": "image_url", "image_url": {"url": "data:image/jpeg;base64," + b64}},
            ],
        }]
        return await prov.chat_once(chat_p, messages, model=chat_model, timeout=VISION_TIMEOUT)

    described = _vision_cache_get(mxc_key)
    if described is None and mode == "relay" and vis_p is not None and vis_model:
        try:
            described = await describe_image(vis_p, vis_model, img)
            _vision_cache_put(mxc_key, described)
            log.info("看图完成：%s", described[:40])
        except Exception as exc:  # noqa: BLE001
            log.warning("看图失败: %s", exc)

    if described:
        user_text = "[用户发了一张图片，内容是：%s]" % described
    else:
        user_text = VISION_BLIND_TEXT
    if caption:
        user_text += " " + caption

    base = room_system.get("", SYSTEM_PROMPT)
    sys_prompt = feiyu_persona.build_system_prompt(base) if feiyu_persona is not None else SYSTEM_PROMPT
    msgs = [
        {"role": "system", "content": sys_prompt},
        {"role": "user", "content": user_text + "\n\n用你自己的话回我，一到三条短句。"},
    ]
    return await prov.chat_once(chat_p, msgs, model=chat_model)
SYSTEM_PROMPT = os.environ.get(
    "SYSTEM_PROMPT", "你是用户的私人助手，用中文回答，简洁直接。"
)
MAX_HISTORY_TURNS = int(os.environ.get("MAX_HISTORY_TURNS", "10"))
NUM_CTX = int(os.environ.get("NUM_CTX", "8192"))
STREAM_REPLY = os.environ.get("STREAM_REPLY", "true").lower() in ("1", "true", "yes")
EDIT_INTERVAL = float(os.environ.get("EDIT_INTERVAL", "1.5"))
TIMEOUT = float(os.environ.get("REQUEST_TIMEOUT", "600"))

# ---------- 记忆 ----------
MEMORY_ON = os.environ.get("MEMORY", "1").lower() in ("1", "true", "yes")
MEMORY_RECALL_CHARS = int(os.environ.get("MEMORY_RECALL_CHARS", "1600"))
ARCHIVE_ON = os.environ.get("ARCHIVE", "1").lower() in ("1", "true", "yes")

# ---------- 好友申请（大肥鱼 App 用房间状态事件表示）----------
FRIEND_REQ_EVENT = "com.dafeiyu.friend_request"
FRIEND_ACCEPT_EVENT = "com.dafeiyu.friend_accept"
AUTO_ACCEPT_FRIENDS = os.environ.get("AUTO_ACCEPT_FRIENDS", "true").lower() in (
    "1",
    "true",
    "yes",
)
# 兜底巡检间隔（秒）：状态事件没走时间线时，靠它读房间 state 补上
FRIEND_SCAN_INTERVAL = float(os.environ.get("FRIEND_SCAN_INTERVAL", "45"))
# 没有任何好友事件的房间，隔多久再复查一次（秒）
FRIEND_RECHECK_IDLE = float(os.environ.get("FRIEND_RECHECK_IDLE", "600"))
BOT_AVATAR = os.environ.get(
    "BOT_AVATAR", "mxc://qmypc.tail7337aa.ts.net/COBFVWMUZQgolduyHbNfVaAJ"
)
FRIEND_GREETING = os.environ.get("FRIEND_GREETING", "加上了！以后有事直接喊我～")


def _parse_whitelist(raw):
    """把 "qzr,me,@qmyu:server" 解析成 {"qzr","me","qmyu"}"""
    names = set()
    for item in (raw or "").split(","):
        item = item.strip().lstrip("@").split(":")[0].lower()
        if item:
            names.add(item)
    return names


# 白名单：只接受这些本地名的申请；设成空字符串 FRIEND_WHITELIST= 表示谁加都接受
FRIEND_WHITELIST = _parse_whitelist(
    os.environ.get("FRIEND_WHITELIST", "qzr,me,qmyu,leng")
)

_FRIENDS_STATE_FILE = os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "friends_state.json"
)
# room_id -> {"user": 申请人, "accepted": 毫秒时间戳}
_friends_state = {}
# room_id -> 上次巡检时间，避免反复读同一个普通房间的 state
_friend_scan_times = {}
_bot_avatar = BOT_AVATAR


def _friends_load():
    global _friends_state
    try:
        with open(_FRIENDS_STATE_FILE, "r", encoding="utf-8") as f:
            data = json.load(f)
        _friends_state = {k: v for k, v in data.items() if isinstance(v, dict)}
        log.info("已加载好友状态：%d 个房间", len(_friends_state))
    except FileNotFoundError:
        _friends_state = {}
    except Exception:
        log.exception("读取好友状态失败（忽略，按空处理）")
        _friends_state = {}


def _friends_save():
    try:
        with open(_FRIENDS_STATE_FILE, "w", encoding="utf-8") as f:
            json.dump(_friends_state, f, ensure_ascii=False, indent=1)
    except Exception:
        log.exception("写入好友状态失败（忽略）")


def _friend_mark_accepted(room_id, user_id=None, save=True):
    entry = _friends_state.setdefault(room_id, {})
    if user_id:
        entry["user"] = user_id
    entry.setdefault("accepted", int(time.time() * 1000))
    if save:
        _friends_save()


def _friend_localpart(user_id):
    return (user_id or "").split(":")[0].lstrip("@").lower()


def _friend_allowed(user_id):
    if not FRIEND_WHITELIST:      # 白名单为空 = 谁加都接受
        return True
    return _friend_localpart(user_id) in FRIEND_WHITELIST


async def accept_friend_request(client, room_id, user_id, avatar_url=None):
    """接受一条好友申请：写 accept 状态 + 回一句话。成功返回 True。"""
    if room_id in _friends_state:
        return False
    content = {
        "by": client.user_id,
        "name": BOT_DISPLAY_NAME,
        "avatar_url": avatar_url or _bot_avatar,
        "ts": int(time.time() * 1000),
    }
    try:
        resp = await client.room_put_state(
            room_id,
            FRIEND_ACCEPT_EVENT,
            content,
            state_key=client.user_id,
        )
    except Exception as exc:
        log.warning("自动接受好友失败 %s: %r", room_id, exc)
        return False
    if not getattr(resp, "event_id", None):
        log.warning("自动接受好友失败 %s: %s", room_id, resp)
        return False

    _friend_mark_accepted(room_id, user_id)
    log.info("已自动接受好友申请：%s @ %s", user_id, room_id)

    try:
        await send_md(client, room_id, FRIEND_GREETING)
    except Exception as exc:
        log.warning("接受后回话失败 %s: %r", room_id, exc)
    return True


async def handle_friend_state_event(client, room, event):
    """处理 sync 里出现的好友状态事件（时间线里也会带状态事件）"""
    if not AUTO_ACCEPT_FRIENDS:
        return
    source = getattr(event, "source", None) or {}
    state_key = source.get("state_key")
    if not state_key:          # 不是状态事件，跳过
        return
    event_type = getattr(event, "type", None) or source.get("type")

    if event_type == FRIEND_ACCEPT_EVENT:
        # 这个房间已经接受过了（可能是这次启动前手动接受的）
        if state_key == client.user_id and room.room_id not in _friends_state:
            _friend_mark_accepted(room.room_id)
            log.info("好友申请已在之前接受过：%s", room.room_id)
        return

    if event_type != FRIEND_REQ_EVENT:
        return

    sender = state_key
    if not sender or sender == client.user_id:
        return
    if not _friend_allowed(sender):
        log.info("跳过不在白名单的好友申请：%s @ %s", sender, room.room_id)
        return

    # 以房间状态为准再决定要不要接受：重启后时间线里还会看到旧的好友申请，
    # 而那个房间可能早就接受过了（否则会重复写 accept + 重复回话）。
    await check_room_friend_requests(client, room.room_id, force=True)


async def check_room_friend_requests(client, room_id, force=True):
    """直接读房间 state 兜底处理（防止状态事件不进时间线）"""
    if not AUTO_ACCEPT_FRIENDS or room_id in _friends_state:
        return False
    now = time.time()
    if not force and now - _friend_scan_times.get(room_id, 0) < FRIEND_RECHECK_IDLE:
        return False
    _friend_scan_times[room_id] = now

    try:
        resp = await client.room_get_state(room_id)
    except Exception:
        log.exception("读取房间状态失败：%s", room_id)
        return False

    events = getattr(resp, "events", None)
    if not isinstance(events, list):
        return False

    # 先看是不是已经接受过
    for ev in events:
        if (
            isinstance(ev, dict)
            and ev.get("type") == FRIEND_ACCEPT_EVENT
            and ev.get("state_key") == client.user_id
        ):
            requester = None
            for other in events:
                if isinstance(other, dict) and other.get("type") == FRIEND_REQ_EVENT:
                    requester = other.get("state_key")
                    break
            _friend_mark_accepted(room_id, requester)
            log.info("好友申请已在之前接受过：%s", room_id)
            return False

    changed = False
    for ev in events:
        if not isinstance(ev, dict) or ev.get("type") != FRIEND_REQ_EVENT:
            continue
        sender = ev.get("state_key")
        if not sender or sender == client.user_id:
            continue
        if not _friend_allowed(sender):
            log.info("跳过不在白名单的好友申请：%s @ %s", sender, room_id)
            continue
        content = ev.get("content") or {}
        if await accept_friend_request(
            client, room_id, sender, content.get("avatar_url")
        ):
            changed = True
            break
    return changed


async def scan_friend_requests(client, force=False):
    for room_id in list(client.rooms):
        try:
            await check_room_friend_requests(client, room_id, force=force)
        except Exception:
            log.exception("巡检好友申请出错：%s", room_id)


async def friend_loop(client):
    """兜底巡检：启动后先全量扫一遍，之后隔一会儿扫一次"""
    await asyncio.sleep(8)                    # 等第一次同步把 client.rooms 填好
    while True:
        try:
            await scan_friend_requests(client, force=False)
        except Exception:
            log.exception("好友申请巡检出错（已忽略）")
        await asyncio.sleep(max(10.0, FRIEND_SCAN_INTERVAL))


async def summarize_day(day):
    """把某天的 dialog.md 压成 summary.md（用聊天模型，不占日常上下文）"""
    if mem is None:
        return False
    dlg = mem.read_dialog(day)
    if not dlg.strip():
        return False
    try:
        text = await once_chat(current_model(), [
            {"role": "user", "content": mem.SUMMARY_PROMPT % dlg[:6000]},
        ])
    except Exception:
        log.exception("生成日记失败")
        return False
    text = (text or "").strip()
    if not text:
        return False
    mem.write_summary(day, "# %s 日记\n\n%s" % (day, text))
    log.info("日记已生成：%s（%d 字）", day, len(text))
    return True


async def archive_loop():
    """每隔几小时把全部对话导出到「我们的记忆」（只给人看，机器人不读）"""
    if archive_mod is None or not ARCHIVE_ON:
        return
    await asyncio.sleep(90)
    while True:
        try:
            n = await archive_mod.export_all(verbose=False)
            log.info("记忆存档已更新：%d 天", n)
        except Exception:
            log.warning("记忆存档导出失败", exc_info=True)
        await asyncio.sleep(6 * 3600)


async def memory_loop():
    """每天 0 点后把前一天的对话压成日记；启动时补一次"""
    if mem is None or not MEMORY_ON:
        return
    try:
        prev = (datetime.now() - timedelta(days=1)).strftime("%Y-%m-%d")
        if mem.read_dialog(prev) and not mem.read_summary(prev):
            await summarize_day(prev)
        mem.rebuild_index()
    except Exception:
        log.warning("记忆初始化失败", exc_info=True)

    last_day = datetime.now().strftime("%Y-%m-%d")
    while True:
        await asyncio.sleep(600)
        try:
            cur = datetime.now().strftime("%Y-%m-%d")
            if cur != last_day:
                prev2 = (datetime.now() - timedelta(days=1)).strftime("%Y-%m-%d")
                await summarize_day(prev2)
                mem.rebuild_index()
                last_day = cur
        except Exception:
            log.warning("日记巡检出错", exc_info=True)


# ---------- 识图 ----------

VISION_MODEL = os.environ.get("VISION_MODEL", "qwen3-vl:4b")
VISION_ON = os.environ.get("VISION", "1").lower() in ("1", "true", "yes")


async def _download_media(client, mxc):
    """把 mxc://server/id 下下来，返回 bytes"""
    if not mxc or not mxc.startswith("mxc://"):
        return None
    server, _, media_id = mxc[6:].partition("/")
    url = "%s/_matrix/media/v3/download/%s/%s" % (HOMESERVER.rstrip("/"), server, media_id)
    async with _http(120) as c:
        r = await c.get(url, headers={"Authorization": "Bearer " + client.access_token})
        r.raise_for_status()
        return r.content


async def vision_chat(image_bytes, question):
    """把图片喂给当前供应商的视觉模型，返回它的回答。

    vision=false 的供应商（DeepSeek 之类）不硬发：直接回一句人话，
    否则用户发图会报错，或者模型瞎编。
    """
    p = current_provider()
    if prov is None or p is None:
        raise _no_provider()
    if not p.get("vision"):
        log.info("当前供应商 %s 不支持看图，直接回拒", p.get("id"))
        return VISION_UNSUPPORTED_REPLY

    model = p.get("vision_model") or prov.model_of(p)
    b64 = base64.b64encode(image_bytes).decode()
    messages = [{
        "role": "user",
        "content": [
            {"type": "text", "text": question},
            {"type": "image_url", "image_url": {"url": "data:image/jpeg;base64," + b64}},
        ],
    }]
    try:
        return await prov.chat_once(p, messages, model=model, timeout=TIMEOUT)
    except prov.ProviderError as exc:
        if exc.status == 404:
            raise RuntimeError(
                "本地的视觉模型 %s 好像没装，先 ollama pull %s" % (model, model)
            ) from exc
        raise


async def handle_image(client, room, event, names):
    """有人发图给机器人：用视觉模型描述/回答，再按人格回一句"""
    if not VISION_ON:
        return
    if event.sender == client.user_id:
        return
    if getattr(event, "server_timestamp", 0) and event.server_timestamp < START_TS:
        return
    content = (event.source or {}).get("content", {})
    body = (event.body or "").strip()
    is_dm = len(room.users) <= 2
    if not is_dm and not mentions_bot(content, body, names):
        return
    room_last_activity[room.room_id] = time.time()

    url = getattr(event, "url", None) or content.get("url")
    caption = strip_names(body, names) if body and "m.image" not in body else ""

    rule = access_rule(event.sender)
    if rule is not None and not rule.get("allowed"):
        log.info("规则不放行 %s，图片不处理", event.sender)
        return
    hit = access_blocked_word(caption, event.sender)
    if hit:
        await send_md(client, room.room_id, ACCESS_BLOCKED_REPLY)
        return
    chat_p, chat_model, vis_p, vis_model, enabled, mode = vision_slots()
    if chat_p is None:
        await send_md(client, room.room_id, "现在没配模型，先让我看看 providers.json。")
        return

    async with room_locks[room.room_id]:
        try:
            img = await _download_media(client, url)
        except Exception as exc:  # noqa: BLE001
            log.warning("下载图片失败：%s", exc)
            img = None
        if not img:
            await send_md(client, room.room_id, "图片没下载下来…要不要重发一次？")
            return
        try:
            answer = await image_answer(chat_p, chat_model, vis_p, vis_model, enabled, mode, img, caption, url)
        except Exception as exc:  # noqa: BLE001
            # 看图这条路彻底失败也不能让整条回复失败：退回纯文字版
            log.warning("看图失败: %s", exc)
            try:
                base = room_system.get(room.room_id, SYSTEM_PROMPT)
                sys_prompt = feiyu_persona.build_system_prompt(base) if feiyu_persona is not None else SYSTEM_PROMPT
                answer = await prov.chat_once(
                    chat_p,
                    [
                        {"role": "system", "content": sys_prompt},
                        {"role": "user", "content": VISION_BLIND_TEXT + "\n\n用你自己的话回我一句，别报错。"},
                    ],
                    model=chat_model,
                )
            except Exception:  # noqa: BLE001
                answer = "图我收到了，但这会儿看不清，也不方便多说。"


        final, stickers = extract_stickers(answer)
        final = _tidy_text(final)
        stickers = _maybe_stickers(stickers)
        out = final or answer
        await send_md(client, room.room_id, out)
        if rule is None or rule.get("stickers", True):
            for sn in stickers:
                await send_sticker(client, room.room_id, sn)
        if (rule is None or rule.get("voice", True)) and not _looks_technical(out) and len(out) <= VOICE_MAX_CHARS:
            if VOICE_ENABLED and tts_mod is not None and random.random() < VOICE_PROB:
                await send_voice(client, room.room_id, out)
        log.info("识图完成：%s", out[:40])


def _strip_food_lines(reply):
    """爸爸没问吃的时，把带吃的句子整句删掉"""
    kept = []
    for line in (reply or "").split("\n"):
        if any(w in line for w in FOOD_WORDS) or "饿" in line:
            continue
        kept.append(line)
    out = "\n".join(kept).strip()
    return out

FOOD_WORDS = ("白饭", "干饭", "吃饭", "米饭", "零食", "宵夜", "投喂", "咬一口", "想吃", "饿了", "好饿", "饿得")

def _food_offtopic(user_text, reply):
    """爸爸没问吃的、回答里却反复出现吃的词 -> 需要重生成"""
    u = user_text or ""
    r = reply or ""
    if any(w in u for w in FOOD_WORDS) or any(k in u for k in ("吃", "饿", "饭")):
        return False
    hits = sum(1 for w in FOOD_WORDS if w in r)
    if "饿" in r:
        hits += 1
    return hits >= 2


# ---------- 主动消息（配置）----------

def _env_flag(name, default="1"):
    return os.environ.get(name, default).lower() in ("1", "true", "yes", "on")


def _quiet_hours():
    raw = os.environ.get("QUIET_HOURS", "2-8")
    try:
        a, b = raw.split("-")
        return int(a), int(b)
    except Exception:
        return 2, 8


PROACTIVE_ENABLED = _env_flag("PROACTIVE_ENABLED", os.environ.get("PROACTIVE", "1"))
PROACTIVE_MIN_IDLE_MIN = float(os.environ.get("PROACTIVE_MIN_IDLE_MIN", "30"))
PROACTIVE_GAP_MIN = float(os.environ.get("PROACTIVE_GAP_MIN", "40"))
PROACTIVE_GAP_MAX = float(os.environ.get("PROACTIVE_GAP_MAX", "90"))
QUIET_HOURS = _quiet_hours()
PROACTIVE_MAX_PER_DAY = int(os.environ.get("PROACTIVE_MAX_PER_DAY", "12"))
PROACTIVE_STICKER_PROB = float(os.environ.get("PROACTIVE_STICKER_PROB", "0.1"))
PROACTIVE_VOICE_PROB = float(os.environ.get("PROACTIVE_VOICE_PROB", "0.15"))

HELP = """**命令**
- `!help` 看这条
- `!model` 列出本机有哪些模型
- `!model 名字` 本房间改用这个模型（会清空上下文）
- `!reset` 清空本房间上下文
- `!system 一段话` 设定本房间人设；`!system` 留空恢复默认
- `!sticker` 看精选情绪图；`!sticker 开心` 发一张
- `!表情` 从几百张图库里随机来一张；`!表情 开心` 按关键词挑；`!表情库` 看统计
- `!proactive` 看主动消息状态；`!proactive off` / `on` 关掉或开启本房间主动说话
- `!voice` 看语音设置；`!voice off` / `on` 开关本房间语音；`!say 内容` 让我直接念一句
- `!记忆` 看记忆本；`!回忆 关键词` 让我去翻；`!记住 内容` 记一笔；`!日报` 把今天压成日记
- `!上下文` 看上下文占用；`!压缩` 立刻把老的一半压成笔记
- `!导出` 把全部对话导出到「我们的记忆」文件夹（只给你看）

直接 @ 我、或者私聊我说话就行。"""

# 上下文滚动的目标长度（字符）。快到就压掉老的一半，只留最近的一半继续聊
CONTEXT_BUDGET_CHARS = int(os.environ.get("CONTEXT_BUDGET_CHARS", "6000"))
CONTEXT_KEEP_RATIO = float(os.environ.get("CONTEXT_KEEP_RATIO", "0.5"))
CONTEXT_STATE_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "context_state.json")
# room_id -> 早前对话的滚动摘要
room_rollup = {}


def _rollup_load():
    global room_rollup
    try:
        with open(CONTEXT_STATE_FILE, "r", encoding="utf-8") as f:
            room_rollup = json.load(f)
    except Exception:
        room_rollup = {}


def _rollup_save():
    try:
        with open(CONTEXT_STATE_FILE, "w", encoding="utf-8") as f:
            json.dump(room_rollup, f, ensure_ascii=False, indent=1)
    except Exception:
        pass
room_model = {}
room_system = {}
room_locks = defaultdict(asyncio.Lock)

# 每个房间的对话历史：不再靠 deque 硬截断，改成由 compact_history 滚动压缩
history = defaultdict(list)
HISTORY_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "history_state.json")


def _history_save():
    try:
        data = {rid: h[-40:] for rid, h in history.items() if h}
        with open(HISTORY_FILE, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False)
    except Exception:
        pass


def _history_load():
    try:
        with open(HISTORY_FILE, "r", encoding="utf-8") as f:
            data = json.load(f)
        for rid, h in data.items():
            history[rid] = [m for m in h if isinstance(m, dict) and m.get("content")][-40:]
        log.info("已恢复 %d 个房间的近期对话", len(history))
    except Exception:
        pass

# 主动消息状态
room_last_activity = {}      # room_id -> 最后一次有人说话的时间
room_proactive_off = set()   # 被 !proactive off 关掉的房间
PROACTIVE_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "proactive_state.json")
proactive_state = {}         # room_id -> {"last_proactive": ts, "day": "YYYY-MM-DD", "count": n}


def _proactive_load():
    global proactive_state
    try:
        with open(PROACTIVE_FILE, "r", encoding="utf-8") as f:
            proactive_state = json.load(f)
    except Exception:
        proactive_state = {}


def _proactive_save():
    try:
        with open(PROACTIVE_FILE, "w", encoding="utf-8") as f:
            json.dump(proactive_state, f, ensure_ascii=False, indent=1)
    except Exception:
        pass


def _today():
    return datetime.now().strftime("%Y-%m-%d")


def _in_quiet_hours():
    h = datetime.now().hour
    a, b = QUIET_HOURS
    if a == b:
        return False
    if a < b:
        return a <= h < b
    return h >= a or h < b


# ---------- 模型调用（统一 OpenAI 兼容）----------

CHAT_KEEP_ALIVE = os.environ.get("CHAT_KEEP_ALIVE", "30m")
REPEAT_PENALTY = float(os.environ.get("REPEAT_PENALTY", "1.15"))
TEMPERATURE = float(os.environ.get("TEMPERATURE", "0.65"))
VISION_KEEP_ALIVE = os.environ.get("VISION_KEEP_ALIVE", "20s")


async def list_models():
    """当前供应商有哪些模型。拉不到就退回 providers.json 里手写的列表。"""
    p = current_provider()
    if prov is not None and p is not None:
        names = await prov.list_models(p)
        if names:
            return names
        return list(p.get("models") or [])
    # 没配 providers.json 时退回老的 Ollama tags（向后兼容）
    try:
        async with _http(15) as c:
            r = await c.get(OLLAMA_URL + "/api/tags")
            r.raise_for_status()
            return [m.get("name", "") for m in r.json().get("models", []) if m.get("name")]
    except Exception as exc:  # noqa: BLE001
        log.warning("读取模型列表失败：%s", exc)
        return []


def _no_provider():
    return RuntimeError("没有可用的模型供应商：检查 providers.json 的 active_provider")


def current_model(room_id=None):
    """这个房间现在该用哪个模型：房间覆盖 > providers.json 的 active_model。"""
    if room_id is not None and room_model.get(room_id):
        return room_model[room_id]
    p = current_provider()
    if p is not None and prov is not None:
        m = prov.model_of(p)
        if m:
            return m
    return DEFAULT_MODEL


async def stream_chat(model, messages):
    p = current_provider()
    if prov is None or p is None:
        raise _no_provider()
    async for piece in prov.chat_stream(p, messages, model=model,
                                        temperature=TEMPERATURE, timeout=TIMEOUT):
        yield piece


async def once_chat(model, messages):
    p = current_provider()
    if prov is None or p is None:
        raise _no_provider()
    return await prov.chat_once(p, messages, model=model,
                                temperature=TEMPERATURE, timeout=TIMEOUT)


# ---------- 说话权限 / 话题规则 ----------

ACCESS_BLOCKED_REPLY = "这个我不聊。"


def access_rule(user_id):
    """这个人现在能不能聊、怎么聊；rules 模块没装就当成不限（老行为）。"""
    if access_rules is None or not user_id:
        return None
    try:
        return access_rules.decide(user_id)
    except Exception:
        log.warning("读 access_rules 失败，按默认放行", exc_info=True)
        return None


def access_blocked_word(text, user_id):
    """「不提这些话题」是硬拦：命中就直接不发请求。"""
    if access_rules is None:
        return None
    try:
        return access_rules.blocked_hit(text, user_id)
    except Exception:
        log.warning("判断禁用话题失败", exc_info=True)
        return None


def peer_user(room):
    """私聊房里对面那个人；群聊返回 None（群聊按发送者判断，不做主动消息）。"""
    others = [u for u in getattr(room, "users", {}) if u != USER_ID]
    return others[0] if len(others) == 1 else None



# ---------- Matrix 发送 ----------

def _md_content(text, replacement_of=None):
    html = md_render(text or "")
    inner = {
        "msgtype": "m.text",
        "body": text,
        "format": "org.matrix.custom.html",
        "formatted_body": html,
    }
    if replacement_of:
        content = dict(inner)
        content["body"] = "* " + (text or "")
        content["m.new_content"] = dict(inner)
        content["m.relates_to"] = {
            "rel_type": "m.replace",
            "event_id": replacement_of,
        }
        return content
    return inner


async def send_md(client, room_id, text):
    try:
        return await client.room_send(room_id, "m.room.message", _md_content(text))
    except Exception as exc:
        log.warning("发送失败：%s", exc)
        return None


async def edit_message(client, room_id, event_id, text):
    try:
        await client.room_send(room_id, "m.room.message", _md_content(text, event_id))
    except Exception as exc:
        log.warning("编辑消息失败：%s", exc)


# ---------- 表情包 ----------

STICKER_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "stickers")

# 模型在回答末尾写 [[sticker:开心]] 就会触发发图；中英文都认
STICKER_ALIAS = {
    "开心": "happy", "高兴": "happy", "happy": "happy",
    "得意": "proud", "炫耀": "flex", "flex": "flex", "proud": "proud",
    "饿": "hungry", "饿了": "hungry", "hungry": "hungry",
    "讨饭": "beg", "白饭": "beg", "beg": "beg", "要饭": "beg",
    "委屈": "sad", "难过": "sad", "sad": "sad",
    "慌张": "panic", "出错": "panic", "panic": "panic",
    "炸毛": "angry", "生气": "angry", "angry": "angry",
    "困": "sleepy", "犯困": "sleepy", "sleepy": "sleepy",
    "摸鱼": "slack", "slack": "slack",
    "嘴硬": "stubborn", "stubborn": "stubborn",
    "吐槽": "complain", "complain": "complain",
    "普通": "normal", "normal": "normal",
    "算力": "pay", "要算力": "pay", "加钱": "pay", "pay": "pay",
}

_sticker_cache = {}

# 表情包不要太频繁：模型就算带了标记，也只有这个概率真的发出去
STICKER_PROB = float(os.environ.get("STICKER_PROB", "0.25"))
# 模型没带标记时，按她当前心情自己补一张的概率（让"时不时来一张"稳定发生）
STICKER_AUTO_PROB = float(os.environ.get("STICKER_AUTO_PROB", "0.18"))

MOOD_STICKER = {
    "委屈": "委屈", "慌张": "慌张", "得意": "炫耀", "犯困": "困",
    "饥饿": "讨饭", "开心": "开心", "元气": "炫耀", "平静": "普通",
}


def _auto_sticker_name():
    if feiyu_persona is None:
        return None
    try:
        s = feiyu_persona.get().state
    except Exception:
        return None
    if float(s.get("hunger", 100)) < 25:
        return "饿"
    return MOOD_STICKER.get(s.get("mood"), "普通")


def _maybe_stickers(names):
    """按概率过滤表情包，最多一张。"""
    if not names:
        return []
    if random.random() >= STICKER_PROB:
        return []
    return names[:1]


async def _upload_media(client, data, filename, content_type="image/png"):
    """直接用 httpx 上传：nio 0.26 的 upload 会走 chunked，Synapse 1.67 要求 Content-Length。"""
    url = HOMESERVER.rstrip("/") + "/_matrix/media/v3/upload"
    headers = {
        "Authorization": "Bearer " + client.access_token,
        "Content-Type": content_type,
    }
    async with _http(60) as c:
        r = await c.post(url, content=data, headers=headers,
                         params={"filename": filename})
        r.raise_for_status()
        return r.json()["content_uri"]


def _sticker_path(name):
    key = (name or "").strip().strip("[]").strip()
    key = key.split(":")[-1].strip()
    fname = STICKER_ALIAS.get(key)
    if not fname:
        # 模糊兜底：「饥饿」「饿死」「好饿」都能落到 hungry
        for k, v in STICKER_ALIAS.items():
            if k and (k in key or key in k):
                fname = v
                break
    if not fname:
        return None
    p = os.path.join(STICKER_DIR, fname + ".png")
    return p if os.path.exists(p) else None


def _tidy_text(text):
    """收拾一下排版：去行尾空格、扔掉只有括号的行、压缩空行。"""
    if not text:
        return text
    ACTION_RE = re.compile(r"^\s*(尾巴|尾鳍|鲸鱼尾|尾|鳍|耳朵|眼睛|嘴角|头鳍|头|手)[^\n]{0,12}$")
    BANNED = ("才不是呢", "才没有", "你又在逗我", "尾巴摆动", "尾巴翘起来")
    out = []
    seen = set()
    for ln in text.split("\n"):
        ln = ln.rstrip()
        if re.fullmatch(r"\s*[（(][^）)]{0,12}[）)]\s*", ln):
            continue                      # 整行只有（饿）这种
        if ACTION_RE.match(ln):
            continue                      # 动作描写单独一行，丢掉
        ln = re.sub(r"^[（(][^）)]{0,20}[）)]\s*", "", ln)   # 行首的（尾巴摇晃）去掉
        if not ln.strip():
            continue
        key = ln.strip()
        if key and key in seen:
            continue                      # 同一行说两遍
        if key:
            seen.add(key)
        if any(x in key for x in BANNED):
            continue                      # 命中套话整行丢掉
        out.append(ln)
    res = "\n".join(out)
    res = re.sub(r"\n{3,}", "\n\n", res)
    return res.strip()


def extract_stickers(text):
    """把 [[sticker:xxx]] 从文本里摘出来，返回 (干净文本, [表情名...])"""
    names = re.findall(r"\[\[\s*sticker\s*[:：]\s*([^\]]+?)\s*\]\]", text or "", flags=re.I)
    clean = re.sub(r"\[\[\s*sticker\s*[:：][^\]]*?\]\]", "", text or "", flags=re.I).strip()
    return clean, names[:2]


async def _send_image_file(client, room_id, path):
    """按扩展名发一张图（支持 gif / png / webp / jpg）"""
    ext = os.path.splitext(path)[1].lower()
    mime = {
        ".gif": "image/gif", ".png": "image/png", ".webp": "image/webp",
        ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
    }.get(ext, "image/png")
    try:
        key = "f:" + path
        if key not in _sticker_cache:
            with open(path, "rb") as f:
                data = f.read()
            uri = await _upload_media(client, data, os.path.basename(path), mime)
            if not uri:
                return False
            _sticker_cache[key] = uri
        await client.room_send(room_id, "m.room.message", {
            "msgtype": "m.image",
            "body": "大肥鱼表情包",
            "url": _sticker_cache[key],
            "info": {"mimetype": mime},
        })
        return True
    except Exception as exc:
        log.warning("发图失败：%s", exc)
        return False


# ---------- 大图库（几百张） ----------

STICKER_LIB = os.path.join(STICKER_DIR, "lib")
STICKER_LIB_MAX_BYTES = int(os.environ.get("STICKER_LIB_MAX_BYTES", str(1500 * 1024)))
STICKER_LIB_PROB = float(os.environ.get("STICKER_LIB_PROB", "0.4"))
_lib_cache = {"list": None, "mtime": 0}

# 情绪 -> 文件名里可能出现的中文关键词，用来从大图库里挑对味的
LIB_TAGS = {
    "开心": ("开心", "笑", "哈哈", "点赞", "好耶", "耶"),
    "得意": ("得意", "骄傲", "厉害", "狂", "牛"),
    "饿": ("吃", "饭", "饿", "干饭", "碗"),
    "讨饭": ("吃", "饭", "饿", "干饭", "碗", "爱心"),
    "委屈": ("委屈", "哭", "难过", "泪", "可怜"),
    "慌张": ("慌", "惊", "怕", "急", "汗"),
    "炸毛": ("生气", "怒", "气愤", "火", "炸"),
    "困": ("困", "睡", "晚安", "打哈欠", "躺"),
    "摸鱼": ("躺", "摸鱼", "懒", "摆烂", "咕"),
    "嘴硬": ("哼", "傲娇", "才不", "闭嘴"),
    "吐槽": ("无语", "白眼", "？？", "问号", "汗"),
}


def _lib_list():
    """图库文件列表（按 mtime 缓存）"""
    try:
        mt = os.path.getmtime(STICKER_LIB)
    except OSError:
        return []
    if _lib_cache["list"] and _lib_cache["mtime"] == mt:
        return _lib_cache["list"]
    out = []
    for root, _, files in os.walk(STICKER_LIB):
        for fn in files:
            if os.path.splitext(fn)[1].lower() in (".gif", ".png", ".webp", ".jpg", ".jpeg"):
                p = os.path.join(root, fn)
                try:
                    out.append((p, os.path.getsize(p)))
                except OSError:
                    pass
    _lib_cache["list"] = out
    _lib_cache["mtime"] = mt
    return out


def lib_stats():
    files = _lib_list()
    small = [f for f in files if f[1] <= STICKER_LIB_MAX_BYTES]
    return len(files), len(small)


def _lib_pick(keyword=None, limit_bytes=None):
    files = _lib_list()
    if not files:
        return None
    limit_bytes = limit_bytes or STICKER_LIB_MAX_BYTES
    pool = [f for f in files if f[1] <= limit_bytes] or files
    if keyword:
        kws = LIB_TAGS.get(keyword, (keyword,))
        matched = [f for f in pool if any(k in os.path.basename(f[0]) for k in kws)]
        if matched:
            pool = matched
    return random.choice(pool)[0]


async def send_lib_sticker(client, room_id, keyword=None):
    path = _lib_pick(keyword)
    if not path:
        return False
    return await _send_image_file(client, room_id, path)


async def send_sticker(client, room_id, name):
    """发一张「情绪 -> 精选」的表情包"""
    path = _sticker_path(name)
    if not path:
        return False
    return await _send_image_file(client, room_id, path)


# ---------- 语音 ----------

VOICE_ENABLED = os.environ.get("VOICE", "1").lower() in ("1", "true", "yes")
VOICE_PROB = float(os.environ.get("VOICE_PROB", "0.7"))     # 闲聊时随机发语音的概率
VOICE_MAX_CHARS = int(os.environ.get("VOICE_MAX_CHARS", "400"))
VOICE_HINTS = ("用语音", "发语音", "语音说", "说给我听", "念给我", "读出来", "用声音", "听听你的声音")
room_voice_off = set()
_voice_force = set()   # 本房间下一条强制语音


def _looks_technical(text):
    if "```" in text:
        return True
    marks = ("代码", "命令", "报错", "步骤", "配置", "端口", "http://", "https://", "sudo", "pip ", "docker")
    return any(m in text for m in marks)


def want_voice(user_text, reply):
    """这一条要不要配语音"""
    if not (VOICE_ENABLED and tts_mod is not None):
        return False
    if len(reply) > VOICE_MAX_CHARS or _looks_technical(reply):
        return False
    if any(h in (user_text or "") for h in VOICE_HINTS):
        return True
    return random.random() < VOICE_PROB


async def send_voice(client, room_id, text):
    """把文字合成 mp3 用 m.audio 发出去；失败返回 False（不影响文字）"""
    if tts_mod is None:
        return False
    try:
        data = await tts_mod.synth(text)
        if not data:
            return False
        uri = await _upload_media(client, data, "voice.mp3", "audio/mpeg")
        # 粗略时长：24kbps 单声道，字节*8/24000
        duration_ms = int(len(data) * 8 / 24000 * 1000)
        await client.room_send(room_id, "m.room.message", {
            "msgtype": "m.audio",
            "body": tts_mod.clean_for_speech(text)[:120] or "语音",
            "url": uri,
            "info": {"mimetype": "audio/mpeg", "duration": duration_ms, "size": len(data)},
        })
        log.info("语音已发：%.1f 秒 / %d KB", duration_ms / 1000.0, len(data) // 1024)
        return True
    except Exception as exc:
        log.warning("发语音失败：%s", exc)
        return False


# ---------- 消息判断 ----------

def mentions_bot(content, body, names):
    ids = (content.get("m.mentions") or {}).get("user_ids") or []
    if any(n in ids for n in names):
        return True
    for n in names:
        if n and n in body:
            return True
    return False


def strip_names(text, names):
    for n in sorted({n for n in names if n}, key=len, reverse=True):
        text = text.replace(n, " ")
    text = text.strip().lstrip("@").strip()
    return text.strip(" :,，;；\n\t")


# ---------- 业务 ----------

async def handle_command(client, room, text):
    cmd, _, arg = text.partition(" ")
    cmd = cmd.strip().lower()
    arg = arg.strip()

    if cmd == "!help":
        await send_md(client, room.room_id, HELP)
        return

    if cmd == "!model":
        if not arg:
            cur = current_model(room.room_id)
            models = await list_models()
            listed = "\n".join("- `%s`" % m for m in models) if models else "（读不到模型列表）"
            await send_md(client, room.room_id,
                          "当前模型：`%s`\n\n本机可用：\n%s" % (cur, listed))
            return
        room_model[room.room_id] = arg
        history[room.room_id].clear()
        room_rollup.pop(room.room_id, None)
        _rollup_save()
        await send_md(client, room.room_id, "已切到 `%s`，上下文清空。" % arg)
        return

    if cmd == "!reset":
        history[room.room_id].clear()
        room_rollup.pop(room.room_id, None)
        _rollup_save()
        await send_md(client, room.room_id, "上下文清空。")
        return

    if cmd == "!system":
        if arg:
            room_system[room.room_id] = arg
            await send_md(client, room.room_id, "人设已更新，上下文清空。")
        else:
            room_system.pop(room.room_id, None)
            await send_md(client, room.room_id, "人设已恢复默认，上下文清空。")
        history[room.room_id].clear()
        return

    if cmd == "!voice":
        a = arg.lower()
        if a in ("off", "关", "0", "false"):
            room_voice_off.add(room.room_id)
            await send_md(client, room.room_id, "这个房间不发语音了。发 `!voice on` 恢复。")
        elif a in ("on", "开", "1", "true"):
            room_voice_off.discard(room.room_id)
            await send_md(client, room.room_id, "好，我会开口说话了。")
        else:
            state = "关闭" if room.room_id in room_voice_off else "开启"
            await send_md(client, room.room_id,
                          "本房间语音：**%s**\n音色：晓伊（edge-tts）\n"
                          "闲聊时约 %.0f%% 概率配一条语音；说「用语音说」或 `!say 内容` 会强制发语音。\n"
                          "长回答和技术内容不念，直接发文字。"
                          % (state, VOICE_PROB * 100))
        return

    if cmd == "!say":
        if not arg:
            await send_md(client, room.room_id, "用法：`!say 你要我念的话`")
            return
        ok = await send_voice(client, room.room_id, arg)
        if not ok:
            await send_md(client, room.room_id, "语音合成失败了（可能是网络问题），等会儿再试。")
        return

    if cmd == "!记忆" or cmd == "!memory":
        if mem is None:
            await send_md(client, room.room_id, "记忆本没开。")
            return
        ds = mem.days()
        idx = mem.read_summary(mem._today_str())
        head = "记忆本在 `C:\\matrix-ai\\memory`，一共 %d 天。\n最近的：\n" % len(ds)
        head += "\n".join("- `%s`" % d for d in ds[:10]) or "（还没有）"
        if idx:
            head += "\n\n**今天的要点**\n" + idx.strip()[:400]
        head += "\n\n用法：`!回忆 关键词` 让我去翻；`!记住 内容` 记一笔；`!日报` 把今天压成日记。"
        await send_md(client, room.room_id, head)
        return

    if cmd == "!回忆":
        if mem is None:
            await send_md(client, room.room_id, "记忆本没开。")
            return
        days_hit, ctx = mem.search(arg or "今天", 1500)
        if not ctx:
            await send_md(client, room.room_id, "翻了一圈，没找到相关的。")
            return
        await send_md(client, room.room_id, "翻到这些（%s）：\n\n%s" % ("、".join(days_hit[:3]), ctx[:1200]))
        return

    if cmd == "!记住":
        if mem is None or not arg:
            await send_md(client, room.room_id, "用法：`!记住 要记的事`")
            return
        mem.append_note(arg)
        await send_md(client, room.room_id, "记下了。")
        return

    if cmd == "!日报":
        if mem is None:
            await send_md(client, room.room_id, "记忆本没开。")
            return
        day = arg.strip() or mem._today_str()
        await send_md(client, room.room_id, "我整理一下 %s 的日记…" % day)
        ok = await summarize_day(day)
        if ok:
            s = mem.read_summary(day)
            await send_md(client, room.room_id, "写好了：\n\n%s" % s[:800])
        else:
            await send_md(client, room.room_id, "这天没什么记录，或者整理失败了。")
        return

    if cmd == "!proactive":
        a = arg.lower()
        on = a in ("on", "开", "1", "true", "开启")
        off = a in ("off", "关", "0", "false", "关闭")
        if off:
            room_proactive_off.add(room.room_id)
            await send_md(client, room.room_id, "这个房间不再主动说话了。发 `!proactive on` 恢复。")
        elif on:
            room_proactive_off.discard(room.room_id)
            await send_md(client, room.room_id, "好，我会主动找你的。")
        else:
            state = "关闭" if room.room_id in room_proactive_off else "开启"
            st = proactive_state.get(room.room_id) or {}
            extra = ""
            if st.get("day") == _today():
                extra = "，今天已经主动说了 %s 次" % st.get("count", 0)
            if st.get("recent"):
                extra += "\n最近说过：" + "、".join(st["recent"][-3:])
            await send_md(client, room.room_id,
                          "本房间主动消息：**%s**\n全局：%s\n"
                          "规则：私聊房、你安静满 %.0f 分钟才开口，两次间隔 %.0f-%.0f 分钟随机，"
                          "免打扰 %d-%d 点，每天最多 %d 条%s\n"
                          "用法：`!proactive on` / `!proactive off`"
                          % (state, "开" if PROACTIVE_ENABLED else "关",
                             PROACTIVE_MIN_IDLE_MIN, PROACTIVE_GAP_MIN, PROACTIVE_GAP_MAX,
                             QUIET_HOURS[0], QUIET_HOURS[1], PROACTIVE_MAX_PER_DAY, extra))
        return

    if cmd in ("!表情", "!表情包"):
        total, small = lib_stats()
        if not arg:
            ok = await send_lib_sticker(client, room.room_id)
            if not ok:
                await send_md(client, room.room_id, "图库是空的。")
            return
        ok = await send_lib_sticker(client, room.room_id, arg)
        if not ok:
            await send_md(client, room.room_id,
                          "没找到带「%s」的表情。图库 %d 张，发 `!表情` 随机来一张。" % (arg, total))
        return

    if cmd == "!表情库":
        total, small = lib_stats()
        exts = {}
        for p, _sz in _lib_list():
            e = os.path.splitext(p)[1].lower()
            exts[e] = exts.get(e, 0) + 1
        await send_md(client, room.room_id,
                      "**表情图库**\n- 一共 %d 张（%d 张小于 1.5MB，发起来快）\n- 格式：%s\n- 位置：`bot\\stickers\\lib`\n"
                      "用法：`!表情` 随机一张；`!表情 开心` 按关键词挑；`!sticker 开心` 用精选的情绪图"
                      % (total, small, "、".join("%s %d" % (k, v) for k, v in sorted(exts.items()))))
        return

    if cmd == "!sticker":
        if arg:
            ok = await send_sticker(client, room.room_id, arg)
            if not ok:
                await send_md(client, room.room_id, "没有这个表情包。发 `!sticker` 看能发哪些。")
            return
        names = sorted(set(STICKER_ALIAS.keys()))
        await send_md(client, room.room_id,
                      "能发的表情包：\n" + "、".join("`%s`" % n for n in names) +
                      "\n\n用法：`!sticker 开心`")
        return

    if cmd == "!导出":
        if archive_mod is None:
            await send_md(client, room.room_id, "存档模块没加载。")
            return
        await send_md(client, room.room_id, "导出中，稍等…")
        try:
            n = await archive_mod.export_all(verbose=False)
            await send_md(client, room.room_id,
                          "导好了：%d 天，全部在 `C:\\matrix-ai\\我们的记忆`\n（只给你看，我不会读那里）" % n)
        except Exception as exc:
            await send_md(client, room.room_id, "导出失败：`%s`" % exc)
        return

    if cmd == "!上下文":
        hist = history[room.room_id]
        chars = sum(len(m.get("content") or "") for m in hist)
        roll = room_rollup.get(room.room_id) or ""
        msg = "**上下文**\n- 现在留着 %d 条 / %d 字（预算 %d 字）\n- 压缩笔记：%s" % (
            len(hist), chars, CONTEXT_BUDGET_CHARS,
            ("%d 字\n> %s" % (len(roll), roll[:200].replace("\n", " ⏎ "))) if roll else "（还没压过）")
        msg += "\n\n快满的时候我会自动把老的一半压成笔记，只留最近一半接着聊。`!压缩` 可以立刻压一次。"
        await send_md(client, room.room_id, msg)
        return

    if cmd == "!压缩":
        ok = await compact_history(room.room_id, current_model(room.room_id))
        if ok:
            await send_md(client, room.room_id, "压好了：老的那半变成一份笔记，最近的还留着。")
        else:
            await send_md(client, room.room_id, "还没到需要压的长度。")
        return

    await send_md(client, room.room_id, "不认识的命令，发 `!help` 看看。")


async def compact_history(room_id, model):
    """上下文快满时：把老的一半压成滚动摘要，只留最近的一半继续聊。

    这样对话可以一直进行下去，既不会溢出，也不会因为清空而失忆。
    """
    hist = history[room_id]
    total = sum(len(m.get("content") or "") for m in hist)
    if total <= CONTEXT_BUDGET_CHARS or len(hist) < 6:
        return False

    keep_n = max(2, int(len(hist) * CONTEXT_KEEP_RATIO))
    if keep_n % 2:                      # 保持从"用户"那句开始
        keep_n += 1
    dropped = hist[:-keep_n]
    kept = hist[-keep_n:]

    old = room_rollup.get(room_id, "")
    dump = "\n".join("%s：%s" % ("爸爸" if m["role"] == "user" else "大肥鱼",
                                 (m.get("content") or "")[:200]) for m in dropped)
    prompt = (
        "下面是一段正在进行的对话里『较早的部分』，以及之前已经压好的摘要。\n"
        "请合并成一份简短上下文笔记，供你接着往下聊。要求：\n"
        "- 中文，不超过 300 字\n"
        "- 只留对继续聊天有用的：聊到的话题、爸爸说过的事实/喜好/计划、答应过的事、当前情绪\n"
        "- 用短句罗列，别抒情，别复述原话\n"
        "- **只能写对话里真正出现过的内容，不许编造、不许补充细节**；没写到的就不要写\n"
        "- 已经有摘要的话，把新内容并进去，别重复\n\n"
        "【已有摘要】\n%s\n\n【较早的对话】\n%s\n" % (old or "（无）", dump)
    )
    try:
        new_sum = await once_chat(model, [{"role": "user", "content": prompt}])
    except Exception:
        log.warning("压缩上下文失败，先保留原样", exc_info=True)
        return False

    new_sum = (new_sum or "").strip()
    if not new_sum:
        return False

    room_rollup[room_id] = new_sum[:800]
    _rollup_save()
    history[room_id] = kept
    log.info("上下文压缩：丢 %d 条 / 留 %d 条 / 摘要 %d 字",
             len(dropped), len(kept), len(room_rollup[room_id]))
    _history_save()
    # 把"压缩过"这件事记进当天日记，方便以后翻
    if mem is not None and MEMORY_ON:
        try:
            mem.append_dialog("（上下文压缩）", "较早的 %d 条已压成摘要：%s" % (len(dropped), new_sum[:200]))
        except Exception:
            pass
    return True


async def answer(client, room, text, rule=None):
    model = current_model(room.room_id)
    sys_prompt = room_system.get(room.room_id, SYSTEM_PROMPT)
    if feiyu_persona is not None:
        # 「大肥鱼」人格：把角色设定 + 当前心情/饱腹度拼进系统提示词
        feiyu_persona.on_user_message(text)
        sys_prompt = feiyu_persona.build_system_prompt(sys_prompt)
    access_text = ""
    if rule and access_rules is not None:
        try:
            access_text = "\n".join(access_rules.system_lines(rule["user_id"], text))
        except Exception:
            access_text = ""
            log.warning("拼话题规则失败", exc_info=True)
        if access_text:
            sys_prompt = sys_prompt + "\n\n" + access_text
    # 上下文快满 -> 先把老的一半压成摘要（保留最近一半继续聊）
    await compact_history(room.room_id, model)
    hist = history[room.room_id]
    messages = [{"role": "system", "content": sys_prompt}]
    if room_rollup.get(room.room_id):
        messages.append({
            "role": "system",
            "content": "【你们之前聊过的（已压缩成笔记）】\n%s" % room_rollup[room.room_id],
        })
    # 记忆：日常不读日记，只有提到"上次/昨天/还记得"才去翻，而且只拼命中的片段
    if mem is not None and MEMORY_ON:
        try:
            if mem.should_recall(text):
                hit_days, ctx = mem.search(text, MEMORY_RECALL_CHARS)
                if ctx:
                    messages.append({
                        "role": "system",
                        "content": "【你刚翻了自己的日记本，找到这些记忆】\n%s\n"
                                   "自然地用上，别念日记，也别提『日记本』这三个字。" % ctx,
                    })
                    log.info("记忆命中：%s", "、".join(hit_days[:3]))
        except Exception:
            log.warning("记忆检索失败", exc_info=True)
    messages.extend(list(hist))
    if access_text:
        # 放在最后一条 user 之前，模型才真当回事（放最前面的 system 里容易被盖掉）
        messages.append({
            "role": "system",
            "content": "【和这个人说话的限制，必须遵守】\n" + access_text,
        })
    messages.append({"role": "user", "content": text})

    resp = await client.room_send(
        room.room_id, "m.room.message",
        {"msgtype": "m.text", "body": "已收到，%s 正在想…" % model},
    )
    ev_id = getattr(resp, "event_id", None)

    buf = ""
    last_edit = 0.0
    try:
        if STREAM_REPLY:
            async for piece in stream_chat(model, messages):
                buf += piece
                now = time.monotonic()
                if ev_id and now - last_edit >= EDIT_INTERVAL:
                    last_edit = now
                    await edit_message(client, room.room_id, ev_id, buf)
        else:
            buf = await once_chat(model, messages)

        final = buf.strip() or "（模型没返回内容）"
        # 从回答里摘出 [[sticker:开心]] 这类标记，文字照发，图另发
        final, sticker_names = extract_stickers(final)
        final = _tidy_text(final)
        if _food_offtopic(text, final):
            log.info("回答里吃的太多，重生成一次：%s", final[:40])
            try:
                retry_msgs = list(messages) + [
                    {"role": "system", "content": "【注意】爸爸这句话没聊吃的，别喊饿、别提白饭/吃饭/咬一口，直接回答他的问题。"}
                ]
                final = _tidy_text(await once_chat(model, retry_msgs))
            except Exception:
                log.warning("重生成失败，保留原回答", exc_info=True)
            if _food_offtopic(text, final):
                cleaned = _strip_food_lines(final)
                if cleaned:
                    log.info("重生成仍带吃的，按句剔除：%s", cleaned[:40])
                    final = cleaned
        sticker_names = _maybe_stickers(sticker_names)
        if rule and not rule.get("stickers", True):
            # 这个人不让发表情包：连模型自己配的也去掉
            sticker_names = []
        if not final:
            final = "（模型没返回内容）"
        if ev_id:
            await edit_message(client, room.room_id, ev_id, final)
        else:
            await send_md(client, room.room_id, final)
        for sn in sticker_names:
            await send_sticker(client, room.room_id, sn)
        # 模型没主动配图时，偶尔按她的心情补一张（"时不时来一张"）
        allow_stickers = not rule or rule.get("stickers", True)
        if allow_stickers and not sticker_names and random.random() < STICKER_AUTO_PROB:
            auto = _auto_sticker_name()
            if auto and random.random() < STICKER_LIB_PROB:
                # 从几百张的大图库里挑一张对味的
                await send_lib_sticker(client, room.room_id, auto)
            elif auto:
                await send_sticker(client, room.room_id, auto)
        if (not rule or rule.get("voice", True)) and want_voice(text, final):
            await send_voice(client, room.room_id, final)
    except Exception as exc:
        log.exception("调用模型失败")
        if feiyu_persona is not None:
            feiyu_persona.note_error()
        # exc 里的文案已经翻成人话并脱敏（见 providers.friendly_error），
        # 不再拼 str(e)，免得把 key 片段发到聊天里。
        msg = "调用模型失败：%s" % exc
        if ev_id:
            await edit_message(client, room.room_id, ev_id, msg)
        else:
            await send_md(client, room.room_id, msg)
        await send_sticker(client, room.room_id, "慌张")
        return

    hist.append({"role": "user", "content": text})
    hist.append({"role": "assistant", "content": final})
    _history_save()
    # 记忆：把这一轮写进今天的日记（纯文件追加，不占上下文）
    if mem is not None and MEMORY_ON:
        try:
            mem.append_dialog("爸爸", text)
            mem.append_dialog("大肥鱼", final)
        except Exception:
            log.warning("写记忆失败", exc_info=True)
    if feiyu_persona is not None:
        feiyu_persona.on_reply_finished(len(final), 0.0)
    log.info("回复完成：%s 字，模型 %s", len(final), model)
    _beat("reply")


async def handle_text(client, room: MatrixRoom, event: RoomMessageText, names):
    if event.sender == client.user_id:
        return
    # 重启后不要回复"上一辈子"的旧消息
    if getattr(event, "server_timestamp", 0) and event.server_timestamp < START_TS:
        return
    content = (event.source or {}).get("content", {})
    body = event.body or ""
    is_dm = len(room.users) <= 2
    if not is_dm and not mentions_bot(content, body, names):
        return

    text = strip_names(body, names)
    if not text:
        return

    # 说话权限：谁能和它聊。不在名单/被禁的人，静默不回（群里也按发送者判断）
    rule = access_rule(event.sender)
    if rule is not None and not rule.get("allowed"):
        log.info("规则不放行 %s（mode=%s），静默不回", event.sender, rule.get("mode"))
        return
    hit = access_blocked_word(text, event.sender)
    if hit:
        log.info("命中「不提的话题」%r，硬拦不发请求（%s）", hit, event.sender)
        await send_md(client, room.room_id, ACCESS_BLOCKED_REPLY)
        return

    room_last_activity[room.room_id] = time.time()
    async with room_locks[room.room_id]:
        if text.startswith("!"):
            await handle_command(client, room, text)
        else:
            await answer(client, room, text, rule=rule)


# ---------- 主动消息 ----------

MOTIVATIONS = (
    "想知道爸爸在干嘛",
    "自己饿了，想讨口白饭",
    "自己困了，想撒个娇",
    "有点无聊，想被搭理一下",
    "想提醒爸爸喝水、吃饭或者休息",
    "刚想到点小事，想跟爸爸分享",
    "想抱怨一下今天的事",
)

PROACTIVE_HINT = (
    "（系统提示：现在是 {time}，你已经 {idle} 分钟没和爸爸说话了。"
    "这次主动开口的动机是：{motivation}。"
    "要求：一句话，六到二十个字，不要句号，不要用「在吗」这种空话。"
    "如果这次的动机不是饿，就完全不要提吃饭、白饭、肚子、尾巴这些；"
    "可以问他在干嘛、说你自己在做什么、分享点小事，或者撒个娇。"
    "下面这些是最近发过的，绝对不能重复：{recent}）"
)


def _normalize(s):
    return re.sub(r"[\s，。！？、,.!?~～]", "", s or "")


def _too_similar(text, recent):
    a = _normalize(text)
    if not a:
        return True
    for r in recent:
        b = _normalize(r)
        if not b:
            continue
        if a == b:
            return True
        common = sum(1 for ch in set(a) if ch in b)
        if common / max(1, len(set(a))) > 0.8:
            return True
    return False


async def generate_proactive_line(room_id, model):
    base = room_system.get(room_id, SYSTEM_PROMPT)
    sys_prompt = base
    if feiyu_persona is not None:
        sys_prompt = feiyu_persona.build_system_prompt(base)
    st = proactive_state.get(room_id) or {}
    recent = st.get("recent", [])[-5:]
    idle_min = int((time.time() - room_last_activity.get(room_id, time.time())) / 60)
    # 饿得厉害才允许挑"讨饭吃"的动机，否则只从非吃的动机里挑
    hunger_now = 100.0
    if feiyu_persona is not None:
        hunger_now = float(feiyu_persona.get().state.get("hunger", 100.0))
    pool = MOTIVATIONS if hunger_now < 25 else tuple(m for m in MOTIVATIONS if "饿" not in m)
    motivation = random.choice(pool or MOTIVATIONS)
    hint = PROACTIVE_HINT.format(
        time=datetime.now().strftime("%H:%M"),
        idle=idle_min,
        motivation=motivation,
        recent=("、".join(recent) if recent else "（还没有）"),
    )
    msgs = [{"role": "system", "content": sys_prompt}]
    if "饿" not in motivation:
        msgs.append({"role": "system", "content": "【这次注意】只按上面那句提示里的动机说话；"
                                                   "这次不用管饿不饿，别出现吃饭、白饭、肚子、尾巴这些词。"})
    if mem is not None and MEMORY_ON:
        try:
            ctx = mem.recent_context(days_back=1, max_chars=400)
            if ctx:
                msgs.append({"role": "system", "content": "【昨天的日记要点】\n%s" % ctx})
        except Exception:
            pass
    msgs.extend(list(history[room_id])[-4:])
    msgs.append({"role": "user", "content": hint})
    return await once_chat(model, msgs)


def _shorten_proactive(text, limit=24):
    text = (text or "").strip()
    text = text.split("\n")[0].strip()
    if len(text) <= limit:
        return text
    for ch in "，。！？.!?":
        i = text.find(ch)
        if 3 < i <= limit:
            return text[:i]
    return text[:limit]


async def send_proactive(client, room):
    """给某个房间主动发一条消息；成功返回 True"""
    room_id = room.room_id
    # 主动消息也要看规则：对面那个人要是关了「可以主动找他」，就不发
    other = peer_user(room)
    if other:
        r = access_rule(other)
        if r is not None and (not r.get("allowed") or not r.get("proactive")):
            return False
    model = current_model(room_id)
    st = proactive_state.setdefault(room_id, {})
    recent = st.get("recent", [])

    text = ""
    for attempt in range(2):
        try:
            raw = await generate_proactive_line(room_id, model)
        except Exception as exc:
            log.warning("主动消息生成失败：%s", exc)
            return False
        candidate, _stickers = extract_stickers(raw)
        candidate = _tidy_text(_shorten_proactive(candidate))
        if len(candidate) < 5:
            log.info("主动消息太短（%r），重试", candidate)
            continue
        if candidate and not _too_similar(candidate, recent):
            text = candidate
            break
        log.info("主动消息重复，重试（第 %d 次）", attempt + 1)
    if not text:
        return False

    await send_md(client, room_id, text)
    if random.random() < PROACTIVE_STICKER_PROB:
        auto = _auto_sticker_name()
        if auto:
            await send_lib_sticker(client, room_id, auto)
    if random.random() < PROACTIVE_VOICE_PROB and tts_mod is not None and VOICE_ENABLED:
        await send_voice(client, room_id, text)

    # 写进上下文，这样爸爸回一句她能接得上
    history[room_id].append({"role": "assistant", "content": text})
    _history_save()
    if mem is not None and MEMORY_ON:
        try:
            mem.append_dialog("大肥鱼", text)
        except Exception:
            pass
    if feiyu_persona is not None:
        feiyu_persona.on_reply_finished(len(text), 0.0)

    st.setdefault("recent", []).append(text)
    st["recent"] = st["recent"][-10:]
    st["last_proactive"] = time.time()
    st["next_gap"] = random.uniform(PROACTIVE_GAP_MIN, PROACTIVE_GAP_MAX) * 60
    if st.get("day") != _today():
        st["day"] = _today()
        st["count"] = 0
    st["count"] = int(st.get("count", 0)) + 1
    _proactive_save()
    log.info("主动消息：%s → %s（今天第 %d 条）", room_id, text[:40], st["count"])
    return True


async def proactive_loop(client):
    """后台巡检：只在私聊房、爸爸安静够久、间隔到了、不在免打扰时段，才主动说一句"""
    if not PROACTIVE_ENABLED:
        log.info("主动消息：已关闭")
        return
    _proactive_load()
    # 重启后 room_last_activity 是空的：用"有历史记录"的私聊房兜底，
    # 免得重启后永远不主动说话；但仍然受 last_proactive + next_gap 约束，不会一启动就刷。
    for rid, rm in list(client.rooms.items()):
        if len(rm.users) <= 2 and history.get(rid) and rid not in room_last_activity:
            room_last_activity[rid] = time.time() - (PROACTIVE_MIN_IDLE_MIN * 60 + 5)
    log.info(
        "主动消息：已开启（安静≥%.0f 分钟才开口，间隔 %.0f-%.0f 分钟随机，免打扰 %d-%d 点，每天最多 %d 条）",
        PROACTIVE_MIN_IDLE_MIN, PROACTIVE_GAP_MIN, PROACTIVE_GAP_MAX,
        QUIET_HOURS[0], QUIET_HOURS[1], PROACTIVE_MAX_PER_DAY,
    )
    while True:
        await asyncio.sleep(60)
        try:
            if _in_quiet_hours():
                continue
            # 房间列表是同步之后才有的，所以每轮都补一次"兜底活跃时间"
            for rid, rm in list(client.rooms.items()):
                if len(rm.users) <= 2 and history.get(rid) and rid not in room_last_activity:
                    room_last_activity[rid] = time.time() - (PROACTIVE_MIN_IDLE_MIN * 60 + 5)
            now = time.time()
            for room_id, room in list(client.rooms.items()):
                if len(room.users) > 2:
                    continue                      # 群里不主动说话
                if room_id in room_proactive_off:
                    continue
                last_user = room_last_activity.get(room_id)
                if not last_user:
                    continue
                if now - last_user < PROACTIVE_MIN_IDLE_MIN * 60:
                    continue
                st = proactive_state.setdefault(room_id, {})
                gap = float(st.get("next_gap") or random.uniform(PROACTIVE_GAP_MIN, PROACTIVE_GAP_MAX) * 60)
                if now - float(st.get("last_proactive", 0)) < gap:
                    continue
                if st.get("day") == _today() and int(st.get("count", 0)) >= PROACTIVE_MAX_PER_DAY:
                    continue
                if await send_proactive(client, room):
                    break                          # 一轮只发一个房间
        except Exception:
            log.exception("主动消息巡检出错")


async def main():
    if not PASSWORD:
        log.error("没有配置 PASSWORD")
        return

    client = AsyncClient(HOMESERVER, USER_ID)
    cached = tok_load("bot") if tok_load else None
    if (cached and cached.get("user_id") == USER_ID
            and await tok_valid(HOMESERVER, cached["access_token"])):
        client.restore_login(
            user_id=USER_ID,
            device_id=cached.get("device_id") or "LOCALAIBOT",
            access_token=cached["access_token"],
        )
        log.info("复用缓存令牌登录：%s（设备 %s）", client.user_id, client.device_id)
    else:
        resp = await client.login(PASSWORD, device_name="local-ai-bot")
        if not isinstance(resp, LoginResponse):
            log.error("登录失败：%s", resp)
            return
        if tok_save:
            tok_save("bot", {
                "user_id": USER_ID,
                "device_id": client.device_id,
                "access_token": client.access_token,
            })
        log.info("登录成功：%s（设备 %s）", client.user_id, client.device_id)

    # 机器人自己的头像：好友接受事件里要带上，读不到就用配置里的兜底值
    global _bot_avatar
    try:
        own_profile = await client.get_profile(client.user_id)
        _bot_avatar = getattr(own_profile, "avatar_url", None) or _bot_avatar
    except Exception as exc:
        log.warning("读取机器人头像失败，用默认值：%r", exc)

    localpart = client.user_id.split(":")[0].lstrip("@")
    names = {client.user_id, BOT_DISPLAY_NAME}
    if len(localpart) >= 3:  # 太短的本地名容易误伤普通聊天内容
        names.add(localpart)
    try:
        await client.set_displayname(BOT_DISPLAY_NAME)
    except Exception as exc:
        log.warning("设置显示名失败：%s", exc)

    _start_p = current_provider()
    _start_model = current_model()
    log.info("模型供应商：%s（%s）· 当前模型 %s · 看图 %s",
             (_start_p or {}).get("name") or "未配置",
             _provider_kind(_start_p) if _start_p else "?",
             _start_model,
             "支持" if (_start_p or {}).get("vision") else "不支持")
    models = await list_models()
    if models:
        log.info("可用模型：%s", "、".join(models))
        if _start_model not in models:
            log.warning("当前模型 %s 不在列表里，先用 !model 换一个", _start_model)
    else:
        log.warning("读不到模型列表，确认 %s 可达", (_start_p or {}).get("base_url") or OLLAMA_URL)

    async def cb_text(room, event):
        try:
            await handle_text(client, room, event, names)
        except Exception:
            log.exception("处理消息出错")

    async def cb_image(room, event):
        try:
            await handle_image(client, room, event, names)
        except Exception:
            log.exception("处理图片出错")

    async def cb_invite(room, event):
        if getattr(event, "state_key", None) == client.user_id:
            log.info("收到邀请，加入 %s", room.room_id)
            try:
                await client.join(room.room_id)
            except Exception:
                log.exception("加入房间失败")
                return
            # 进房后立刻看一眼有没有好友申请（进房时的 state 不走事件回调）
            try:
                await check_room_friend_requests(client, room.room_id, force=True)
            except Exception:
                log.exception("进房后检查好友申请失败（已忽略）")

    async def cb_friend(room, event):
        try:
            await handle_friend_state_event(client, room, event)
        except Exception:
            log.exception("处理好友申请出错（已忽略）")

    _rollup_load()
    _history_load()
    _friends_load()
    client.add_event_callback(cb_invite, InviteMemberEvent)
    client.add_event_callback(cb_text, RoomMessageText)
    client.add_event_callback(cb_image, RoomMessageImage)
    # 好友申请是自定义状态事件，用基类 Event 兜住，函数里再按 type 过滤
    client.add_event_callback(cb_friend, Event)

    # 大肥鱼人格：后台每隔一会儿推进心情/饱腹度（掉白饭、犯困、随机小情绪）
    if feiyu_persona is not None:
        async def persona_ticker():
            while True:
                await asyncio.sleep(300)
                try:
                    feiyu_persona.tick(300)
                except Exception:
                    log.exception("人格状态推进出错")

        asyncio.ensure_future(persona_ticker())
        log.info("大肥鱼人格已启用（状态见 bot/state.json）")

    # 主动消息：安静够久就自己找主人说话
    asyncio.ensure_future(proactive_loop(client))
    # 记忆：每天把前一天的对话压成日记
    asyncio.ensure_future(memory_loop())
    asyncio.ensure_future(archive_loop())
    # 好友申请：兜底巡检（时间线回调负责即时，巡检负责重启后补一遍存量）
    if AUTO_ACCEPT_FRIENDS:
        log.info(
            "好友自动接受已启用，白名单：%s",
            "、".join(sorted(FRIEND_WHITELIST)) or "（不限制，谁加都接受）",
        )
        asyncio.ensure_future(friend_loop(client))
    else:
        log.info("好友自动接受已关闭（AUTO_ACCEPT_FRIENDS=false）")

    # 自己写同步循环：每轮打心跳，出错不退出（原来 sync_forever 卡死时没人知道）
    log.info("开始同步，等消息…")
    _beat("start")
    apply_hot_settings(force=True)
    try:
        while True:
            try:
                await client.sync(timeout=30000)
                _beat("sync")
                apply_hot_settings()
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                log.warning("同步异常（5 秒后重试）：%r", exc)
                await asyncio.sleep(5)
    finally:
        await client.close()


HEARTBEAT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "logs", "heartbeat.txt")


def _beat(tag=""):
    # 把当前时间写进心跳文件；watchdog 靠它判断进程活着但同步是否卡死
    try:
        os.makedirs(os.path.dirname(HEARTBEAT), exist_ok=True)
        with open(HEARTBEAT, "w", encoding="utf-8") as f:
            f.write("%d %s %s\n" % (int(time.time()),
                                     datetime.now().strftime("%Y-%m-%d %H:%M:%S"), tag))
    except Exception:
        pass


# ---- 控制台热更新参数 ----------------------------------------------------
# 控制台（C:\matrix-ai\tools\console_server.py）把改动写进 bot\settings.json，
# 这里按 mtime 检测变化并就地改全局变量，不用重启进程。
SETTINGS_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "settings.json")
HOT_SPEC = {
    "model": ("DEFAULT_MODEL", str),
    "temperature": ("TEMPERATURE", float),
    "repeat_penalty": ("REPEAT_PENALTY", float),
    "num_ctx": ("NUM_CTX", int),
    "max_history_turns": ("MAX_HISTORY_TURNS", int),
    "context_budget_chars": ("CONTEXT_BUDGET_CHARS", int),
    "sticker_prob": ("STICKER_PROB", float),
    "sticker_auto_prob": ("STICKER_AUTO_PROB", float),
    "sticker_lib_prob": ("STICKER_LIB_PROB", float),
    "voice_prob": ("VOICE_PROB", float),
    "voice_max_chars": ("VOICE_MAX_CHARS", int),
    "vision_model": ("VISION_MODEL", str),
    "vision": ("VISION_ON", bool),
    "chat_keep_alive": ("CHAT_KEEP_ALIVE", str),
    "vision_keep_alive": ("VISION_KEEP_ALIVE", str),
    "proactive": ("PROACTIVE_ENABLED", bool),
    "proactive_min_idle_min": ("PROACTIVE_MIN_IDLE_MIN", float),
    "proactive_gap_min": ("PROACTIVE_GAP_MIN", float),
    "proactive_gap_max": ("PROACTIVE_GAP_MAX", float),
    "proactive_max_per_day": ("PROACTIVE_MAX_PER_DAY", int),
    "proactive_voice_prob": ("PROACTIVE_VOICE_PROB", float),
    "proactive_sticker_prob": ("PROACTIVE_STICKER_PROB", float),
    "memory": ("MEMORY_ON", bool),
    "memory_recall_chars": ("MEMORY_RECALL_CHARS", int),
}
_settings_mtime = 0.0


def _as_bool(raw):
    return raw in (True, 1, "1", "true", "True", "yes", "on")


def apply_hot_settings(force=False):
    global _settings_mtime
    try:
        st = os.stat(SETTINGS_FILE)
    except OSError:
        return
    if not force and st.st_mtime <= _settings_mtime:
        return
    _settings_mtime = st.st_mtime
    try:
        with open(SETTINGS_FILE, encoding="utf-8") as f:
            data = json.load(f)
    except Exception as exc:  # noqa: BLE001
        log.warning("settings.json 读取失败：%r", exc)
        return
    if not isinstance(data, dict):
        return
    changed = []
    g = globals()
    for key, (name, typ) in HOT_SPEC.items():
        if key not in data:
            continue
        raw = data[key]
        try:
            val = _as_bool(raw) if typ is bool else typ(raw)
        except (TypeError, ValueError):
            continue
        if g.get(name) != val:
            g[name] = val
            changed.append("%s=%s" % (name, val))
    if changed:
        log.info("热更新参数：%s", "、".join(changed))


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except Exception:
        import traceback
        tb = traceback.format_exc()
        log.error("主进程异常退出：\n%s", tb)
        try:
            with open(os.path.join(os.path.dirname(HEARTBEAT), "crash.log"), "a", encoding="utf-8") as f:
                f.write("\n===== %s 崩溃 =====\n%s\n" % (datetime.now().strftime("%Y-%m-%d %H:%M:%S"), tb))
        except Exception:
            pass
        raise
