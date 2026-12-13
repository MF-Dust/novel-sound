# Apple Books 全量样式与设计对齐实施计划（`novel-sound` / `fqapp`）

> **状态**：已规划并确认决策（等待后续按需实施，本文件仅记录设计与改动清单）  
> **参考依据**：[apple_books_design_spec.md](./apple_books_design_spec.md)（基于 iOS 27.2.1 `Books.app v13.0` Build `6724.22` 与 iOS 15.6 `Books.app v8.4` Build `5177` 只读逆向提取，严格遵守 Clean-Room 原则，不引入任何 Apple 专有图片、字体或二进制资产）

---

## 一、已确认的设计决策

1. **全面采用真实品牌主色与语义色**：
   - 将此前推测的 `#E85D04` / `#C44D00` / `#FF8A3D` 全局橙色替换回 Apple Books 真实的 **高对比黑白交互键色（`booksKey`：`#000000` 浅 / `#FFFFFF` 深、`BrandColor`：`#262626` / `#FFFFFF`）** 与 **官方青蓝（`booksCyan`：`#009DDC` 浅 / `#2E7CB8` 深）**（用于阅读目标圆环、已读完勾选、链接与进度指示）。
   - 全量引入官方 7 色语义色表：`booksRed`、`booksOrange`、`booksGreen`、`booksCyan`、`booksBlue`、`booksPurple`、`booksMagenta`。
2. **阅读器 HUD 默认现代悬浮胶囊 + 经典底栏兼容开关**：
   - 默认采用 iOS 16–27 标志性的 **右下角悬浮 Liquid Glass 菜单胶囊**（展开目录、主题与设置 `Aa`、搜索、书签、朗读、更多），同时在阅读设置中保留 `useClassicBottomBar` 开关供切换回经典全宽底栏。
3. **全面对齐 iOS 27.2.1 官方 `zh_CN` 术语**：
   - 主导航：`主页` / `书库` / `我的`（对应 Apple Books `Home` / `Library`）。
   - 书库排序与视图：`排序方式`（`最近阅读` / `标题` / `作者` / `手动`）、`显示为`（`网格` / `列表`）、`标记为已读完` / `标记为仍在阅读中`。
   - 阅读器 6 大主题：`原始` / `安静` / `纸张` / `粗体` / `平静` / `专注`，独立切换 `自动` / `浅色` / `深色`。
   - 阅读器翻页：`卷页` / `快速淡入淡出` / `滑动` / `垂直滚动`。
4. **旧阅读主题平滑迁移 + 严格保留自定义背景色**：
   - 保留 `ReaderPreferences.customBackgroundColor` 完整功能与高对比前景色自适应（亮度阈值 `0.179`）。
   - 现有全局四态外观契约保持不变：**浅色 / 深色 / OLED 纯黑（`oledMode`）/ 墨水屏（`einkMode`）**。

---

## 二、当前代码库与目标规范差距总览

