# 大肥鱼控制台

手机上看大肥鱼这台机器过得怎么样，顺便切模型、下模型。

Flutter Android App（Material 3，支持动态取色）+ 一个 FastAPI 控制台后端。

当前版本：**0.13.0 (20)**

仓库：<https://github.com/qmy666999/dafeiyu-console>（私有）
下载：<https://github.com/qmy666999/dafeiyu-console/releases/latest>

![状态页](screenshots/01-status.png)

---

## 目录

```
dafeiyu-console/
├── app/                 Flutter 工程（Android + Web，Web 只用来截图）
│   ├── lib/
│   │   ├── api/         console.dart（后端客户端）、types.dart（数据模型）
│   │   ├── pages/       status / models / providers / settings / appearance / home
│   │   ├── widgets/     ui.dart（胶囊提示、确认框、错误卡）
│   │   ├── app_state.dart      服务器地址 + Token
│   │   ├── appearance.dart     明暗模式、主题色
│   │   └── main.dart
│   ├── test/            25 条测试
│   └── pubspec.yaml
├── backend/
│   ├── console.py       控制台后端（FastAPI，默认 0.0.0.0:9200）
│   ├── providers.py     供应商配置 + OpenAI 兼容客户端
│   ├── bot.py           大肥鱼机器人（按供应商配置说话）
│   ├── restart-console.ps1
│   ├── requirements.txt
│   └── .env.example     只有占位符
├── docs/                任务书、交付说明、补充需求
├── tools/               假后端 mock_console.py、截图脚本
└── screenshots/         交付截图
```

## App 怎么跑

需要 Flutter（stable）和 Android SDK。

```powershell
cd app
flutter pub get
flutter run                 # 插着手机时
flutter build apk --release --target-platform android-arm64
# 出包：app/build/app/outputs/flutter-apk/app-release.apk
```

签名读 `app/android/key.properties`（不进 git）：

```properties
storeFile=C:/matrix-ai/keys/dafeiyu-console.jks
storePassword=***
keyAlias=dafeiyu
keyPassword=***
```

没有这个文件时退回 debug 签名，本地调试不用配。**这个 .jks 必须备份**，丢了以后更新都装不上。

出正式包后复制成两个名字，中文名给用户看、ASCII 名传服务器：

```powershell
$v = "0.8.1"
New-Item -ItemType Directory -Force dist | Out-Null
Copy-Item build\app\outputs\flutter-apk\app-release.apk "dist\大肥鱼服务器-v$v.apk"
Copy-Item build\app\outputs\flutter-apk\app-release.apk "dist\dafeiyu-console-v$v.apk"
(Get-FileHash "dist\dafeiyu-console-v$v.apk" -Algorithm SHA256).Hash
```

跑测试：

```powershell
cd app
flutter test
```

## 连哪个后端

App 里存着两个内置地址，设置页一键切换：

| 场景 | 地址 | 说明 |
| --- | --- | --- |
| 在家同一 Wi-Fi | `http://192.168.31.154:9200` | 直连电脑的 9200，最快 |
| 出门 | `https://qmypc.tail7337aa.ts.net:8443/console` | Tailscale serve，手机要开着 Tailscale |

两个地址都要在设置页填 **Token**（后端 `.env` 里的 `CONSOLE_TOKEN`），除了 `/api/ping` 之外所有接口都要
`Authorization: Bearer <token>`。

远程那条是 `tailscale serve`（**不是** Funnel）配出来的，443 留给 Synapse：

```powershell
tailscale serve --bg --https=8443 --set-path /console http://127.0.0.1:9200
# 撤销
tailscale serve --https=8443 off
```

## 后端怎么跑

```powershell
cd backend
python -m venv .venv
.\.venv\Scripts\pip install -r requirements.txt
copy .env.example .env      # 然后把 CONSOLE_TOKEN 改成自己的随机串
.\.venv\Scripts\python -m uvicorn console:app --host 0.0.0.0 --port 9200
```

`console.py` 里的路径（`C:\matrix-ai`、各个 venv、bot.env）是照着开发这台机器写的，
换机器要改 `BASE` 那几行。

自测后端：

```powershell
curl http://127.0.0.1:9200/api/ping
curl -H "Authorization: Bearer <token>" http://127.0.0.1:9200/api/status
curl -H "Authorization: Bearer wrong" http://127.0.0.1:9200/api/status   # 401
```

## 两个页面

- **状态**：Synapse / 大肥鱼 / 语音服务 / 模型 四行状态，磁盘、CPU、内存、已运行时间；
  下拉刷新，前台每 30 秒自动刷一次，切后台就停；异常的一行用 `colorScheme.error` 标出来；
  点任意一行看详情；底部「重启大肥鱼」（二次确认）和「更多」。
  第四行显示当前用的是哪家供应商、哪个模型、本机还是云端、支不支持看图。
