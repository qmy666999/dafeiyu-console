"""供应商的「上下文长度 / 余额」查询。

两条路互不拖累：余额查不到不影响上下文，上下文查不到也不影响余额。
任何情况下都不把 api_key 放进返回值或日志里。

数据来源优先级（上下文）：
  1. 用户在 App 里手填的 ctx_override
  2. 供应商 /models 返回里的 context_window / context_length
  3. 内置表 CONTEXT_TABLE
  4. unknown

余额走适配器表；没配适配器就明确说「暂不支持」，绝不返回 0 假装查到了。
"""

from __future__ import annotations

import asyncio
import logging
import re
import time
from typing import Any

import httpx

import providers as prov

log = logging.getLogger("provider_meta")

TRUST_ENV = prov.TRUST_ENV
CTX_TTL = 24 * 3600.0
BALANCE_TTL = 60.0
CTX_TIMEOUT = 4.0
BALANCE_TIMEOUT = 2.0

# 官方文档给的上下文 / 最大输出（token）。表里没有就走 unknown。
CONTEXT_TABLE: dict[str, tuple[int | None, int | None]] = {
    "deepseek-chat": (65536, 8192),
    "deepseek-reasoner": (65536, 8192),
    "deepseek-flash": (1048576, 393216),
    "deepseek-v4-pro": (1048576, 393216),
    "moonshot-v1-8k": (8192, None),
    "moonshot-v1-32k": (32768, None),
    "moonshot-v1-128k": (131072, None),
    "gpt-4o": (128000, 16384),
    "gpt-4o-mini": (128000, 16384),
    "glm-4-plus": (131072, 4096),
    "glm-4-flash": (131072, 4096),
    "qwen-max": (32768, 8192),
    "qwen-plus": (131072, 8192),
}

_cache: dict[str, tuple[float, dict]] = {}
_locks: dict[str, asyncio.Lock] = {}


def _lock(key: str) -> asyncio.Lock:
    lock = _locks.get(key)
    if lock is None:
        lock = asyncio.Lock()
        _locks[key] = lock
    return lock


def _cached(key: str, ttl: float, force: bool) -> dict | None:
    item = _cache.get(key)
    if item is None or force:
        return None
    at, value = item
    if time.time() - at > ttl:
        return None
    return value


def _store(key: str, value: dict) -> dict:
    _cache[key] = (time.time(), value)
    return value


def is_local(p: dict) -> bool:
    url = str(p.get("base_url") or "")
    return any(h in url for h in ("127.0.0.1", "localhost", "192.168.", "::1"))


def _table_lookup(model: str) -> tuple[int | None, int | None]:
    name = (model or "").strip().lower()
    if name in CONTEXT_TABLE:
        return CONTEXT_TABLE[name]
    for key, value in CONTEXT_TABLE.items():
        if name.startswith(key):
            return value
    return None, None


def _as_int(value: Any) -> int | None:
    try:
        n = int(value)
    except (TypeError, ValueError):
        return None
    return n if n > 0 else None


def _mask(text: str, key: str) -> str:
    """把可能出现的 key 换成 ****，日志和返回值都过一遍。"""
    if key:
        text = text.replace(key, "****")
    return re.sub(r"sk-[A-Za-z0-9_\-]{12,}", "sk-****", text)


