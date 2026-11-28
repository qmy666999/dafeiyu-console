# 大肥鱼控制台

手机上看大肥鱼这台机器过得怎么样，顺便切模型、下模型。

Flutter Android App（Material 3，支持动态取色）+ 一个 FastAPI 控制台后端。

当前版本：**0.2.0 (2)**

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
│   │   ├── pages/       status / models / settings / appearance / home
│   │   ├── widgets/     ui.dart（胶囊提示、确认框、错误卡）
│   │   ├── app_state.dart      服务器地址 + Token
│   │   ├── appearance.dart     明暗模式、主题色
│   │   └── main.dart
│   ├── test/            6 条测试
│   └── pubspec.yaml
├── backend/
│   ├── console.py       控制台后端（FastAPI，默认 0.0.0.0:9200）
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
flutter build apk --release # 出包：app/build/app/outputs/flutter-apk/app-release.apk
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

## 三个页面

- **状态**：Synapse / 大肥鱼 / 语音服务 / Ollama 四行状态，磁盘、CPU、内存、已运行时间；
  下拉刷新，前台每 30 秒自动刷一次，切后台就停；异常的一行用 `colorScheme.error` 标出来；
  点任意一行看详情；底部「重启大肥鱼」（二次确认）和「更多」。
- **模型**：列出 Ollama 已下载的模型和大小，当前那个带「在用」；点别的模型 → 确认 → 切换（会重启大肥鱼）；
  右上角 `＋` 输入模型名下载，进度条实时走，下载期间其他操作先停；左滑删模型（两道确认）。
- **设置**：外观、服务器地址、Token、关于，都是二级页。

## 外观

「设置 → 外观」里可以选：

- 明暗：跟随系统 / 浅色 / 深色
- 主题色来源：跟随壁纸（Material You，需要 Android 12 及以上）/ 自选颜色（六个预设色）

设置全存本机（`shared_preferences`），改完立刻生效，不用重启。
Android 12 以下「跟随壁纸」会置灰，并在下面说明原因。

实现上 `DynamicColorBuilder` 真的接进了主题：动态色可用时由 `schemeFromDynamic()` 把系统给的
一整套颜色角色搬过来，而不是只拿主色当种子。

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
