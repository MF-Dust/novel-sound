# Linux 番茄账号登录 + 书架同步 — 交接说明

> 交接对象：下一个模型 / 维护者  
> 仓库：`/home/mf/novel-sound`（分支 `master`，未提交）  
> 目标：在 Linux 上实现番茄官方账号登录，并把账号书架、阅读历史、阅读进度同步到本机（只读，不回写账号）。

---

## 1. 当前结论（先看这段）

- 功能代码已经完成，Linux 可以构建、启动，登录窗口可以打开。
- **空白页问题已定位并修复**：原来的 `https://fanqienovel.com/main/writer/login`（作家专区登录页）在 WebKitGTK 4.1 上渲染为空白/极淡；改用阅读首页 `https://fanqienovel.com/` 后正常渲染，右上角能看到「登录 / 注册」。
- **尚未人工验证的两步**：
  1. 点击右上角「登录」后，官方登录弹窗是否能正常渲染并完成手机号 + 验证码。
  2. 登录后点「读取书架」，`session` 是否返回 Cookie、`FanqieAccountService.sync()` 是否能拉到书架/历史/进度。
- 当前 app 已启动：PID `342164`，启动时间 12:34:42，日志 `/tmp/fqapp.log`。重新启动命令见第 4 节。

---

## 2. 需求与实现范围

### 已实现

- 番茄账号登录（各平台）：
  - Android：官方 WebView 登录（原有）
  - iOS/macOS：WKWebView 登录（原有）
  - Windows：WebView2 登录（原有）
  - **Linux：新增 WebKitGTK 4.1 原生登录窗口**
- 登录态：
  - 无界面读取已保存会话（`session`）
  - 退出登录（`clearSession`）
  - 账号页显示登录状态
- 同步（只读拉取）：
  - 账号书架 → 本机书架（新增/刷新，不删除本机新增的书）
  - 阅读历史 → 本机浏览历史
  - 阅读进度 → 保留较新的本机位置
  - 上次同步时间/结果持久化
  - 可选自动同步：启动后最多每 6 小时一次，失败只记日志
- UI：
  - 我的 → 番茄账号
  - 设置 → 数据 → 番茄账号
  - 登录状态、立即同步、进度/取消、结果统计、自动同步开关、退出登录

### 明确不做

- 不向番茄账号写入：不调用 `bookshelf/add`、`bookshelf/delete`、`read_progress/upload` 等写接口。
- 不重新实现 XAPK 的原生 passport 手机号登录；Linux 使用官方网页登录窗口。
- 不映射番茄书架文件夹/标签到本机分组。
- 不展示账号昵称/头像（只显示登录状态）。

---

## 3. 关键文件

### 新增

| 文件 | 说明 |
| --- | --- |
| `lib/services/fanqie_account_service.dart` | 登录态、会话刷新、退出、同步、上次同步、自动同步 |
| `lib/pages/fanqie_account_page.dart` | 番茄账号页面（档案/经典两套样式） |
| `native/linux/fanqie_login.h` | Linux WebKitGTK 登录窗口接口 |
| `native/linux/fanqie_login.cc` | Linux 登录窗口实现、Cookie 读取、域名白名单 |
| `integration_test/linux_fanqie_account_test.dart` | Linux 账号通道集成测试 |
| `test/fanqie_account_service_test.dart` | 同步服务单测 |
| `test/fanqie_account_page_test.dart` | 账号页 widget 测试 |

### 修改

