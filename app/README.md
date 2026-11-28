# dafeiyu-console

大肥鱼控制台 —— 管 `console.py`（FastAPI，默认 9200）的 Android App。Material 3，Flutter。

版本 `0.1.0 (1)`，applicationId `chat.dafeiyu.console`。

## 跑起来

```powershell
flutter pub get
flutter run                       # 有设备时直接跑
flutter build apk --release       # 出 APK：build\app\outputs\flutter-apk\app-release.apk
flutter analyze
flutter test
```

## 连后端

设置页填地址和 Token，地址有两个一键按钮：

| 场景 | 地址 |
|---|---|
| 在家、同一 Wi-Fi | `http://192.168.31.154:9200` |
| 出门（手机开 Tailscale） | `https://qmypc.tail7337aa.ts.net:8443/console` |

远程那条靠电脑上的 tailnet serve（**不带 443，443 是 Funnel 给聊天服务的**）：

```powershell
tailscale serve --bg --https=8443 --set-path /console http://127.0.0.1:9200
```

Token 是 `C:\matrix-ai\.env` 里的 `CONSOLE_TOKEN`，存在系统安全存储里。所有错误提示都会带实际请求的 URL 和响应片段。

## 外观

设置 → 外观：明暗三选一（跟随系统 / 浅色 / 深色）、颜色来源二选一（跟随壁纸 / 自选颜色）、六个预设色块、底部实时预览。改完立刻生效，存 `shared_preferences`，重开还在。设备不支持动态取色时「跟随壁纸」置灰并说明原因。

详细交付说明、8 条验收自测结果、截图见 [交付说明.md](交付说明.md)。

## 目录

```
lib/api/console.dart     后端客户端（超时、Bearer、SSE 下载进度、错误翻译）
lib/api/types.dart       数据模型
lib/app_state.dart       地址 + Token 的存取
lib/appearance.dart      外观设置（明暗 / 颜色来源 / 种子色）+ 动态配色转换
lib/pages/home.dart      NavigationBar 外壳
lib/pages/status.dart    状态页
lib/pages/models.dart    模型页
lib/pages/settings.dart  设置主页 + 服务器二级页
lib/pages/appearance.dart 外观二级页
lib/widgets/ui.dart      胶囊提示 / 确认弹窗 / 错误卡片
tools/                   自测用：假后端、网页版截图脚本（不打包）
screenshots/             交付截图
```
