# CHANGELOG

版本号规则：`versionName (versionCode)`，每次改动都升，同一个版本号不允许对应两份不同的包。

## 0.6.0 (8) — 2026-11-29

### 新增

- **对话规则：谁能和它说话、按人设话题和权限。**
  - 后端新模块 `bot/access.py`：`C:\matrix-ai\access_rules.json` 存 `global.mode`（everyone / whitelist / blacklist）、白名单、黑名单、`per_user[]`（允许聊天 / 主动找 / 语音 / 表情包 / 只聊的话题 / 不提的话题 / 额外要求）。原子写 + `ensure_ascii=False` + mtime 缓存，读坏了回退上一次的好配置。
  - 房主 `@me` 永远在白名单，不能移除、不能被 `enabled=false`；删规则也不能删房主那条。
  - 机器人按**发送者**判断（群聊一样）：名单外 / 黑名单内 / 被禁言 → 静默不回；命中「不提的话题」（含同义词，如「选举」命中「政治」）→ 直接回「这个我不聊。」且**不发请求**；「只聊的话题」是软引导，拼进系统提示；语音、表情包按人开关。
  - 控制台新增 `GET /api/access`、`PUT /api/access/global`、`PUT|DELETE /api/access/user/{user_id}`、`GET /api/directory/users`（显示名 + 头像 + 房间数，缓存 5 分钟，拿不到显示名回退 id 前缀）。
- **App 新增对话规则页**：状态页服务区第 5 行「对话规则」进去。三种模式单选即存、名单可管理、「按人设置」列表、选人页支持按中文名搜、单人页四个开关 + 话题标签 + 额外要求，全部点一下立即保存，失败回滚并给原因。

### 修改

- 版本升 `0.6.0 (8)`；测试 18 → 21 条（新增对话规则解析、显示名回退、话题去重三条）。
- `providers.json` 的 `deepseek` 从 `vision: true` 纠正为 `false`（之前勾错了，会把图发给看不见图的模型）。
- 「大肥鱼正在用」卡片的副标题不再重复「云端」（徽标已经写过一次）。
## 0.5.0 (7) — 2026-11-29

### 修改

- **界面重排：模型并进状态页，底部从三个 Tab 变成两个（状态 / 设置）。**
  - 状态页顺序：服务 → 大肥鱼正在用 → 模型 → 这台机器 → 撑满宽度的「重启大肥鱼」。
  - 服务只留 4 行：Synapse / 大肥鱼 / 语音服务 / 性格（点性格直接进编辑页）。
  - 「大肥鱼正在用」卡片：`供应商 · 模型` + `位置 · 支持/不支持看图` + 右侧「换」；云端带 secondary 徽标。
  - 模型区自带分段控件（本机模型 / 供应商），标题行右侧是「＋ 下载模型」/「＋ 新增供应商」，切到哪段做对应的事。
  - 设置页只留连接（服务器地址 / Token）+ 外观 + 关于（检查更新 / MIT License），性格和模型入口都从设置页移除。
- **分块加载、分块报错**：`/api/status`、`/api/persona`、`/api/models`、`/api/providers` 各自请求、各自渲染。
  首屏先出骨架，某个接口失败只在那一块显示错误卡（标题 + 原因 + 请求地址 + 响应片段 + 重试），不再整页红屏。
  下拉刷新和右上 ⟳ 刷全部，30 秒自动刷新只刷 `/api/status`。

### 修复

- 分段控件改成自己画的 `_SegmentBar`：Material 的 `SegmentedButton` 在 412dp 宽、和文字按钮同一行时会把「本机模型」压成两行甚至裁字。

## 0.4.0 (5) — 2026-11-29

### 新增