| 文件 | 说明 |
| --- | --- |
| `lib/services/fanqie_library_capture_service.dart` | 新增 `login()`/`session()`/`logout()`；`collect()` 支持传入 cookie 和 `persist: false` |
| `lib/services/linux_platform.dart` | 把 `fqapp/fanqie_account` 转发给原生桥 |
| `native/linux/bridge.cc` | 注册 `fqapp/fanqie_account` 通道，持有 `FanqieLogin` |
| `native/linux/CMakeLists.txt` | 新增 `webkit2gtk-4.1` 依赖和 `fanqie_login.cc` |
| `lib/main.dart` | 启动时加载账号偏好；本地数据就绪后触发自动同步 |
| `lib/widgets/mine/mine_entries.dart` | 我的页新增「番茄账号」 |
| `lib/widgets/mine/classic_mine_entries.dart` | 经典我的页新增「番茄账号」 |
| `lib/pages/settings_page.dart` | 设置 → 数据新增「番茄账号」 |
| `android/.../FanqieAccountPlugin.kt` | 新增 `session` |
| `ios/Runner/AppDelegate.swift` | 新增 `session` + Cookie 解析复用 |
| `macos/Runner/MainFlutterWindow.swift` | 新增 `session` + Cookie 解析复用 |
| `lib/services/desktop_platform.dart` | macOS 转发 `session`；Windows 调用 `DesktopLogin.session()` |
| `lib/widgets/desktop_login.dart` | Windows 无界面读取会话 + Cookie 解析复用 |
| `.github/workflows/linux.yml` | Linux CI 增加 `webkit2gtk-4.1` |
| `packaging/arch/PKGBUILD` | 运行时依赖增加 `webkit2gtk-4.1` |
| `packaging/arch/DEPENDENCIES.md` | 更新 WebKit 依赖说明 |
| `LINUX.md` / `DEVELOPMENT.md` | 更新 Linux 登录说明 |
| `analysis_options.yaml` | Flutter 工具自动加了 `macos/**`（与本次功能无关，可保留） |

---

## 4. 构建与运行

### 环境（本机已装好）

- Flutter 3.50.0：`/home/mf/.local/opt/flutter`
- Ninja：`/home/mf/.local/bin/ninja`
- `webkit2gtk-4.1`：系统已安装（2.54.3）
- `speech-dispatcher` 系统包缺失，已把 `libspeechd` 解压到：
  - `/home/mf/.local/opt/speechd`
  - 本地 pkg-config：`/home/mf/.local/opt/speechd/pc`
- 运行 `fqapp` 需要 `LD_LIBRARY_PATH` 指向 `libspeechd`。

### 构建

```bash
cd /home/mf/novel-sound
export PATH=/home/mf/.local/bin:/home/mf/.local/opt/flutter/bin:$PATH
export PKG_CONFIG_PATH=/home/mf/.local/opt/speechd/pc
export LD_LIBRARY_PATH=/home/mf/.local/opt/speechd/usr/lib:$LD_LIBRARY_PATH
flutter build linux --debug
```

### 运行

```bash
cd /home/mf/novel-sound/build/linux/x64/debug/bundle
LD_LIBRARY_PATH=/home/mf/.local/opt/speechd/usr/lib ./fqapp
```

- 单实例锁：已有 app 在跑时，再启动会报 `cannot acquire writer lock`；集成测试也会因此启动失败。先 kill 旧进程。
- 日志：`/tmp/fqapp.log`（如果按上面的重定向启动）。

### Linux 集成测试

```bash
cd /home/mf/novel-sound
export PATH=/home/mf/.local/bin:/home/mf/.local/opt/flutter/bin:$PATH
export PKG_CONFIG_PATH=/home/mf/.local/opt/speechd/pc
export LD_LIBRARY_PATH=/home/mf/.local/opt/speechd/usr/lib:$LD_LIBRARY_PATH
flutter test integration_test/linux_fanqie_account_test.dart -d linux
```

---

## 5. 已验证

- `flutter analyze --no-pub`：无问题。
- `flutter test`：4460 通过，16 跳过（Linux 原生改动前跑的全量；之后相关账号/我的页测试也通过）。
- `cargo test --manifest-path rust/Cargo.toml --locked`：340 通过，2 忽略。
- `flutter build linux --debug`：成功。
- Linux 集成测试：通过（`session` 返回 null、`login` 打开窗口、`cancelLogin` 取消、`clearSession` 清理）。
- 截图：
  - `/tmp/login_home2.png`：登录窗口已正常渲染番茄首页，右上角可见「登录 / 注册」。
  - `/tmp/login_fixed.png` / `/tmp/wktest*.png`：旧 writer 登录页空白/极淡的现场。