- **模型**：两个 Tab。
  - 「本机模型」：列出 Ollama 已下载的模型和大小，当前那个带「在用」；点别的模型 → 确认 → 切换（只改配置，不重启机器人，下一条消息生效）；
    右上角 `＋` 输入模型名下载，进度条实时走，下载期间其他操作先停；左滑删模型（两道确认）。
  - 「供应商」：列出所有供应商，在用那家打勾；点一家展开模型列表，点模型即切换（同样只改配置、不重启）；
    长按可编辑 / 删除（当前在用的不给删）。右上角 `＋` 打开新增页。
- **设置**：外观、服务器地址、Token、关于，都是二级页。

## 双模型分工

对话模型和看图模型是两个独立槽位，存在 `providers.json` 的 `roles` 里：

```json
"roles": {
  "chat":   { "provider": "deepseek",     "model": "deepseek-chat" },
  "vision": { "enabled": true, "provider": "local-ollama", "model": "qwen3-vl:4b" }
}
```

- 文字消息只走 `roles.chat`。
- 图片消息三种路径：`direct`（主模型自己支持看图，原图直发）、`relay`（看图模型先描述，再把描述交给对话模型）、
  `off`（没配或失败，降级成「看不清」照样用文字回）。
- 看图提示词写死、20 秒超时、同一张图只描述一次（LRU 128）；看图失败**不影响**文字回复。
- 状态页两张卡各自「换」，设置页有「用独立的看图模型」开关，看图 Tab 里有「测试看图」。

## 对话规则（谁能和它说话）

状态页服务区第 5 行「对话规则」进设置页：

- **谁能和它说话**：所有人都可以 / 只有名单里的人 / 名单里的人不行，选中即保存。
- **名单**：只对「只有名单里的人」「名单里的人不行」两种模式出现，可加可删；房主 @me 永远在白名单里，不能移除。
- **按人设置**：开关「允许和它聊天 / 可以主动找他 / 给他发语音 / 给他发表情包」，可以设「只聊这些话题（软引导）」「不提这些话题（命中就硬拦）」「额外要求（追加到人设）」。开关和标签都是点一下立即保存，失败会退回原值并提示。
- 规则按**发送者**判断，群聊里也一样：群里谁能触发它，看的是那个人自己的规则。

规则文件在后端 C:\matrix-ai\access_rules.json（不进 git，样例见 ackend/access_rules.example.json）。改完下一条消息就生效，不用重启机器人。

## 切换模型

切换只改后端配置，机器人每条消息重读一次 `providers.json`，所以**不重启、不等 10–40 秒**。

- 界面上没有全屏遮罩：顶部一条 3dp 的来回滚动进度条 + 一行「正在切换到 …」小字，别处照常能点；
- 切换中的模型行只是压暗；连点两次只发一次请求；
- 成功给胶囊提示，失败在顶部留具体原因和「重试」，6 秒后自己消失；
- 状态页在切换完成后自动刷新（不等 30 秒定时器）。

## 供应商

模型不再只有本机 Ollama 一家。任何兼容 OpenAI `/v1/chat/completions` 的服务都能挂上去：

| 快速添加 | 接口地址 | 默认模型 |
| --- | --- | --- |
| DeepSeek | `https://api.deepseek.com/v1` | `deepseek-chat` |
| 通义千问 | `https://dashscope.aliyuncs.com/compatible-mode/v1` | `qwen-plus` |
| Kimi | `https://api.moonshot.cn/v1` | `moonshot-v1-8k` |
| 智谱 | `https://open.bigmodel.cn/api/paas/v4` | `glm-4-flash` |
| 硅基流动 | `https://api.siliconflow.cn/v1` | `Qwen/Qwen2.5-7B-Instruct` |
| 本机 Ollama | `http://192.168.31.154:11434/v1` | `qwen3:14b` |

新增页能「拉取列表」把对方的模型拉回来，能勾「这个模型支持看图」（云端多数不支持，默认不勾），
能「测试连接」——成功会告诉你往返多少毫秒、它回了什么；失败会显示对方原话，例如
`DeepSeek 返回 401 鉴权失败：API key 不对或过期了。（对方说：Authentication Fails…）`。

配置存在服务器上的 `C:\matrix-ai\providers.json`（**不提交**，已在 `.gitignore` 里）。
API Key 只在后端落地，接口只回 `sk-xxxx****`。

「支持看图」按模型自动判断：后端有一张已知模型表（`VISION_BY_MODEL`），App 的勾选框默认值跟着同一套规则走
（`app/lib/vision.dart`），拿不准的默认不勾——宁可让用户自己勾，也不要把图片悄悄发给看不了图的云端模型。
不支持的供应商收到图片时，机器人下载之前就直接回「我现在用的这个模型看不了图，换回本地的就能看。」；
状态页那一行也会用更淡的字色写「不支持看图」。

## 外观

「设置 → 外观」里可以选：

- 明暗：跟随系统 / 浅色 / 深色
- 主题色来源：跟随壁纸（Material You，需要 Android 12 及以上）/ 自选颜色（六个预设色）

设置全存本机（`shared_preferences`），改完立刻生效，不用重启。
Android 12 以下「跟随壁纸」会置灰，并在下面说明原因。

实现上 `DynamicColorBuilder` 真的接进了主题：动态色可用时由 `schemeFromDynamic()` 把系统给的
一整套颜色角色搬过来，而不是只拿主色当种子。