| 维度 | Apple Books 真实规范 | 当前 `novel-sound` 现状 | 目标改造模块 |
|---|---|---|---|
| **品牌与交互色** | `BrandColor #262626/#FFFFFF`、`booksKey #000000/#FFFFFF`、`booksCyan #009DDC/#2E7CB8` | 全局 `#E85D04` / `#FF8A3D` 橙色为主色 | `apple_books_design.dart`, `app_theme.dart`, `home_design.dart`, `shell_dock.dart` |
| **衬线/无衬线分级** | 大标题 `32/34pt`、导航标题 `18pt`、分区标题 `22pt`、榜单序号 `26pt`、阅读目标 `72/88pt` 用 **Serif**；列表/元信息/按钮/Tab 用 **Sans** | `Home Serif` 仅用于封面兜底图，其余标题全用无衬线 | `AppleBooksTypography` + 首页/书库/书详/我的/设置页面标题 |
| **封面几何与触感** | 图书 **`1:1.56`**、有声书 **`1:1`** + 右下 `20×20` 耳机徽章；阴影 `(0,8) blur 8`；弹簧 `(1, 300, 30)`；按压 **封面 `0.95` / 按钮 `0.98`** | 书库 `30/41`、首页 `5/7`、详情 `1/1.4`，按压统一 `0.978` (`stiffness 420`) | `AppleBooksCoverFrame`, `HomePressable`, `book_collection_layout.dart`, `home_media_card.dart` |
| **书库网格与列表** | 断点 `{320:2, 500:3, 700:4, 1000:5, 1200:6}`，间距 `24/16`，列表封面 `65×97`（紧凑 `52×78`） | `auto/small/medium/large` 估算，列表 `56×76` | `book_collection_layout.dart`, `book_collection_tiles.dart`, `library_shelf_chrome.dart` |
| **阅读器 6 主题** | `原始/安静/纸张/粗体/平静/专注` + 独立 `自动/浅色/深色` | `米白/青绿/纸张/夜间/墨水屏/雾蓝`（与日夜耦合） | `reader_preferences.dart`, `reader_theme.dart` |
| **标注与高亮色板** | 5 色高亮（黄/绿/蓝/粉/紫）+ 红色下划线，按白/棕褐/灰/夜 4 类底色自适应 RGB | 单一主题色划线/高亮 | `reader_selection_painters.dart`, `reader_paragraph_menu.dart`, `reader_page_selection*.dart` |
| **中文排版联动** | `FontPresets-zh_cn` 15 级 `(fontSize, lineHeight)` 非线性联动曲线（苹方/宋体/楷体/圆体） | 19 级线性字号 + 静态 `1.8` 行高 | `reader_theme.dart`, `reader_preferences.dart` |
| **阅读器菜单与 `Aa`** | 右下角悬浮胶囊 + `Aa` 一屏面板（`A-/A+` + 亮度 + `自动/浅色/深色` + 2×3 主题卡 + 翻页分段 + `自定义主题`）+ `快速淡入淡出` + `BKScrubberCalloutView` | 底部宽 Dock + 2×4 图标宫格需二次点击 | `reader_controls.dart`, `reader_appearance_sheet.dart`, `reader_paged_view.dart`, `reader_chapter_progress.dart` |
| **有声书 & 迷你条** | `64pt` 悬浮迷你条（`maxWidth 398`, `radius 12`, `44×44` 播放键）；精细/半速/四分之一速拖动、`-15s/+15s`、`0.75x–2.0x`、标准睡眠定时 | `228×50` 圆形气泡 + 卡片化图标行 | `audio_floating_player.dart`, `audio_listening_layout.dart`, `audio_control_rows.dart` |

---

## 三、分阶段实施清单

### Phase 1：核心设计令牌、语义色表、衬线排版与弹簧动效
1. **`lib/widgets/apple_books/apple_books_design.dart`**
   - 更新 `AppleBooksPalette`：
     - `brandKey` / `ctaFill`：`0xFF000000`（Light）/ `0xFFFFFFFF`（Dark），`brandCharcoal` `0xFF262626`。
     - `accent` / `booksCyan`：`0xFF009DDC`（Light）/ `0xFF2E7CB8`（Dark）；E-ink 下为 `Colors.black`。
     - 增加全套语义色：`booksRed (#C83C3C / #943434)`、`booksOrange (#FF9500 / #B35D12)`、`booksGreen (#369462 / #286346)`、`booksBlue (#07478E / #1D4675)`、`booksPurple (#545494 / #3F3F6E)`、`booksMagenta (#EF274C / #C93C4D)`、`tableSelection`、`axSeparator`。
     - 严格保留 OLED（`#000000` canvas / `#121214` surface / `#2C2C2E` border）与 E-ink（`#FFFFFF`/`#000000`, `1.0dp` border）逻辑。
   - 新增 `AppleBooksTypography`（基于 `pubspec.yaml` 已打包的 `'Home Serif'`）：
     - `largeTitle`（`34sp` 移动端 / `32sp` 桌面 `w700` Serif）
     - `navBarTitle`（`18sp w700` Serif）
     - `sectionHeader`（`22sp w700` Serif）、`smallSectionHeader`（`17sp w600` Serif）
     - `chartNumber`（`26sp w600` Serif + `tabularFigures`）
     - `goalHeroNumber`（`72sp` / 窄屏 `56sp` `w700` Serif + `tabularFigures`）
     - 同步更新 `AppleBooksLargeTitle` 与 `AppleBooksSectionHeader`。
   - 新增 `AppleBooksSpacing`（`2/4/6/8/12/16/20/24/32/40`）与 `AppleBooksMotion`：
     - `defaultSpring = SpringDescription(mass: 1, stiffness: 300, damping: 30)`
     - `goalCheckSpring = SpringDescription(mass: 1, stiffness: 200, damping: 22)`
     - `readBadgeSpring = SpringDescription(mass: 1, stiffness: 325, damping: 25)`
     - `coverPressedScale = 0.95`、`buttonPressedScale = 0.98`
     - `flipCurve = Cubic(0.395, 0.005, 0.399, 1.0)`、`pushCurve = Cubic(0.497, 0.0, 0.498, 0.996)`
   - 升级 `AppleBooksCoverFrame`：
     - 定义 `kAppleBooksBookAspectRatio = 1 / 1.56` 与 `kAppleBooksAudiobookAspectRatio = 1.0`。
     - 新增 `isAudiobook` 支持：绘制右下角 `20×20` 圆形耳机徽章（`radius 10`, offset `(-4, -4)`, `shadow(0,2) blur 4`, `CupertinoIcons.headphones`）。
     - 对齐 Light 双层投影（`(0,2) blur 4` + `(0,8) blur 8`）与 Dark 投影，E-ink 零阴影 + `1dp` 黑框。
     - 新增 `AppleBooksFinishedBadge`（`#009DDC` 圆点 + 白色对勾，带 `readBadgeSpring` 弹性动画）。
