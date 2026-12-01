"""消息搜索：只读查 Synapse 的 SQLite 库。

只做一件事：按关键字（以及可选的房间 / 发送者 / 时间范围）翻聊天记录。
所有查询都在只读连接上做，绝不写库；超时由调用方控制。
"""
from __future__ import annotations

import asyncio
import json
import os
import sqlite3
import time
from pathlib import Path

DB_PATH = Path(os.environ.get("SYNAPSE_DB", r"C:\matrix-ai\synapse-data\homeserver.db"))
QUERY_TIMEOUT = 1.5
MAX_LIMIT = 50
DEFAULT_LIMIT = 30
SNIPPET_CHARS = 160


def _connect() -> sqlite3.Connection:
    conn = sqlite3.connect("file:%s?mode=ro" % str(DB_PATH).replace("\\", "/"), uri=True, timeout=2.0)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA query_only = ON")
    return conn


def _format_ts(ms: int | None) -> str:
    if not ms:
        return ""
    return time.strftime("%Y-%m-%d %H:%M", time.localtime(ms / 1000))


def _snippet(body: str, q: str) -> str:
    text = " ".join((body or "").split())
    if not text:
        return ""
    lowered = text.lower()
    key = (q or "").lower()
    idx = lowered.find(key) if key else -1
    if idx < 0:
        return text[:SNIPPET_CHARS] + ("…" if len(text) > SNIPPET_CHARS else "")
    start = max(0, idx - 40)
    piece = text[start:start + SNIPPET_CHARS]
    return ("…" if start > 0 else "") + piece + ("…" if start + SNIPPET_CHARS < len(text) else "")


def _search_sync(q: str, room: str | None, sender: str | None, from_ts: int | None, to_ts: int | None, limit: int, offset: int) -> dict:
    # Synapse 1.67 把事件正文放在 event_json.json 里，events.content 是空的。
    where = ["e.type = 'm.room.message'", "json_extract(j.json, '$.content.body') IS NOT NULL"]
    args: list = []
    if q:
        where.append("json_extract(j.json, '$.content.body') LIKE ?")
        args.append("%%%s%%" % q)
    if room:
        where.append("e.room_id = ?")
        args.append(room)
    if sender:
        where.append("e.sender LIKE ?")
        args.append(sender + "%")
    if from_ts:
        where.append("e.origin_server_ts >= ?")
        args.append(int(from_ts))
    if to_ts:
        where.append("e.origin_server_ts <= ?")
        args.append(int(to_ts))
    clause = " AND ".join(where)
    conn = _connect()
    try:
        total = conn.execute(
            "SELECT COUNT(*) FROM events e JOIN event_json j ON j.event_id = e.event_id WHERE " + clause, args
        ).fetchone()[0]
        rows = conn.execute(
            "SELECT e.event_id, e.room_id, e.sender, e.origin_server_ts, json_extract(j.json, '$.content.body') AS body, "
            "       COALESCE(s.name, '') AS room_name "
            "FROM events e JOIN event_json j ON j.event_id = e.event_id "
            "LEFT JOIN room_stats_state s ON s.room_id = e.room_id "
            "WHERE " + clause + " ORDER BY e.origin_server_ts DESC LIMIT ? OFFSET ?",
            args + [limit, offset],
        ).fetchall()
    finally:
        conn.close()
    hits = []
    for row in rows:
        body = row["body"] or ""
        hits.append(
            {
                "eventId": row["event_id"],
                "roomId": row["room_id"],
                "roomName": row["room_name"] or row["room_id"].split(":")[0],
                "sender": row["sender"],
                "ts": row["origin_server_ts"],
                "time": _format_ts(row["origin_server_ts"]),
                "body": body[:600],
                "snippet": _snippet(body, q),
            }
        )
    next_offset = offset + len(hits)
    return {
        "query": q,
        "room": room,
        "sender": sender,
        "limit": limit,
        "offset": offset,
        "total": total,
        "hasMore": next_offset < total,
        "nextOffset": next_offset if next_offset < total else None,
        "hits": hits,
        "elapsedMs": 0,
    }


async def search(q: str, room: str | None = None, sender: str | None = None,
                 from_ts: int | None = None, to_ts: int | None = None,
                 limit: int = DEFAULT_LIMIT, offset: int = 0) -> dict:
    """异步入口：SQL 放到线程里跑，最多等 QUERY_TIMEOUT 秒。"""
    limit = max(1, min(int(limit or DEFAULT_LIMIT), MAX_LIMIT))
    offset = max(0, int(offset or 0))
    started = time.time()
    try:
        result = await asyncio.wait_for(
            asyncio.to_thread(_search_sync, q or "", room, sender, from_ts, to_ts, limit, offset),
            timeout=QUERY_TIMEOUT,
        )
    except asyncio.TimeoutError:
        raise TimeoutError("搜索超时（%s 秒），换个短一点的关键字试试" % QUERY_TIMEOUT)
    result["elapsedMs"] = int((time.time() - started) * 1000)
    return result


if __name__ == "__main__":
    import sys

    keyword = sys.argv[1] if len(sys.argv) > 1 else ""
    out = asyncio.run(search(keyword, limit=5))
    print(json.dumps(out, ensure_ascii=False, indent=2)[:2000])
