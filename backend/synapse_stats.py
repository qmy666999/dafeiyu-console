"""只读统计：从 Synapse 的 SQLite 库里拿「每个房间/每个人有多少条消息」。

Synapse 1.67 没有「按房间统计消息数」的管理接口（`/rooms/{id}/messages` 在这个版本
返回 M_UNRECOGNIZED），所以这里直连库做只读查询：`mode=ro` 打开，不写、不加锁，
库被占用或表结构不对就返回空字典，绝不抛异常影响控制台。
"""

from __future__ import annotations

import os
import sqlite3
from pathlib import Path

DB_PATH = Path(os.environ.get("SYNAPSE_DB", r"C:\matrix-ai\synapse-data\homeserver.db"))
MESSAGE_TYPE = "m.room.message"


def _connect() -> sqlite3.Connection | None:
    if not DB_PATH.exists():
        return None
    try:
        uri = "file:%s?mode=ro" % DB_PATH.as_posix()
        con = sqlite3.connect(uri, uri=True, timeout=5.0)
        con.execute("PRAGMA query_only = ON")
        return con
    except Exception:  # noqa: BLE001
        return None


def room_messages() -> dict[str, dict]:
    """{room_id: {"count": n, "last_ts": ms}}，失败返回 {}。"""
    con = _connect()
    if con is None:
        return {}
    try:
        cur = con.execute(
            "SELECT room_id, COUNT(*), MAX(origin_server_ts) FROM events "
            "WHERE type = ? GROUP BY room_id",
            (MESSAGE_TYPE,),
        )
        return {
            row[0]: {"count": int(row[1] or 0), "last_ts": int(row[2] or 0)}
            for row in cur.fetchall()
        }
    except Exception:  # noqa: BLE001
        return {}
    finally:
        con.close()


def user_messages() -> dict[str, int]:
    """{user_id: 发过多少条消息}，失败返回 {}。"""
    con = _connect()
    if con is None:
        return {}
    try:
        cur = con.execute(
            "SELECT sender, COUNT(*) FROM events WHERE type = ? GROUP BY sender",
            (MESSAGE_TYPE,),
        )
        return {row[0]: int(row[1] or 0) for row in cur.fetchall()}
    except Exception:  # noqa: BLE001
        return {}
    finally:
        con.close()


def media_count() -> int:
    con = _connect()
    if con is None:
        return 0
    try:
        row = con.execute("SELECT COUNT(*) FROM local_media_repository").fetchone()
        return int(row[0] or 0)
    except Exception:  # noqa: BLE001
        return 0
    finally:
        con.close()


MEDIA_TYPES = ("m.image", "m.video", "m.audio", "m.file")


def room_media() -> dict[str, int]:
    """{room_id: 媒体消息条数}（图片/视频/音频/文件），失败返回 {}。

    Synapse 的 local_media_repository 不带 room_id，按房间算只能看事件里
    content.msgtype；算不出来就当没有，界面上会写「无法估算」。
    """
    con = _connect()
    if con is None:
        return {}
    try:
        marks = ",".join("?" * len(MEDIA_TYPES))
        cur = con.execute(
            "SELECT room_id, COUNT(*) FROM events WHERE type = ? "
            "AND json_extract(content, '$.msgtype') IN (%s) GROUP BY room_id" % marks,
            (MESSAGE_TYPE,) + MEDIA_TYPES,
        )
        return {row[0]: int(row[1] or 0) for row in cur.fetchall()}
    except Exception:  # noqa: BLE001
        return {}
    finally:
        con.close()