2. **`lib/services/app_theme.dart`**
   - 对齐 `AppTheme.accent = 0xFF009DDC`、`accentDark = 0xFF2E7CB8`、`accentStrong = 0xFF007DB3`，更新全局 `ColorScheme` 与 `appBarTheme.titleTextStyle`（`18sp w700` Serif）。
   - 全局检索并清理孤立硬编码 `0xFFE85D04` / `0xFFC44D00` / `0xFFFF8A3D`（保留设置/我的页面里 iOS 风格彩色图标底块的语义配色）。
3. **`lib/widgets/home/home_design.dart`**
   - 将 `HomePalette` 色彩委托给 `AppleBooksPalette`。
   - `HomePressable` 支持 `pressedScale` 参数（默认按钮 `0.98`，书籍封面传入 `0.95`），弹簧参数统一为 `(mass: 1, stiffness: 300, damping: 30)`。

### Phase 2：全局导航壳层、书库、主页、详情页、搜索与阅读目标
1. **全局导航与壳层**：
   - `lib/root_shell.dart`、`lib/widgets/shell_dock.dart`、`lib/widgets/adaptive_nav_rail.dart`、`lib/widgets/desktop_app_frame.dart`：
     - 根标签文案对齐：`主页`、`书库`、`我的`。
     - `ShellDock` 胶囊选中态改用高对比 `booksKey` 与细腻玻璃边缘高光（OLED/E-ink 严格跳过 `BackdropFilter`）。
2. **书库（`书库`）**：
   - `lib/widgets/wenku/book_collection_layout.dart`：`gridCoverAspectRatio = 1 / 1.56`；`auto` 列数对齐断点 `{<500: 2, <700: 3, <1000: 4, <1200: 5, >=1200: 6}`（间距 `24/16`）。
   - `lib/widgets/shelf/book_collection_tiles.dart`：`ShelfNovelRow` 封面对齐 `65×97`（紧凑 `<380` 用 `52×78`）；网格卡片用 `1 / 1.56`（有声书 `1:1`）+ `0.95` 按压缩放 + 已读完 `#009DDC` 对勾。
   - `lib/pages/library_shelf_chrome.dart` & `lib/widgets/wenku/shelf_options_sheet.dart`：标题使用 `AppleBooksLargeTitle('书库')`，排序/显示文案对齐 `最近阅读 / 标题 / 作者 / 手动`、`网格 / 列表`。
3. **主页 / 详情 / 搜索 / 阅读目标**：
   - `lib/widgets/home/home_masthead.dart`、`home_media_card.dart`、`home_rank_shelf.dart`、`lib/pages/home_feed_slivers.dart`：接入衬线大标题/分区标题/榜单序号（`26sp serif`），封面比例统一 `1 / 1.56`（有声书 `1:1`）。
   - `lib/pages/detail/detail_phone_layout.dart`、`detail_desktop_workspace.dart`、`lib/widgets/detail/detail_archive.dart`、`detail_style.dart`：对齐 `lockup-root` 居中大封面 + 衬线书名 + `50dp` 全圆角主按钮 + `2dp` 描边次按钮 + 等宽 `info-strip` 指标条 + `16dp` 圆角书评卡。
   - `lib/pages/search/search_page_view.dart`、`lib/widgets/search/search_discovery.dart`、`search_media_tile.dart`：对齐 `search-terms-bubbles`（`radius 20`, `padding(12,6)`, `1dp` 描边）、`52` 宽列表封面与 `42dp` 联想行高。
   - `lib/pages/mine_page.dart` & `lib/widgets/wenku/reading_charts.dart`：阅读目标升级为 `#009DDC` 进度仪表盘 + 大号衬线分钟数 + 7 日连续胶囊条 + 达成目标弹簧勾选动画。