---

## 6. 空白页问题：已排查结论

### 现象

- 登录窗口标题栏、提示、按钮都正常，但网页内容区域一片白/极淡。
- 页面 `load` 事件正常（`0 STARTED`、`2 COMMITTED`、`3 FINISHED`），没有 `load-failed`。

### 定位过程

1. 写最小 WebKitGTK C 程序 `/tmp/wktest.c`，直接加载 `https://fanqienovel.com/main/writer/login`：
   - 页面加载成功，但渲染同样空白/极淡。
   - 结论：不是 Flutter 对话框布局、不是 `GtkScrolledWindow` 的问题。
2. 用 `/tmp/wkjs.c` 在首页 `https://fanqienovel.com/` 上取 DOM/计算样式：
   - `nodes: 2400`，`bodyBg: rgb(246, 246, 246)`，`bodyColor: rgb(34, 34, 34)`，`bodyOpacity: 1`。
   - 首页在最小 WebKit 中渲染正常。
3. 把 `kLoginUrl` 从 `/main/writer/login` 改成 `https://fanqienovel.com/`：
   - app 登录窗口正常渲染首页（截图 `/tmp/login_home2.png`）。
4. 首页「登录」不是 `<a>`，而是 `DIV.slogin-user-avatar__buttons__item`，点击后由 JS 打开官方登录弹窗。
5. 窗口 1000×700 时「登录/注册」被挤出右侧；改成 1280×800 后可见。

### 结论

- 空白页根因是**作家专区登录页**在 WebKitGTK 4.1 上的渲染兼容问题，不是我们的窗口代码。
- 已改用阅读首页作为登录入口；用户需要点右上角「登录」。
- `WEBKIT_DISABLE_DMABUF_RENDERER=1` 对 writer 页无效，说明不是 DMABUF 渲染器问题。

---

## 7. 当前待验证 / 风险

### P0：真实登录弹窗

- 点击首页右上角「登录」后，官方登录弹窗是否能正常渲染。
- 可能需要处理：
  - 第三方 Cookie：当前 `WEBKIT_COOKIE_POLICY_ACCEPT_NO_THIRD_PARTY`。如果登录 iframe 跨域失败，临时改成 `ACCEPT_ALWAYS` 测试。
  - 新窗口：当前 `onCreate` 返回 `nullptr`，拒绝 `window.open`。如果登录 SDK 用弹窗，需要改成在同一个 WebView 打开。
  - 域名白名单：`fanqienovel.com` / `snssdk.com` / `bytedance.com` / `zijieapi.com`。如果抖音登录跳 `douyin.com`，会被拦截。

### P0：读取书架

- 登录后点「读取书架」，检查：
  - `~/.local/share/fqapp/fanqie-web/cookies.sqlite` 是否写入 `sessionid` / `sessionid_ss` / `sid_tt`。
  - `FanqieLibraryCaptureService.session()` 是否返回非空 Cookie。
  - 账号页是否显示「已登录」。
  - `FanqieAccountService.sync()` 是否能完成采集 + 解析 + 合并。
- 注意：网页登录态与 App 接口可能不完全兼容；如果 `shelf_list` 失败，账号页会显示「书架接口未成功，本次只合并了阅读历史」。

### P1：WebKit 警告

- `GStreamer element autoaudiosink not found. Please install it`
- `(WebKitWebProcess): GLib-GObject-CRITICAL: invalid (NULL) pointer instance`
- 首页仍正常渲染；疑似音频元素/媒体后端。可安装 `gst-plugins-good` / `gst-plugins-base` 排除。

### P1：产品边界

- `CONTRIBUTING.md` 仍写着「登录 / 账号：不做」「上游数据写入：不做」。
- 本次是只读账号同步，但确实新增了登录面；如果要合回上游，需要同步修改这条边界说明。
- 如果只是个人 fork，可以忽略。

