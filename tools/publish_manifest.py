import json, hashlib, os, urllib.request

apk = r"app\build\app\outputs\flutter-apk\app-release.apk"
size = os.path.getsize(apk)
h = hashlib.sha256()
with open(apk, "rb") as f:
    for chunk in iter(lambda: f.read(1 << 20), b""):
        h.update(chunk)
sha = h.hexdigest().upper()

data = {
    "version_code": 8,
    "version_name": "0.6.0",
    "display_name": "大肥鱼服务器 v0.6.0",
    "apk_url": "/updates/dafeiyu-console-v0.6.0.apk",
    "sha256": sha,
    "size": size,
    "min_version_code": 1,
    "changelog": [
        "新增对话规则：谁能和它说话（所有人 / 仅名单内 / 名单外）",
        "按人设置：允许聊天、主动找、语音、表情包、只聊和不提的话题、额外要求",
        "状态页新增「对话规则」入口，房主不可移除",
        "修复供应商标记：DeepSeek 现在正确显示「不支持看图」",
    ],
}
path = r"C:\matrix-ai\updates\console.json"
with open(path, "w", encoding="utf-8", newline="\n") as f:
    json.dump(data, f, ensure_ascii=False, indent=2)
    f.write("\n")
print("wrote", path, size, sha)

remote = urllib.request.urlopen("https://qmypc.tail7337aa.ts.net/updates/console.json", timeout=20).read().decode("utf-8")
got = json.loads(remote)
print("remote:", got["version_code"], got["version_name"], got["size"], got["sha256"][:12], got["display_name"])
print("match:", got["sha256"] == sha and got["size"] == size)