- **大肥鱼性格可以在 App 里查看和编辑**：设置页第一行进「大肥鱼性格」，副标题显示当前字数。
  - 只读态：全文可滚动、可选中、可一键复制；顶部「N 字 · 最后修改 HH:MM:SS」。
  - 编辑态：等宽多行、右上角「完成」、底部 取消 / 保存、顶部实时字数与 20000 字上限。
  - 保存成功给胶囊「已保存，下一条消息生效」；失败把后端原话拼进去。
  - 未保存返回要确认；「恢复默认」二次确认；下拉刷新；底部固定一行说明不用重启。
- 后端新增 GET/PUT /api/persona、GET /api/persona/backups、POST /api/persona/restore、
  POST /api/persona/reset：非空、≤20000 字、先备份（只留最近 20 份）、.tmp + os.replace 原子写、显式 UTF-8。

### 修改

- 人设从 bot/feiyu_persona.py 搬到独立文件 `persona.md`（2095 字），原全文保留为 FALLBACK_PERSONA。
- 机器人每条消息重新读 persona.md（按 mtime 缓存），读不到/读坏用内置兜底，不会崩、不会没回复。
## 0.3.1 (4) — 2026-11-29

### 修改

- **切换模型不再重启机器人**：后端只改配置（`providers.json` 原子写），机器人每条消息重新读一次配置，
  下一条消息就用新模型。切换接口从「等 10–40 秒重启」变成几十到几百毫秒返回。
- **切换时的界面不再阻塞**：去掉全屏 `BlockingDialog`，改成页面顶部一条 3dp 的来回滚动进度条
  + 一行 13sp 小字「正在切换到 …」；期间 Tab、列表、按钮都照常能点，切换中的那几行只是压暗。
- 切换完成的提示仍是胶囊 toast；失败会留在顶部显示具体原因并提供「重试」，6 秒后自动消失。
- 连点两次只发一次请求，第二次会提示「正在切换中」。
- 状态页在切换完成后自动刷新，不用等 30 秒定时器。

### 修复

- **看图标记按模型判断**：`providers.py` 增加 `VISION_BY_MODEL` 表与 `default_vision()`，
  没勾选时按模型名推断（DeepSeek / qwen-max / moonshot-v1 等纯文本模型默认「不支持」）。
  - App 的新增供应商页勾选框默认值同步这套规则（新增 `app/lib/vision.dart`）。
  - 状态页用不同的字重/颜色区分「支持看图」和「不支持看图」。
  - 机器人遇到 `vision=false` 的供应商，下载图片之前就直接回
    「我现在用的这个模型看不了图，换回本地的就能看。」（以前会被人格润色成别的说法）。

## 0.3.0 (3) — 2026-11-28

### 新增

- **模型供应商**：模型不再只有本机 Ollama 一家，可以挂任意兼容 OpenAI `/v1/chat/completions` 的服务
  （DeepSeek、通义千问、Kimi、智谱、硅基流动，或自建）。
  - 模型页分成两个 Tab：「本机模型」「供应商」。
  - 供应商列表显示在用那家、模型名、局域网/云端、是否支持看图。
  - 新增供应商页：六个一键填写（自动补名称、接口地址、默认模型）、拉取模型列表、按需勾「支持看图」、测试连接、保存。
  - 点一个模型即切换（二次确认，会重启大肥鱼）；长按可编辑 / 删除；当前在用的那家不给删。
  - 状态页第 4 行从「Ollama」变成「模型」，显示 `供应商 · 模型 · 本机/云端 · 看图`。
- 后端新增 `/api/providers`（增删改查）、`/api/providers/{id}/test`、`/api/providers/{id}/models`、
  `/api/bot/provider`；`/api/status` 与 `/api/bot` 带上当前供应商信息。

### 修改

- 机器人不再直连 Ollama 原生接口，统一走供应商配置里的 OpenAI 兼容地址。
- 云端供应商不支持看图时，发图会明确回「我现在用的这个模型看不了图，换回本地的就能看。」
- 供应商的 API Key 只在后端落地（`providers.json`），接口只回 `sk-xxxx****` 这种掩码；报错里的 key 也会被打码。
- 供应商自己的 401/429 不再被 App 误报成「控制台 Token 无效」，而是照实显示对方原话。

