"""模型供应商：一份 providers.json，所有供应商（云端和本机 Ollama）都走 OpenAI 兼容接口。

设计要点（对应任务书《模型供应商》）：
- 只有一条主路径：POST {base_url}/chat/completions，不再给 Ollama 单开分支。
- 本机 Ollama 的 /v1 也是同一套格式，所以 base_url 写 http://IP:11434/v1 就行。
- api_key 留空就不发 Authorization（本机就是这样）。
- 出错一律翻成人话，并且脱敏：任何 key 片段都不许出现在消息里。
"""

from __future__ import annotations

import json
import os
import re
from pathlib import Path

import httpx

PROVIDERS_FILE = Path(os.environ.get("PROVIDERS_FILE", r"C:\matrix-ai\providers.json"))

# 本机服务（Synapse / Ollama）不走系统代理；云端默认也直连，
# 需要走代理时把 PROVIDER_TRUST_ENV=1 打开。
TRUST_ENV = os.environ.get("PROVIDER_TRUST_ENV", "0").lower() in ("1", "true", "yes")

DEFAULT_HEADERS = {"Content-Type": "application/json"}

# 已知模型的看图能力（任务书《切换提速与看图标记》给的表）。
# 新增供应商时 vision 默认 false，只有明确支持的模型才 true。
VISION_BY_MODEL = {
    "qwen3:14b": True,
    "qwen3-vl:4b": True,
    "qwen2.5-vl:3b": True,
    "deepseek-chat": False,
    "deepseek-reasoner": False,
    "qwen-max": False,
    "qwen-plus": False,
    "qwen-turbo": False,
    "qwen-vl-max": True,
    "qwen-vl-plus": True,
    "glm-4-plus": False,
    "glm-4-flash": False,
    "glm-4v": True,
}

# load() 的缓存：{"mtime": int|None, "data": dict|None}
_cache: dict = {"mtime": None, "data": None}


def default_vision(model: str | None) -> bool:
    """没有显式配置时，按模型名判看图能力；拿不准一律 false。"""
    m = (model or "").strip().lower()
    if not m:
        return False
    if m in VISION_BY_MODEL:
        return VISION_BY_MODEL[m]
    if m.startswith("moonshot-v1"):
        return False
    if "-vl" in m or "vision" in m:
        return True
    return False


def normalize_provider(p: dict) -> dict:
    """补齐字段：vision 以已知模型表为准，查不到才按名字推断（默认 false）。

    以前只在 vision 缺省时推断，结果客户端每次保存都把 vision 写成 true，
    云端模型就被标成「支持看图」，发图直接丢给看不见图的模型。
    """
    p.setdefault("enabled", True)
    known = VISION_BY_MODEL.get(model_of(p))
    if known is not None:
        p["vision"] = known
    elif p.get("vision") is None:
        p["vision"] = default_vision(model_of(p))
    else:
        p["vision"] = bool(p["vision"])
    return p


class ProviderError(RuntimeError):
    """带人话说明的供应商错误。message 里保证没有完整 key。"""

    def __init__(self, message: str, status: int | None = None, detail: str = ""):
        super().__init__(message)
        self.status = status
        self.detail = detail


def mask_key(key: str | None) -> str:
    """sk-a1b2****5678：只留前 6 位和后 4 位。"""
    key = (key or "").strip()
    if not key:
        return ""
    if len(key) <= 12:
        return key[:2] + "****"
    return key[:6] + "****" + key[-4:]


def scrub(text: str, key: str | None = None) -> str:
    """把可能出现的 key 片段从文本里抹掉。"""
    out = text or ""
    if key:
        out = out.replace(key, mask_key(key))
    # 顺手兜住 sk-xxxx 这类没登记过的 key
    out = re.sub(r"sk-[A-Za-z0-9_\-]{12,}", "sk-****", out)
    return out


def _http(timeout: float) -> httpx.AsyncClient:
    return httpx.AsyncClient(timeout=timeout, trust_env=TRUST_ENV)


