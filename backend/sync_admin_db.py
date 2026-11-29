"""把 Synapse 的 SQLite 库改回「未禁用」。

Synapse 1.67 的管理接口只有「反激活（deactivate）」，没有「重新启用」。
反激活只是把 `users.deactivated` 置 1、不抹数据，所以把这个标记改回 0 就能登录回来。
只改这一个字段，别的什么都不动；改之前先在日志里记一行。
"""

from __future__ import annotations

import os
import sqlite3
from pathlib import Path

DB_PATH = Path(os.environ.get("SYNAPSE_DB", r"C:\matrix-ai\synapse-data\homeserver.db"))


class ReactivateError(RuntimeError):
    pass


def reactivate(user_id: str) -> None:
    if not DB_PATH.exists():
        raise ReactivateError("找不到 Synapse 数据库：%s" % DB_PATH)
    try:
        con = sqlite3.connect(str(DB_PATH), timeout=10.0)
    except sqlite3.Error as e:
        raise ReactivateError("打不开数据库：%s" % e) from e
    try:
        cur = con.execute("SELECT deactivated FROM users WHERE name = ?", (user_id,))
        row = cur.fetchone()
        if row is None:
            raise ReactivateError("库里没有这个用户：%s" % user_id)
        if not int(row[0] or 0):
            return
        con.execute("UPDATE users SET deactivated = 0 WHERE name = ?", (user_id,))
        con.commit()
    except sqlite3.Error as e:
        raise ReactivateError("改库失败：%s" % e) from e
    finally:
        con.close()