async def _ollama_show(p: dict, model: str) -> dict:
    """本地：/api/show 拿理论最大值，/api/ps 拿当前运行值。"""
    base = str(p.get("base_url") or "").rstrip("/")
    # base_url 是 .../v1，Ollama 的原生接口在根上
    if base.endswith("/v1"):
        base = base[:-3]
    out: dict = {"supported": True, "model": model}

    async with httpx.AsyncClient(trust_env=TRUST_ENV, timeout=CTX_TIMEOUT) as client:
        try:
            r = await client.post(base + "/api/show", json={"model": model})
            if r.status_code == 200:
                data = r.json()
                info = data.get("model_info") or {}
                ctx = None
                for k, v in info.items():
                    if k.endswith(".context_length"):
                        ctx = _as_int(v)
                        break
                params = str(data.get("parameters") or "")
                running = None
                m = re.search(r"num_ctx\s+(\d+)", params)
                if m:
                    running = _as_int(m.group(1))
                details = data.get("details") or {}
                out.update(
                    {
                        "contextWindow": ctx,
                        "runningContext": running,
                        "paramSize": details.get("parameter_size"),
                        "quantization": details.get("quantization_level"),
                        "source": "ollama_show",
                    }
                )
            else:
                out["error"] = "Ollama 说：%s" % (r.text or "")[:120]
        except Exception as exc:  # noqa: BLE001
            out["error"] = _mask(str(exc), p.get("api_key") or "")

        if out.get("runningContext") is None:
            try:
                r = await client.get(base + "/api/ps")
                if r.status_code == 200:
                    for item in r.json().get("models") or []:
                        if str(item.get("name") or "").startswith(model):
                            out["runningContext"] = _as_int(item.get("context_length"))
                            break
            except Exception as exc:  # noqa: BLE001
                log.debug("读 /api/ps 失败：%s", exc)

    return out


async def _cloud_context(p: dict, model: str) -> dict:
    """云端：先看 /models 里有没有上下文，没有就查表。"""
    key = p.get("api_key") or ""
    url = prov.models_url(p)
    out: dict = {"model": model}
    async with httpx.AsyncClient(trust_env=TRUST_ENV, timeout=CTX_TIMEOUT) as client:
        try:
            r = await client.get(url, headers=prov.headers_of(p))
            if r.status_code == 200:
                for item in r.json().get("data") or []:
                    if str(item.get("id") or "") != model:
                        continue
                    ctx = _as_int(item.get("context_window")) or _as_int(item.get("context_length"))
                    maxout = _as_int(item.get("max_output_tokens")) or _as_int(item.get("max_completion_tokens"))
                    if ctx:
                        out.update({"contextWindow": ctx, "maxOutput": maxout, "source": "api"})
                    break
        except Exception as exc:  # noqa: BLE001
            log.info("读 %s 的 /models 失败：%s", p.get("name"), _mask(str(exc), key))

    if out.get("contextWindow") is None:
        ctx, maxout = _table_lookup(model)
        if ctx:
            out.update({"contextWindow": ctx, "maxOutput": maxout, "source": "table"})
        else:
            out.update({"contextWindow": None, "maxOutput": None, "source": "unknown"})
    return out


# ---------------- 余额适配器 ----------------


def _balance_error(p: dict, message: str) -> dict:
    return {"supported": True, "error": _mask(message, p.get("api_key") or "")}


async def _balance_deepseek(client: httpx.AsyncClient, p: dict) -> dict:
    r = await client.get("https://api.deepseek.com/user/balance", headers=prov.headers_of(p))
    if r.status_code != 200:
        return _balance_error(p, "DeepSeek 说：%s" % (r.text or "")[:120])
    data = r.json()
    infos = data.get("balance_infos") or []
    if not infos:
        return _balance_error(p, "DeepSeek 没返回余额明细")
    info = infos[0]
    return {
        "supported": True,
        "currency": info.get("currency") or "CNY",
        "total": _as_float(info.get("total_balance")),
        "granted": _as_float(info.get("granted_balance")),
        "toppedUp": _as_float(info.get("topped_up_balance")),
        "available": _as_float(info.get("total_balance")) if data.get("is_available") else None,
    }


async def _balance_moonshot(client: httpx.AsyncClient, p: dict) -> dict:
    r = await client.get("https://api.moonshot.cn/v1/users/me/balance", headers=prov.headers_of(p))
    if r.status_code != 200:
        return _balance_error(p, "Moonshot 说：%s" % (r.text or "")[:120])
    data = (r.json() or {}).get("data") or {}
    return {
        "supported": True,
        "currency": "CNY",
        "available": _as_float(data.get("available_balance")),
        "total": _as_float(data.get("available_balance")),
        "granted": None,
        "toppedUp": _as_float(data.get("voucher_balance")),
    }