## 应用内更新

「设置 → 关于 → 检查更新」。

- 清单：`https://qmypc.tail7337aa.ts.net/updates/console.json`（和 FluffyChatX 的 `latest.json` 同目录、互不覆盖）
- 比的是 `version_code`（整数），不是版本名字符串
- 有新版本：对话框显示版本号、大小、更新说明；点「立即更新」下载到 `<缓存>/update/`，显示百分比 / 已下载 / 大小 / 速度，可取消
- 下载完先比对 `sha256`，对不上就删掉并提示「文件校验失败」，绝不装坏包
- 校验通过后用自己声明的 `FileProvider`（authority `${applicationId}.fileprovider`）拉起系统安装器
- 检查失败不弹错误框，只在页面里写「检查失败：<具体原因>」+ 重试

发版顺序：升版本 → 构建 → 传 APK 到 `C:\matrix-ai\updates\` → **最后**改 `console.json`
（顺序反了，用户会拿到新清单配旧包、校验失败）。

## 错误提示

所有网络错误都要说清楚是哪一步、打的是哪个地址，例如：

```
连不上服务器
连不上 192.168.31.154:9200（服务没启动、端口不对，或被跨域拦截）
请求地址：http://192.168.31.154:9200/api/status
```

HTTP 错误还会带上响应片段，方便一眼看出是不是打到了别的服务（比如 Synapse 的 HTML 404）。

## 改动的规矩

1. **每次改动都要升 `versionCode` 和 `versionName`**，同一个版本号不许对应两份不同的包。
2. 提交前扫一遍密钥，三条都必须是空的：

   ```powershell
   # 1) .env 没被跟踪
   git status --porcelain | Select-String '\.env'

   # 2) 仓库里没有机器人密码（扫的时候把 <机器人密码> 换成真值，别把真值写进仓库）
   git grep -n "<机器人密码>"

   # 3) 没有真 token，只有占位符
   git grep -n -i "CONSOLE_TOKEN\|ADMIN_TOKEN\|Bearer "
   ```

3. `CHANGELOG.md` 每次都要写，不写不算交付。

## 截图

`screenshots/` 里的图是 Flutter Web 构建 + headless Edge 在 412×915 下截的，
脚本在 `tools/`：`make_seeds.mjs`（把地址和 Token 写进 localStorage）和 `probe.mjs`（CDP 驱动）。

## License

MIT，见 [LICENSE](LICENSE)。

## 断线自动恢复

网络一断，状态页不会停在那儿等死：

- 失败后每 5 秒打一次 `GET /api/ping`（不需要 token），通了立刻把所有数据重新拉一遍；
- 手机换网 / 回到前台会马上补试一次；
- 错误卡片上会显示「正在自动重试…（N 秒后）」，数字真的在倒数；点「立即重试」立刻重来并重置倒计时；
- 连不上满 5 分钟后放宽到 15 秒一次，文案跟着变；
- 恢复成功弹一个短胶囊「已恢复连接」，不弹框。

## 账号与群聊管理

状态页「服务」下面有一块「管理」：

- **账号管理**：13 个用户按「房间数 / 消息数 / 最后活跃」列出来，自动标「疑似废弃」；点进去能重置密码、改显示名、设管理员、禁用、恢复、删除。
- **群聊管理**：房间按人数和消息数排序，自动标「疑似废弃」（没人、没消息、只有一个人、90 天没消息、名字乱码）；点进去能踢人、改名、清空历史、解散。
- 房主受保护：后端直接拒绝禁用/删除房主，也拒绝把房主踢出房间或取消管理员。
- 删除账号和解散房间都要在弹窗里手动输入 user id / 房间名，确认文本对不上后端也不干；每次危险操作都会往 `logs/admin-audit.log` 追加一行。
- 数据来自 Synapse 管理 API + 本地 SQLite 只读统计，`admin_ops.py` / `synapse_stats.py` / `sync_admin_db.py` 都在 `backend/` 里。

## 速度

- `/api/status`：四个服务并发探测 + 每项 1 秒硬超时 + 结果缓存 3 秒，局域网实测 **200 毫秒左右**（原来是 2 秒）。
- `/api/health`：只校验 token + 回服务器时间，**不探测服务**，「测试连接」走这个接口，热态 1–6 毫秒。
- 探活和状态请求超时 3 秒；地址填错时错误卡片里直接有「用远程地址 / 用局域网地址」一键切换。

## 消息搜索

状态页 →「管理」→「消息搜索」。打两个字，回车或点箭头。可以按房间筛，命中词高亮，每页 30 条。

后端接口 `GET /api/search?q=&room=&limit=&offset=`，只读查 Synapse 的 SQLite（`events` + `event_json`），1.5 秒超时。

## 定时任务

状态页 →「管理」→「定时任务」。每个任务写清楚：名字、说什么、发到哪个房间、多久一次（每天 / 每 N 分钟 / 只一次）。

任务存在 `C:\matrix-ai\tasks.json`，后端每 20 秒检查一次；到点用大肥鱼账号登录后把话发出去，结果记在 `lastResult` 里。App 关掉也会跑。
