"""大肥鱼「和谁聊、聊什么」的规则：读写 access_rules.json，机器人和控制台共用。

- 写入统一走 save()：原子写 + ensure_ascii=False + utf-8（中文话题标签不能变问号）
- 读也按 mtime 缓存，改完不用重启机器人
- 房主（OWNER_USER）永远允许、永远不能被禁，白名单里自动带上
"""

import json
import logging
import os
import tempfile
import threading

log = logging.getLogger("access_rules")

ACCESS_FILE = os.environ.get("ACCESS_FILE") or r"C:\matrix-ai\access_rules.json"
OWNER_USER = os.environ.get("OWNER_USER") or "@me:qmypc.tail7337aa.ts.net"

MODES = ("everyone", "whitelist", "blacklist")
MODE_LABELS = {
    "everyone": "所有人都可以",
    "whitelist": "仅名单内",
    "blacklist": "名单里的人不行",
}

_cache = {"mtime": None, "data": None}
_lock = threading.RLock()


def empty_config() -> dict:
    return {
        "global": {"mode": "everyone", "whitelist": [OWNER_USER], "blacklist": []},
        "per_user": [],
    }


def _clean_list(value) -> list:
    out = []
    for item in value or []:
        if not isinstance(item, str):
            continue
        text = item.strip()
        if text and text not in out:
            out.append(text)
    return out


def normalize(raw: dict) -> dict:
    """把任意输入收拾成合法配置；房主永远在白名单、永远不在黑名单。"""
    raw = raw if isinstance(raw, dict) else {}
    glob = raw.get("global") if isinstance(raw.get("global"), dict) else {}
    mode = glob.get("mode")
    if mode not in MODES:
        mode = "everyone"

    whitelist = _clean_list(glob.get("whitelist"))
    blacklist = _clean_list(glob.get("blacklist"))
    if OWNER_USER not in whitelist:
        whitelist.insert(0, OWNER_USER)
    blacklist = [u for u in blacklist if u != OWNER_USER]

    per_user = []
    seen = set()
    for item in raw.get("per_user") or []:
        if not isinstance(item, dict):
            continue
        uid = (item.get("user_id") or "").strip()
        if not uid.startswith("@") or ":" not in uid or uid in seen:
            continue
        seen.add(uid)
        rule = {
            "user_id": uid,
            "enabled": bool(item.get("enabled", True)),
            "proactive": bool(item.get("proactive", uid == OWNER_USER)),
            "voice": bool(item.get("voice", True)),
            "stickers": bool(item.get("stickers", True)),
            "topics": _clean_list(item.get("topics")),
            "blocked_topics": _clean_list(item.get("blocked_topics")),
            "extra_prompt": str(item.get("extra_prompt") or "").strip(),
            "display_name": str(item.get("display_name") or "").strip(),
        }
        if uid == OWNER_USER:
            rule["enabled"] = True
        per_user.append(rule)

    return {"global": {"mode": mode, "whitelist": whitelist, "blacklist": blacklist},
            "per_user": per_user}


def load(force: bool = False) -> dict:
    """按 mtime 缓存；文件坏了/读不到就用上一次的好配置，再不行用空配置。"""
    with _lock:
        try:
            mtime = os.path.getmtime(ACCESS_FILE)
        except OSError:
            mtime = None
        if not force and mtime is not None and _cache["mtime"] == mtime and _cache["data"]:
            return _cache["data"]
        cfg = None
        if mtime is not None:
            try:
                with open(ACCESS_FILE, "r", encoding="utf-8") as f:
                    cfg = normalize(json.load(f))
            except Exception as exc:  # noqa: BLE001 - 读坏了要兜底，不能崩
                log.warning("读 access_rules.json 失败，用上一次的配置：%s", exc)
                cfg = _cache["data"]
        if cfg is None:
            cfg = normalize(_cache["data"] or empty_config())
        cfg = normalize(cfg)
        _cache["mtime"] = mtime
        _cache["data"] = cfg
        return cfg