### Phase 3：阅读器 6 套现代主题、5 色高亮与中文排版联动曲线
1. **`lib/services/reader_preferences.dart`**
   - 新增官方 6 主题枚举 `ReaderThemeStyle`（`original`, `quiet`, `paper`, `bold`, `calm`, `focus`）+ 独立外观 `ReaderAppearanceMode`（`auto`, `light`, `dark`）。
   - 向后兼容迁移旧预设（`light→original+light`, `parchment→paper+light`, `eyeCare→calm+light`, `mistBlue→focus+light`, `dark→original+dark`, `eink→system override`）。
   - **完整保留 `customBackgroundColor`**：非 `eink`/`oled` 状态下继续覆盖阅读画布底色并按亮度阈值 `0.179` 自动匹配黑白文本。
   - 新增 `useClassicBottomBar`（默认 `false`）、`autoLineHeightCurve`（默认 `true`）、`ReaderPageTurnStyle.fastFade` 与 `ReaderHighlightStyle`（`yellow`, `green`, `blue`, `pink`, `purple`, `underline`）。
2. **`lib/widgets/reader/reader_theme.dart`**
   - 实现 6 大官方主题 × 浅色/深色完整色板（见 `apple_books_design_spec.md` 第 2 节）。
   - 内置 `AppleBooksHighlightColors.resolve(...)`（`AEAnnotationThemeLegacy` 4 套底色自适应 RGB 矩阵）。
   - 内置 `AppleBooksZhFontCurves`（`FontPresets-zh_cn.plist` 15 级 `(fontSize, lineHeight)` 非线性曲线）。

### Phase 4：阅读器悬浮胶囊、一屏 `Aa` 主题面板、快速淡入淡出与 Scrubber
1. **右下角悬浮菜单胶囊**（`lib/widgets/reader/reader_controls.dart`, `reader_chrome.dart`, `lib/pages/reader/reader_page_build.dart`）：
   - 默认提供紧凑 Liquid Glass 右下角菜单胶囊（`目录 / Aa / 搜索 / 书签 / 更多`）+ 左上角返回胶囊；`useClassicBottomBar == true` 时回退经典宽底栏。
2. **`Aa`「主题与设置」一屏面板**（`lib/widgets/reader/reader_appearance_sheet.dart`, `reader_appearance_controls.dart`）：
   - 顶部：`主题与设置` 衬线标题 + 圆形关闭按钮。
   - 第一区：`A− / A+` 步进 + 亮度滑块 + `自动 / 浅色 / 深色` 三段切换。
   - 第二区：**2×3 六大主题实时预览卡**（`原始/安静/纸张/粗体/平静/专注`，带 `Aa` 与选中外框）。
   - 第三区：翻页模式快速分段（`卷页 / 快速淡入淡出 / 滑动 / 滚动`）。
   - 底部入口：`自定义主题`（字体、粗体文本、**自定义背景色**、行间距、字符间距、页边空白、两端对齐、自动中文行高曲线、还原主题；保留滑块拖动透明实时预览）+ `更多阅读设置`（含经典底栏开关、点击区域、音量键、自动翻页、AI 校对、段评气泡、听书设置）。
3. **翻页模式与曲线**（`lib/widgets/reader/reader_paged_view.dart`, `reader_page_curl.dart`, `reader_turn_settings.dart`）：
   - 实现 `fastFade`（`160ms` 平滑交叉淡变；E-ink 下自动切为无动画）。
   - 对齐 `curl` 与 `slide` 贝塞尔曲线（`AppleBooksMotion.flipCurve` / `pushCurve`）。
4. **进度滑块与气泡**（`lib/widgets/reader/reader_chapter_progress.dart`）：
   - 对齐 `BKScrubberCalloutView`：`2dp` 轨道、`8×8`/`26dp` 滑块、`65×31dp` 热区、`16dp` 连续圆角拖拽浮窗、双层内外描边、`shadow(0,4) blur 16`、`10pt` 等宽数字章节名 + `15pt` 页码。
5. **长按划线 6 色选择器**（`lib/widgets/reader/reader_paragraph_menu.dart`, `reader_selection_painters.dart`, `lib/pages/reader/reader_page_selection*.dart`）：
   - 在选中菜单中加入 6 个官方标注色点（黄/绿/蓝/粉/紫/红下划线），向后兼容既有 Hive 无样式记录。

### Phase 5：有声书播放器与 64dp 迷你条对齐
- `lib/widgets/audio/audio_floating_player.dart`、`audio_floating_capsule.dart`：对齐 `audiobooksPreviewPlayer`（`64dp` 高、`maxWidth 398`、`radius 12–16`、`44×44` 播放键、自适应封面比例）。
- `lib/pages/audio_listening_layout.dart`、`audio_control_rows.dart`、`audio_time_seek_row.dart`：衬线标题、`-15s/+15s`、精细变速拖动、`0.75x–2.0x` 步进与标准睡眠定时选项。

