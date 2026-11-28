# 任务书（App）：大肥鱼控制台 Android App

> **只做这一份。** 全新独立 Flutter 项目，不要复用 FluffyChatX 的代码。
> **前提：后端 `console.py` 已经跑通，7 条验收全过。** 没跑通就先别开始。

# 第二部分：App（给软件 AI）

## 2.1 目标

独立的 Android App，**Material 3**，用来管上面那个后端。

**不要复用 FluffyChatX 的任何代码。全新项目。**

```
项目名：dafeiyu-console
applicationId：chat.dafeiyu.console
技术栈：Flutter（最新 stable）+ Material 3
```

## 2.2 可参考的开源项目

| 项目 | 抄什么 |
|---|---|
| [`JHubi1/ollama-app`](https://github.com/JHubi1/ollama-app)（Apache-2.0） | Ollama API 调用封装、模型列表交互、下载进度 UI |
| [`PocketLLM Lite`](https://github.com/PocketLLM/pocketllm-lite) | 动态 M3 主题引擎的写法 |
| [`Flutter Server Box`](https://github.com/lollipopkit/flutter_server_box) | 状态卡片的信息密度、配色层次 |

> 抄代码要保留 Apache-2.0 的版权声明。
> **只抄 API 层那几十行**，UI 全部自己写（老项目的 Flutter 版本太旧）。

## 2.3 Material 3 要求

```dart
// 动态取色（Material You）
DynamicColorBuilder(
  builder: (light, dark) {
    final fallback = ColorScheme.fromSeed(seedColor: const Color(0xFF7C4DFF));
    return MaterialApp(
      theme: ThemeData(
        colorScheme: light ?? fallback,
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorScheme: dark ?? ColorScheme.fromSeed(
          seedColor: const Color(0xFF7C4DFF), brightness: Brightness.dark),
        useMaterial3: true,
      ),
    );
  },
)
```

依赖：`dynamic_color`, `http`, `flutter_secure_storage`, `shared_preferences`

**硬性要求：**

- 所有颜色走 `colorScheme`，**不许写死 hex**
- 导航用 `NavigationBar`
- 卡片用 `Card.filled` / `Card.outlined`
- 按钮用 `FilledButton` / `FilledButton.tonal`
- 提示用**胶囊**，不要 `SnackBar`
- 动画 ≤ 300ms

## 2.4 三个页面（第一版）

### 页面 1：状态

```
┌─────────────────────────────┐
│  大肥鱼控制台          ⟳    │
├─────────────────────────────┤
│  ● Synapse          正常    │
│  ● 大肥鱼           已停止⚠️ │
│  ● 语音服务         正常    │
│  ● Ollama   正常 · qwen3:14b│
├─────────────────────────────┤
│  磁盘 42.1 / 476 GB         │
│  CPU 12%   内存 63%         │
│  开机 3 天 4 小时            │
├─────────────────────────────┤
│  [重启大肥鱼]  [更多]        │
└─────────────────────────────┘
```

- 下拉刷新 + 每 30 秒自动刷（后台时停）
- 异常项用 `colorScheme.error` 标红
- 点服务卡片 → 底部弹层显示详情

### 页面 2：模型

```
┌─────────────────────────────┐
│  模型                ＋     │
├─────────────────────────────┤
│  ● qwen3:14b    9.0 GB 使用中│
│    bge-m3       1.2 GB      │
│    qwen2.5:7b   4.7 GB      │
└─────────────────────────────┘
```

- 点非当前项 → 弹确认「把大肥鱼切到 xxx？会重启它」→ 调 `/api/bot/model`
- 点 `＋` → 输入模型名（或从常用列表选）→ 下载，**带进度条**
- 左滑删除（可选）
- 下载中其他操作禁用，避免并发拉爆磁盘

### 页面 3：设置

- 服务器地址（默认 `https://qmypc.tail7337aa.ts.net/console`）
- Token
- 「测试连接」按钮 → 打 `/api/ping`
- 版本号

## 2.5 第二版再加

- **账号管理页**：用户列表、建号、改密码、停用
- 注册窗口开关
- 日志尾部查看
- 或者账号管理直接放个 <a> 跳到 `synapse-admin`

**第一版别做这些。**

## 2.6 技术纪律（这些坑已经踩过，别重犯）

1. **启动不要 await 网络**，先出界面再拉数据
2. **所有请求 10 秒超时**
3. **错误必须显示具体原因**（"连接被拒绝 192.168.31.154:9200"），不要只写"失败"
4. **Token 用 `flutter_secure_storage`**
5. **破坏性操作（切换模型、重启、停用）必须二次确认**
6. **不要用 `!` 强制解包**，build 里读异步数据一律判空
7. **不要吞异常**，catch 里至少打印
8. **第一版不做内置更新**，`adb install -r` 手动装
9. **一次只做一个页面**，交付时带截图

## 2.7 App 验收

1. 填地址 + token → 点「测试连接」→ 提示成功
2. 首页显示四个服务状态，大肥鱼停了能看出来
3. 断开电脑 → 显示「连接失败（具体原因）」，**不是灰屏**
4. 模型页列出全部模型，当前模型有标记
5. 点别的模型 → 确认 → 切换成功 → 首页 Ollama 显示新模型
6. 点 `＋` 下载一个小模型（如 `qwen2.5:0.5b`）→ **有进度条**，完成后出现在列表
7. 深色/浅色模式跟随系统
8. 换一张壁纸（Android 12+）→ App 主题色跟着变

---

# 交付与纪律（App）

## 交付要求

```
版本：0.1.0 (1)

【改动清单】
  新建项目 dafeiyu-console
  lib/main.dart             M3 主题 + 路由
  lib/api/console.dart      后端客户端
  lib/pages/status.dart     状态页
  lib/pages/models.dart     模型页
  lib/pages/settings.dart   设置页

【自测结果】逐条对应上面 8 条验收
【截图】三个页面各一张
```

## 安全与纪律

- 一次只做一个页面，做完给截图再进下一个
- 启动不要 await 网络，先出界面
- 错误必须显示具体原因
- 不做内置更新，`adb install -r` 手动装
- 不要用 `!` 强制解包，不要吞异常