### 应用内更新（同版本补的打包与安装改动）

- **换成自己的正式签名**：`C:\matrix-ai\keys\dafeiyu-console.jks`（RSA 2048，10000 天），
  配置在 `app/android/key.properties`（不进 git）；没有这个文件才退回 debug 签名。
  ⚠️ 这个 keystore 丢/换，以后所有更新都装不上，只能卸载重装。
- **安装包改名**：本地 `dist/大肥鱼服务器-v0.3.0.apk`；服务器上存 ASCII 名
  `dafeiyu-console-v0.3.0.apk`，App 下载后存成中文名再交给安装器。
- **应用内更新**：设置 → 关于 → 检查更新。拉 `https://qmypc.tail7337aa.ts.net/updates/console.json`，
  按 `version_code` 比大小；有新版本弹框（版本号、大小、更新说明），下载到
  `<缓存>/update/`，带百分比 / 已下载 / 速度，可取消；下完先比对 SHA256，不匹配就删掉并提示；
  校验通过用自己声明的 FileProvider 拉起系统安装器。检查失败只在页面里写原因，不弹错误框。
- 新增 `REQUEST_INSTALL_PACKAGES` 权限、`FileProvider`（authority `${applicationId}.fileprovider`）、
  `res/xml/file_paths.xml`（只暴露 `cache-path update/`）。
- 新增 `app/lib/update/`（清单解析 / 下载 / 校验 / 安装桥）、`app/lib/pages/update.dart`；
  新增依赖 `path_provider`、`crypto`。

## 0.2.0 (2) — 2026-11-28

### 新增

- **外观设置**：设置页多了「外观」二级页。
  - 明暗：跟随系统 / 浅色 / 深色。
  - 主题色来源：跟随壁纸（Material You）/ 自选颜色（六个预设色）。
  - 支持动态取色时，`DynamicColorBuilder` 给的一整套颜色角色会逐项搬进 `ColorScheme`，不是只取主色当种子。
  - Android 12 以下「跟随壁纸」置灰并说明原因。
  - 设置存 `shared_preferences`（`appearance.themeMode` / `appearance.seedSource` / `appearance.seedColor`），改完立刻生效。
- **设置页改成二级菜单**：外观 ›、服务器地址 ›、Token ›、关于 ›。
- 设置页两枚一键地址按钮：「用局域网地址」「用远程地址」。

### 修改

- **版本号统一从 `package_info_plus` 读**，代码里不再写死版本字符串。
- **错误提示带实际请求地址和响应片段**：网络错误、HTTP 错误、非 JSON 响应都会附上 `请求地址：…`；
  4xx/5xx 还会附 `响应片段：…`。之前遇到 404 只能靠手动 curl 猜。
- 默认服务器地址改成 `https://qmypc.tail7337aa.ts.net:8443/console`——443 是 Synapse 的，
  控制台走 `tailscale serve` 开在 8443，只在 tailnet 内可见。
- `describeNetworkError` 认识 Web 上的 `Failed to fetch` / `XMLHttpRequest error`，不再只显示原始英文。

### 修复

- 「测试连接」在地址填错时报成功的问题：现在会照实显示状态码、地址和响应片段。

## 0.1.0 (1) — 2026-11-28

首个可用版本：

- 三个页面：状态、模型、设置。
- 状态页四个服务状态、磁盘 / CPU / 内存 / 运行时间，30 秒自动刷新（后台暂停），异常一行标红。
- 模型页列出已下载模型、切换模型（二次确认，会重启大肥鱼）、下载模型（SSE 实时进度）、左滑删除（两道确认）。
- 设置页服务器地址 + Token（Token 存 `flutter_secure_storage`），测试连接。
- Material 3，种子色 `#7C4DFF`，支持深色模式。
