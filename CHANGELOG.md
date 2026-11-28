# CHANGELOG

版本号规则：`versionName (versionCode)`，每次改动都升，同一个版本号不允许对应两份不同的包。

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