### Phase 6：测试与验收
1. 新增 `test/apple_books_design_test.dart`（色板、四态契约、封面比例、书库断点列数）。
2. 新增 `test/reader_theme_alignment_test.dart`（6 大主题 × 四态、旧主题迁移、`customBackgroundColor` 保留、`AEAnnotationThemeLegacy` 6 色矩阵、`FontPresets-zh_cn` 曲线、`fastFade`）。
3. 执行 `flutter analyze` 与 `flutter test`（确保全部现有及新增测试通过）。

### Phase 7：可读性（HIG）修正

按 `~/.claude/skills/apple-design`（接入为 `~/.agents/skills/apple-design`）的 Review 流程复核后回补：

1. **强调色拆成三档角色**，`lib/services/app_theme.dart` 新增 `contrastRatio()` / `contrastSafe()`：
   - `AppleBooksPalette.accent`（原 `#009DDC`）= 纯填充，不做文字；
   - `accentGraphic` = 拟合到 **3:1**，用于进度环、滑轨、标记点；
   - `accentText` / `ReaderThemeColors.accentTextColor` / `AppTheme.accentStrong` = 拟合到 **4.5:1**，用于链接、chip、达成文案。
   - 依据：`accessibility.md › Vision` 的对比度表（≤17pt 需 4.5:1，≥18pt 或粗体 3:1）。原始青蓝在白底只有 3.06:1、在 `#F2F2F7` 只有 2.74:1，落在 10.5–13sp 文字上不合格；四套浅色阅读主题（纸张 2.72 / 平静 2.53 / 安静 2.57 / 专注 2.99）低于 3:1。
   - 拟合按实际底色走，因此用户自定义阅读背景色也自动满足。
2. **一个颜色只表达一件事**：选中 chip 的文字改回墨色（选中态由底色 + w600 承担），青蓝族只保留「进度/状态/已读完」语义。
3. **字号下限 11pt**（`typography.md › Ensuring legibility`，iOS 最小 11pt）：仓库内 9–10.5sp 的文字统一抬到 11sp；唯一例外是进度浮窗里 10sp 的等宽章节名，它照抄官方 `BKScrubberCalloutView` 且与 15sp 页码配对。
4. **同一张 sheet 只用一个标题字体**：`reader_appearance_sheet` 的分类页标题并入 `navBarTitle`。
5. **「安静」主题压深一档**：`#EBEBEB` → `#E3E5E8`，与白纸、「专注」并排可分辨；官方值本身是估算，此处是有意校准。
6. **退役品牌橙清理**：设置页 / 我的页图标块的 `#E85D04` 归位到 `AppleBooksPalette.booksOrangeLight`（`#FF9500`）。
7. **迷你条最小宽 162 → 168**：封面 28.2 + 间距 10 + 44 + 44 + 间隙 + 内边距 26 = 162.2，原值会溢出 0.2dp。
8. 新增测试：`test/apple_books_design_test.dart` 的 `accent contrast` 组、`test/reader_theme_alignment_test.dart` 的 `reader accent contrast` 组，逐主题断言 3:1 / 4.5:1 并锁定「安静」主题的亮度间隔。

> 复核中曾判定「阅读器顶栏缺少滚动边缘效果」，核对代码后撤回：`lib/widgets/reader/reader_chrome.dart` 的 `ReaderEdgeBlur` 已经同时处理上下边缘的模糊 + 渐变，并在高对比度下关闭。

---

## 四、实施约束与注意事项

- **禁止搬运专有资产**：绝不将 IPSW/IPA 解压出的 `.car`、`.otf`、`.png` 或 Mach-O 文件复制进仓库；仅保留 Clean-Room 代码与 `./dev/` 下的 Markdown 设计规范。
- **Hive 数据向后兼容**：读取历史 `reader_underlines_v1_enc.hive`、`reader_bookmarks_v1_enc.hive` 与旧偏好字段时必须安全兜底，不可因新增字段导致反序列化异常或丢失用户划线/自定义背景色。
- **四态外观底线**：所有组件改动必须同时满足浅色、深色、OLED 纯黑与墨水屏（纯 `#FFFFFF`/`#000000`、零阴影、零模糊、零水波纹、零动画、`1dp` 实体黑框）契约。
- **性能保护**：保持 `CoverFlowTransformLayer` 仅在 paint 阶段运算，避免在滚动和滑块拖动中引入冗余 `BackdropFilter` 图层。