def save(cfg: dict) -> dict:
    cfg = normalize(cfg)
    data = json.dumps(cfg, ensure_ascii=False, indent=2) + "\n"
    folder = os.path.dirname(os.path.abspath(ACCESS_FILE)) or "."
    os.makedirs(folder, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".access-", suffix=".tmp", dir=folder)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as f:
            f.write(data)
        os.replace(tmp, ACCESS_FILE)
    finally:
        if os.path.exists(tmp):
            try:
                os.remove(tmp)
            except OSError:
                pass
    with _lock:
        _cache["mtime"] = os.path.getmtime(ACCESS_FILE)
        _cache["data"] = cfg
    return cfg


def find_user(cfg: dict, user_id: str) -> dict | None:
    for rule in cfg.get("per_user") or []:
        if rule.get("user_id") == user_id:
            return rule
    return None


def default_rule(user_id: str) -> dict:
    return {
        "user_id": user_id,
        "enabled": True,
        "proactive": user_id == OWNER_USER,
        "voice": True,
        "stickers": True,
        "topics": [],
        "blocked_topics": [],
        "extra_prompt": "",
        "display_name": "",
    }


def decide(user_id: str) -> dict:
    """机器人每条消息都问一次：这个人现在能不能聊、怎么聊。"""
    cfg = load()
    rule = find_user(cfg, user_id) or default_rule(user_id)
    mode = cfg["global"]["mode"]

    if user_id == OWNER_USER:
        allowed = True
    elif mode == "whitelist":
        allowed = user_id in cfg["global"]["whitelist"]
    elif mode == "blacklist":
        allowed = user_id not in cfg["global"]["blacklist"]
    else:
        allowed = True
    allowed = bool(allowed and rule["enabled"])

    return {
        "user_id": user_id,
        "allowed": allowed,
        "mode": mode,
        "proactive": bool(rule["proactive"]),
        "voice": bool(rule["voice"]),
        "stickers": bool(rule["stickers"]),
        "topics": list(rule["topics"]),
        "blocked_topics": list(rule["blocked_topics"]),
        "extra_prompt": rule["extra_prompt"],
        "display_name": rule.get("display_name") or "",
        "custom": find_user(cfg, user_id) is not None,
    }


# 硬拦用的同义词：用户只写「政治」，但「台湾选举」也该拦
BLOCKED_SYNONYMS = {
    "政治": ("政治", "选举", "台湾", "大选", "执政", "党派"),
    "金钱": ("金钱", "借钱", "工资", "多少钱", "付钱", "红包"),
}


def blocked_hit(text: str, user_id: str) -> str | None:
    """「不提这些话题」是硬拦：命中就直接不发请求。返回命中的那个词。"""
    rule = decide(user_id)
    body = text or ""
    for word in rule["blocked_topics"]:
        if not word:
            continue
        for candidate in (word,) + BLOCKED_SYNONYMS.get(word, ()):
            if candidate and candidate in body:
                return word if candidate == word else candidate
    return None


def system_lines(user_id: str, text: str = "") -> list:
    """拼进 system prompt 的几行（只对这个人生效）。"""
    rule = decide(user_id)
    name = rule["display_name"] or user_id.split(":")[0].lstrip("@")
    lines = []
    if rule["topics"]:
        topics = "、".join(rule["topics"])
        lines.append("你只和 %s 聊这些话题：%s。" % (name, topics))
        if text and not any(t and t in text for t in rule["topics"]):
            lines.append(
                "他刚说的不在这几个话题里。你的回复要用一句话应付过去，然后立刻把话拉回%s；"
                "拉不回来就直接说「这个我不聊」，别顺着闲聊。" % topics
            )
    if rule["blocked_topics"]:
        lines.append("不要和 %s 提：%s。他提起也不接。" % (name, "、".join(rule["blocked_topics"])))
    if rule["extra_prompt"]:
        lines.append("对 %s 的额外要求：%s" % (name, rule["extra_prompt"]))
    return lines


def summary() -> str:
    cfg = load()
    mode = cfg["global"]["mode"]
    count = len(cfg.get("per_user") or [])
    head = MODE_LABELS.get(mode, mode)
    if mode == "everyone":
        return "%s · %d 人单独设置" % (head, count) if count else head
    listed = len(cfg["global"].get("whitelist" if mode == "whitelist" else "blacklist") or [])
    tail = "%d 人名单 · %d 人单独设置" % (listed, count) if count else "%d 人名单" % listed
    return "%s · %s" % (head, tail)