def load() -> dict:
    """读 providers.json，按 mtime 缓存。

    切换模型/供应商时控制台只改这个文件、不重启机器人；机器人每条消息都
    调一次 load()，文件没变就走缓存，变了立刻读到新配置。
    """
    try:
        mtime = PROVIDERS_FILE.stat().st_mtime_ns
    except OSError:
        _cache["mtime"] = None
        _cache["data"] = None
        return {"active_provider": "", "providers": []}

    if _cache["data"] is not None and _cache["mtime"] == mtime:
        return _cache["data"]

    try:
        cfg = json.loads(PROVIDERS_FILE.read_text(encoding="utf-8"))
    except Exception:  # noqa: BLE001
        # 文件正在被替换成半个 JSON 时，宁可退回上一次的好配置
        return _cache["data"] or {"active_provider": "", "providers": []}

    cfg.setdefault("active_provider", "")
    cfg.setdefault("providers", [])
    for p in cfg["providers"]:
        normalize_provider(p)
    _cache["mtime"] = mtime
    _cache["data"] = cfg
    return cfg


def save(cfg: dict) -> None:
    """原子写：先写 .tmp 再 rename，机器人永远读不到半个 JSON。"""
    PROVIDERS_FILE.parent.mkdir(parents=True, exist_ok=True)
    tmp = str(PROVIDERS_FILE) + ".tmp"
    # ensure_ascii=False 很重要：中文名字不要变成 \uXXXX（上一轮房间里的 ????? 就是编码问题）
    Path(tmp).write_text(json.dumps(cfg, ensure_ascii=False, indent=2), encoding="utf-8")
    os.replace(tmp, PROVIDERS_FILE)
    # 自己写完立刻让缓存失效，同一个进程里读到的也是新值
    try:
        _cache["mtime"] = PROVIDERS_FILE.stat().st_mtime_ns
        _cache["data"] = cfg
    except OSError:
        _cache["mtime"] = None
        _cache["data"] = None


def find(cfg: dict, provider_id: str) -> dict | None:
    for p in cfg.get("providers", []):
        if p.get("id") == provider_id:
            return p
    return None


def active(cfg: dict | None = None) -> dict | None:
    cfg = cfg or load()
    pid = cfg.get("active_provider") or ""
    p = find(cfg, pid) if pid else None
    if p is None and cfg.get("providers"):
        p = cfg["providers"][0]
    return p


def model_of(p: dict) -> str:
    return (p or {}).get("active_model") or ((p or {}).get("models") or [""])[0]


def chat_url(p: dict) -> str:
    return (p.get("base_url") or "").rstrip("/") + "/chat/completions"


def models_url(p: dict) -> str:
    return (p.get("base_url") or "").rstrip("/") + "/models"


def headers_of(p: dict) -> dict:
    h = dict(DEFAULT_HEADERS)
    key = (p.get("api_key") or "").strip()
    if key:
        h["Authorization"] = "Bearer " + key
    return h


def friendly_error(exc: Exception, p: dict | None = None) -> str:
    """把异常翻译成能直接发给人看的一句话，并脱敏。"""
    key = (p or {}).get("api_key")
    name = (p or {}).get("name") or "云端"
    status = getattr(exc, "status", None)
    detail = getattr(exc, "detail", "") or ""
    tail = ("（对方说：%s）" % scrub(detail, key)[:120]) if detail else ""

    if isinstance(exc, httpx.TimeoutException):
        return "%s 没响应（超时）：网络不通，或者对方服务挂了。" % name
    if isinstance(exc, httpx.ConnectError):
        return "连不上 %s：地址 %s 不对，或者这台机器上不了网。" % (name, (p or {}).get("base_url", ""))
    if status:
        if status == 401:
            return "%s 返回 401 鉴权失败：API key 不对或过期了。%s" % (name, tail)
        if status in (402, 403):
            return "%s 返回 %s：余额不足或没有权限。%s" % (name, status, tail)
        if status == 404:
            return ("%s 返回 404：接口地址不对（base_url 结尾不要带 /chat/completions）。%s"
                    % (name, tail))
        if status == 429:
            return "%s 返回 429：云端限流了，等会儿再试。%s" % (name, tail)
        if status >= 500:
            return "%s 返回 %s：对方服务出错了。%s" % (name, status, tail)

    detail_all = scrub(str(exc), key)
    if isinstance(exc, httpx.HTTPStatusError):
        body = scrub((exc.response.text or "")[:200], key)
        return "%s 返回 HTTP %s：%s" % (name, exc.response.status_code, body)
    return "%s 调用失败：%s" % (name, detail_all)