### P2：CI / 打包

- `.github/workflows/linux.yml` 已加 `webkit2gtk-4.1`，未跑 CI。
- `packaging/arch/PKGBUILD` 已加 `webkit2gtk-4.1`，未跑 `makepkg`。
- `packaging/arch/DEPENDENCIES.md` 已更新说明。

### P2：测试覆盖

- 集成测试只覆盖 `session` / `login` / `cancelLogin` / `clearSession`，不覆盖真实登录和 Cookie 读取。
- 账号页/服务单测已覆盖同步合并、退出、自动同步间隔。

---

## 8. 建议的下一步（按优先级）

1. **启动 app，真人登录**：
   ```bash
   cd /home/mf/novel-sound/build/linux/x64/debug/bundle
   LD_LIBRARY_PATH=/home/mf/.local/opt/speechd/usr/lib ./fqapp
   ```
   我的 → 番茄账号 → 登录番茄账号 → 点右上角「登录」。
2. 完成手机号 + 验证码，观察登录弹窗是否正常。
3. 点「读取书架」，看账号页状态和日志。
4. 如果登录弹窗空白/无法完成：
   - 给 `fanqie_login.cc` 加 `console-message`、`load-failed`、`resource-load-failed` 日志。
   - 试 `WEBKIT_COOKIE_POLICY_ACCEPT_ALWAYS`。
   - 试允许 `window.open`（`onCreate` 返回同一 WebView 或新 WebView）。
   - 用首页登录 DIV 的点击逻辑找直接登录 URL/iframe。
   - 仍不行则考虑 Chromium/CDP（需安装 chromium）或原生 passport 登录（复杂）。
5. 验证 `session` 返回 Cookie 后，跑一次 `sync()`，确认书架/历史/进度合并。
6. 清理临时调试文件（`/tmp/wk*.c`、`/tmp/wk*` 二进制、截图），确认是否保留集成测试。
7. 决定是否更新 `CONTRIBUTING.md` 的登录/账号边界。

---

## 9. 关键代码速查

- Linux 登录 URL：
  - `native/linux/fanqie_login.cc` → `kLoginUrl = "https://fanqienovel.com/"`
- Cookie 读取：
  - `kCookieOrigin = "https://fanqienovel.com/"`
  - `readWindowCookies()` / `readSession()`
- 登录窗口尺寸：
  - `gtk_window_set_default_size(dialog, 1280, 800)`
- 域名白名单：
  - `allowedHost()` / `allowedUri()`
- 新窗口策略：
  - `onCreate()` 返回 `nullptr`
- 第三方 Cookie：
  - `webkit_cookie_manager_set_accept_policy(..., WEBKIT_COOKIE_POLICY_ACCEPT_NO_THIRD_PARTY)`
- Dart 侧可用性：
  - `FanqieAccountService.available => !kIsWeb`（Linux 已为 true）
- Linux 通道转发：
  - `lib/services/linux_platform.dart` → `if (channel == 'fqapp/fanqie_account') ...`
- 同步实现：
  - `lib/services/fanqie_account_service.dart` → `sync()`
  - `FanqieLibraryCaptureService.collect(persist: false)`
  - `FanqieLibraryImportService.prepare()/merge()`

---

## 10. 常用命令

```bash
# 全量分析
cd /home/mf/novel-sound
export PATH=/home/mf/.local/bin:/home/mf/.local/opt/flutter/bin:$PATH
flutter analyze --no-pub

# 账号相关测试
flutter test test/fanqie_account_service_test.dart test/fanqie_account_page_test.dart

# 全量 Flutter 测试
flutter test

# Rust 测试
cargo test --manifest-path rust/Cargo.toml --locked

# Linux 构建
export PKG_CONFIG_PATH=/home/mf/.local/opt/speechd/pc
export LD_LIBRARY_PATH=/home/mf/.local/opt/speechd/usr/lib:$LD_LIBRARY_PATH
flutter build linux --debug
```
