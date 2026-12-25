# novel-sound 电脑版

基于 ch6vip/novel-sound 的 `762f0b2`，保留 GPL-3.0 许可证和原作者署名。

## 使用

Windows 10/11 x64：解压完整目录后运行 `fqapp.exe`，不要单独移动 EXE。
也可运行 `fqapp-desktop-<版本>-windows-x64-setup.exe` 安装：支持选择安装目录、
开始菜单/桌面快捷方式及卸载，无需管理员权限。卸载保留当前用户的书架、进度和缓存。
首次启动需联网初始化；已下载的书籍及媒体可从应用内离线入口打开。
数据保存在当前用户的应用数据目录，不依赖解压目录。备份使用原版 JSON 格式。
官方网页导入需要 Microsoft Edge WebView2 Runtime，并由用户在官方网页完成登录。
系统朗读使用已安装的 Windows 语音；缺少中文音色时在系统语音设置中安装。

阅读器使用滚轮、方向键或 Page Up/Page Down，宽窗口提供可搜索的侧边目录（`Ctrl + B` 折叠/展开，`F11` 全屏）。
最小化后按后台播放设置继续播放，关闭窗口保存进度并退出。

## 构建和验证

需要 Flutter 3.50.0 / Dart 3.14.0、Rust stable、Visual Studio C++ 桌面工具和 NuGet CLI。
执行 `pwsh -File scripts/build_windows.ps1 -FlutterRoot <Flutter SDK 路径>`。
原生 DLL 由 Windows CMake 构建自动调用 Cargo 编译；C 解密核心由 Rust build.rs 编译。
构建脚本对中文工作区使用临时英文目录联接，不移动源码。
Flutter 插件需要开发者模式或符号链接权限。
普通构建和 Windows CI 使用官方 Flutter SDK，不要求修改 SDK。
需要安装版时，在 release 构建和许可证收集完成后执行
`pwsh -File scripts/build_windows_installer.ps1 -IsccPath <Inno Setup 的 ISCC.exe 路径>`。

Windows 缓存取流必须使用标准文件 URI，不能直接把盘符路径拼在 `file://` 后。

Windows 适配修复可见但未聚焦的窗口被误判为后台、导致只显示首帧的问题，
并保护窗口销毁时的原生回调，避免退出时再次访问已销毁的 Flutter 视图。

[Windows 工作流](.github/workflows/windows.yml) 负责构建与打包，静态检查和测试由 [Checks](.github/workflows/checks.yml) 运行。

## 第三方组件

沿用 Flutter/Rust/C 架构。Windows 播放采用 media_kit/libmpv，系统媒体控制采用 smtc_windows，
文件选择采用 file_selector，系统朗读采用 flutter_tts，窗口管理采用 window_manager。
WebView2 适配器基于 webview_windows 0.4.0，其 MIT 许可和修改说明保存在 third_party/webview_windows。
原项目及第三方许可证随源码/程序一并保留；Flutter 的许可证页面可查看 Dart 依赖许可。