def _body(p: dict, messages: list[dict], model: str | None, stream: bool,
          temperature: float | None, max_tokens: int | None) -> dict:
    body = {
        "model": model or model_of(p),
        "messages": messages,
        "stream": stream,
    }
    if temperature is not None:
        body["temperature"] = temperature
    if max_tokens:
        body["max_tokens"] = max_tokens
    return body


def _upstream_message(r) -> str:
    """从对方的错误响应里抠一句人话（OpenAI 兼容格式是 error.message）。"""
    txt = (r.text or "").strip()
    try:
        data = r.json()
    except Exception:  # noqa: BLE001
        data = None
    if isinstance(data, dict):
        err = data.get("error")
        if isinstance(err, dict):
            msg = err.get("message") or err.get("msg") or ""
            if msg:
                return str(msg)[:200]
        if isinstance(err, str) and err:
            return err[:200]
        for k in ("message", "detail"):
            if data.get(k):
                return str(data[k])[:200]
    return re.sub(r"\s+", " ", txt)[:200]


def raise_for_status(r, p: dict) -> None:
    if r.status_code >= 400:
        key = (p or {}).get("api_key") or ""
        detail = scrub(_upstream_message(r), key)
        raise ProviderError(
            scrub("HTTP %s：%s" % (r.status_code, detail), key),
            status=r.status_code,
            detail=detail,
        )


async def chat_once(p: dict, messages: list[dict], model: str | None = None,
                    temperature: float | None = None, max_tokens: int | None = None,
                    timeout: float = 180) -> str:
    """发一次非流式请求，返回文本。"""
    payload = _body(p, messages, model, False, temperature, max_tokens)
    try:
        async with _http(timeout) as c:
            r = await c.post(chat_url(p), json=payload, headers=headers_of(p))
            raise_for_status(r, p)
            data = r.json()
    except ProviderError as exc:
        # 统一翻成人话，同时保留状态码和对方原话，控制台/App 都要用
        raise ProviderError(friendly_error(exc, p), status=exc.status, detail=exc.detail) from exc
    except Exception as exc:  # noqa: BLE001
        raise ProviderError(friendly_error(exc, p)) from exc

    choices = data.get("choices") or []
    if not choices:
        raise ProviderError("对方返回里没有 choices：%s" % scrub(str(data)[:160], p.get("api_key")))
    msg = choices[0].get("message") or {}
    return msg.get("content") or ""


async def chat_stream(p: dict, messages: list[dict], model: str | None = None,
                      temperature: float | None = None, timeout: float = 300):
    """流式请求，逐段 yield 文本。"""
    payload = _body(p, messages, model, True, temperature, None)
    try:
        async with _http(timeout) as c:
            async with c.stream("POST", chat_url(p), json=payload, headers=headers_of(p)) as r:
                if r.status_code >= 400:
                    text = (await r.aread()).decode("utf-8", "replace")
                    snippet = text[:300]
                    raise ProviderError(
                        scrub("HTTP %s：%s" % (r.status_code, snippet), p.get("api_key")),
                        status=r.status_code,
                        detail=snippet[:200],
                    )
                async for raw in r.aiter_lines():
                    raw = (raw or "").strip()
                    if not raw or not raw.startswith("data:"):
                        continue
                    chunk = raw[5:].strip()
                    if chunk == "[DONE]":
                        break
                    try:
                        item = json.loads(chunk)
                    except json.JSONDecodeError:
                        continue
                    if item.get("error"):
                        raise ProviderError(scrub(str(item["error"])[:200], p.get("api_key")))
                    for choice in item.get("choices") or []:
                        piece = ((choice.get("delta") or {}).get("content")) or ""
                        if piece:
                            yield piece
    except ProviderError as exc:
        raise ProviderError(friendly_error(exc, p), status=exc.status, detail=exc.detail) from exc
    except Exception as exc:  # noqa: BLE001
        raise ProviderError(friendly_error(exc, p)) from exc