async def _balance_openrouter(client: httpx.AsyncClient, p: dict) -> dict:
    r = await client.get("https://openrouter.ai/api/v1/credits", headers=prov.headers_of(p))
    if r.status_code != 200:
        return _balance_error(p, "OpenRouter 说：%s" % (r.text or "")[:120])
    data = (r.json() or {}).get("data") or {}
    return {
        "supported": True,
        "currency": "USD",
        "total": _as_float(data.get("total_credits")),
        "available": _as_float(data.get("total_credits")) - (_as_float(data.get("total_usage")) or 0),
        "granted": None,
        "toppedUp": None,
    }


async def _balance_siliconflow(client: httpx.AsyncClient, p: dict) -> dict:
    r = await client.get("https://api.siliconflow.cn/v1/user/info", headers=prov.headers_of(p))
    if r.status_code != 200:
        return _balance_error(p, "硅基流动说：%s" % (r.text or "")[:120])
    data = (r.json() or {}).get("data") or {}
    return {
        "supported": True,
        "currency": "CNY",
        "total": _as_float(data.get("totalBalance")),
        "available": _as_float(data.get("balance")),
        "granted": _as_float(data.get("chargeBalance")),
        "toppedUp": None,
    }


BALANCE_ADAPTERS = {
    "deepseek": _balance_deepseek,
    "moonshot": _balance_moonshot,
    "kimi": _balance_moonshot,
    "openrouter": _balance_openrouter,
    "siliconflow": _balance_siliconflow,
}


def _as_float(value: Any) -> float | None:
    try:
        return round(float(value), 2)
    except (TypeError, ValueError):
        return None


async def _balance(p: dict) -> dict:
    adapter = p.get("balance_adapter")
    if not adapter:
        return {"supported": False, "reason": "这家还没配余额接口"}
    fn = BALANCE_ADAPTERS.get(str(adapter))
    if fn is None:
        return {"supported": False, "reason": "不认识的余额接口：%s" % adapter}
    try:
        async with httpx.AsyncClient(trust_env=TRUST_ENV, timeout=BALANCE_TIMEOUT) as client:
            data = await asyncio.wait_for(fn(client, p), BALANCE_TIMEOUT)
    except asyncio.TimeoutError:
        return {"supported": True, "error": "查询超时（%d 秒）" % int(BALANCE_TIMEOUT)}
    except Exception as exc:  # noqa: BLE001
        return _balance_error(p, str(exc))
    data["checkedAt"] = time.strftime("%Y-%m-%d %H:%M:%S")
    return data


async def meta(p: dict, force: bool = False) -> dict:
    """上下文 + 余额，各自独立、各自缓存。"""
    pid = str(p.get("id") or "")
    model = prov.model_of(p)
    ctx_key = "ctx:%s:%s" % (pid, model)
    bal_key = "bal:%s" % pid

    ctx_cached = _cached(ctx_key, CTX_TTL, force)
    bal_cached = _cached(bal_key, BALANCE_TTL, force)

    async def ctx_task() -> dict:
        if ctx_cached is not None:
            return ctx_cached
        async with _lock(ctx_key):
            hit = _cached(ctx_key, CTX_TTL, force)
            if hit is not None:
                return hit
            override = _as_int(p.get("ctx_override"))
            if override:
                return _store(ctx_key, {"contextWindow": override, "maxOutput": None, "source": "user"})
            if is_local(p):
                return _store(ctx_key, await _ollama_show(p, model))
            return _store(ctx_key, await _cloud_context(p, model))

    async def bal_task() -> dict:
        if bal_cached is not None:
            return bal_cached
        async with _lock(bal_key):
            hit = _cached(bal_key, BALANCE_TTL, force)
            if hit is not None:
                return hit
            if is_local(p):
                # 本地模型不计费，连网络都不发。
                return _store(bal_key, {"supported": False, "reason": "本地模型不计费"})
            return _store(bal_key, await _balance(p))

    ctx, bal = await asyncio.gather(ctx_task(), bal_task(), return_exceptions=True)
    result: dict = {"provider": pid, "model": model, "kind": "本机" if is_local(p) else "云端"}
    if isinstance(ctx, Exception):
        result["context"] = {"error": _mask(str(ctx), p.get("api_key") or "")}
    else:
        result["context"] = ctx
    if isinstance(bal, Exception):
        result["balance"] = {"supported": False, "reason": "查询失败", "error": _mask(str(bal), p.get("api_key") or "")}
    else:
        result["balance"] = bal
    return result