async def list_models(p: dict, timeout: float = 12) -> list[str]:
    """调对方的 /models 拉列表；拉不到就返回空数组（不抛错）。"""
    try:
        async with _http(timeout) as c:
            r = await c.get(models_url(p), headers=headers_of(p))
            if r.status_code >= 400:
                return []
            data = r.json()
        items = data.get("data") if isinstance(data, dict) else data
        out = []
        for m in items or []:
            name = m.get("id") if isinstance(m, dict) else None
            if name:
                out.append(name)
        return out
    except Exception:  # noqa: BLE001
        return []


async def test(p: dict, timeout: float = 20) -> dict:
    """用最小请求验证连通性和 key，返回 {reachable, latency_ms, model, reply}。

    注意：思考型模型（qwen3、deepseek-reasoner）会先把 token 花在 reasoning 上，
    max_tokens 太小的话 content 会是空串。所以先给 64，空就放宽到 512 重试一次，
    reply 才是真的答案而不是空。
    """
    model = model_of(p)
    messages = [{"role": "user", "content": "只回复两个字：ok"}]
    started = _now_ms()
    reply = await chat_once(p, messages, model=model, max_tokens=64, timeout=timeout)
    if not (reply or "").strip():
        reply = await chat_once(p, messages, model=model, max_tokens=512, timeout=timeout)
    return {
        "reachable": True,
        "latency_ms": _now_ms() - started,
        "model": model,
        "reply": (reply or "").strip()[:40],
    }


def _now_ms() -> int:
    import time

    return int(time.time() * 1000)

# ---------------------------------------------------------------- 双槽位：对话 / 看图

def _roles_of(cfg: dict) -> dict:
    roles = cfg.get("roles") or {}
    return roles if isinstance(roles, dict) else {}


def default_roles(cfg: dict) -> dict:
    """缺 roles 时用 active + activeModel 迁移出 chat，vision 默认关闭。"""
    p = active(cfg)
    chat = {"provider": (p or {}).get("id", ""), "model": model_of(p) if p else ""}
    return {"chat": chat, "vision": {"enabled": False, "provider": "", "model": ""}}


def roles_of(cfg: dict | None = None) -> dict:
    cfg = cfg or load()
    roles = _roles_of(cfg)
    fallback = default_roles(cfg)
    chat = roles.get("chat") if isinstance(roles.get("chat"), dict) else {}
    vision = roles.get("vision") if isinstance(roles.get("vision"), dict) else {}
    chat_out = {
        "provider": (chat.get("provider") or fallback["chat"]["provider"] or ""),
        "model": (chat.get("model") or fallback["chat"]["model"] or ""),
    }
    vision_out = {
        "enabled": bool(vision.get("enabled", False)),
        "provider": str(vision.get("provider") or ""),
        "model": str(vision.get("model") or ""),
    }
    return {"chat": chat_out, "vision": vision_out}


def role_target(cfg: dict, role: str) -> tuple[dict | None, str]:
    """返回 (provider, model)。role = chat | vision。"""
    roles = roles_of(cfg)
    item = roles.get(role) or {}
    pid = item.get("provider") or ""
    p = find(cfg, pid) if pid else None
    if p is None:
        p = active(cfg)
    model = item.get("model") or (model_of(p) if p else "")
    return p, model


def vision_state(cfg: dict | None = None) -> dict:
    """给接口用：两个槽位的当前状态 + mode（direct / relay / off）。"""
    cfg = cfg or load()
    roles = roles_of(cfg)
    chat_p, chat_model = role_target(cfg, "chat")
    vis_p, vis_model = role_target(cfg, "vision")
    vis_enabled = roles["vision"]["enabled"]

    chat_vision = bool((chat_p or {}).get("vision")) or default_vision(chat_model)
    same = bool(vis_enabled and vis_p and chat_p and vis_p.get("id") == chat_p.get("id") and vis_model == chat_model)
    if same and chat_vision:
        mode = "direct"
    elif vis_enabled and vis_p and vis_model:
        mode = "relay"
    else:
        mode = "off"
    return {
        "chat": {"provider": (chat_p or {}).get("id", ""), "model": chat_model, "visionCapable": chat_vision},
        "vision": {"enabled": vis_enabled, "provider": (vis_p or {}).get("id", ""), "model": vis_model},
        "mode": mode,
    }