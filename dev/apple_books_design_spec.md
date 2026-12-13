# Apple Books 视觉与交互设计参考规范（Clean-Room 逆向技术文档）

> **来源声明**：本文档数值、色表、曲线与文案提取自只读逆向分析的真实 Apple Books 安装包与固件镜像，仅作为 Clean-Room 设计令牌参考，不包含任何专有二进制、图像或字体文件。**例外**：第 2.2 节中标注为「估算」的色值不是从二进制中提取的，而是设计推断（详见该节说明）。
> 1. **iOS 27.2.1 (`24B156`) IPSW** — `Books.app v13.0` (`Build 6724.22`, `DTPlatformVersion 27.2`)，含 `BooksUI.framework`、`BookCoverUtility.framework`、`BookCore.framework`、`BookStoreUI.framework`、`BookEPUB.framework`、`AEBookPlugins.framework`、`colors.xml`、`Localizable.loctable`。
> 2. **iOS 15.6 IPA** — `Books.app v8.4` (`Build 5177`, `DTPlatformVersion 15.6`)，含 `Assets.car`、`BKLibraryBookshelfConfiguration.tpkg`、`BSUIConfiguration.tpkg`、`BCConfiguration.tpkg`、`shared.tpkg`、`reading-now.tpkg`、`store-feed.tpkg`、`product-feed.tpkg`、`search-feed.tpkg`、`TUIBox.ppkg`、`FontPresets-zh_cn.plist`、`AEAnnotationThemeLegacy.plist`、`.caar`、`.parameterGroup` 与 `BookCore` ARM64 反汇编常量。

---

## 1. 全局颜色令牌（`colors.xml` & `Assets.car` & `BookCore`）

### 1.1 品牌色与交互键色
| Token 名称 | Light Mode | Dark Mode | 用途说明 |
|---|---|---|---|
| `BrandColor` (`Books.app/Assets.car`) | `#262626` (`rgba(0.149, 0.149, 0.149, 1)`) | `#FFFFFF` (`rgba(1, 1, 1, 1)`) | Apple Books 品牌主黑/白 |
| `color::booksKey` (`colors.xml`) | `#000000` (`rgba(0,0,0,1)`) | `#FFFFFF` (`rgba(1,1,1,1)`) | 主 CTA 按钮、导航按钮、高亮键值 |
| `toolbar_title_color` (`Books.app/Assets.car`) | `#4D4D4D` | `#E5E5E5` | 工具栏次级标题 |
| `color::booksBackground` | `systemBackground` (`#FFFFFF`) | `systemBackground` (`#000000`) | 主页面画布 |
| `color::booksSecondaryBackground` | `secondarySystemBackground` (`#F2F2F7`) | `secondarySystemBackground` (`#1C1C1E`) | 卡片/气泡/搜索底色 |
| `color::booksTertiaryBackground` | `tertiarySystemBackground` (`#FFFFFF`) | `tertiarySystemBackground` (`#2C2C2E`) | 三级表面 |
| `color::booksGroupedBackground` | `systemGroupedBackground` (`#F2F2F7`) | `systemGroupedBackground` (`#000000`) | 分组列表底色 |
| `color::booksSecondaryGroupedBackground` | `secondarySystemGroupedBackground` (`#FFFFFF`) | `secondarySystemGroupedBackground` (`#1C1C1E`) | 分组卡片底色 |
| `color::booksTableSelection` | `rgba(4, 4, 15, 0.15)` | `rgba(235, 235, 245, 0.12)` | 列表行按压高亮 |
| `color::booksAXSeparator` | `rgba(60, 60, 67, 0.45)` | `rgba(235, 235, 245, 0.35)` | 高对比分隔线 |
| `color::booksOpaqueSecondaryLabel` | `#86868C` (`rgb(134,134,140)`) | `#98989F` (`rgb(152,152,159)`) | 不透明次级标签 |

### 1.2 官方 7 色语义调色板（`colors.xml` & `UIColor(IMCompatibility)`）
| Token 名称 | Light Mode | Dark Mode | 官方绑定语义 |
|---|---|---|---|
| `color::booksCyan` | `#009DDC` (`rgb(0,157,220)`) | `#2E7CB8` (`rgb(46,124,184)`) | **阅读目标圆环 (`readingGoalProgressColor`)、已读完勾选 (`blueBooksFinished`)、链接、状态指示** |
| `color::booksRed` | `#C83C3C` (`rgb(200,60,60)`) | `#943434` (`rgb(148,52,52)`) | `sample`（试读徽章） |
| `color::booksOrange` | `#FF9500` (`rgb(255,149,0)`) | `#B35D12` (`rgb(179,93,18)`) | `preorder`（预购徽章） |
| `color::booksGreen` | `#369462` (`rgb(54,148,98)`) | `#286346` (`rgb(40,99,70)`) | `nextInSeries`（系列下一部） |
| `color::booksBlue` | `#07478E` (`rgb(7,71,142)`) | `#1D4675` (`rgb(29,70,117)`) | `new`（新书徽章） |
| `color::booksPurple` | `#545494` (`rgb(84,84,148)`) | `#3F3F6E` (`rgb(63,63,110)`) | `proof`（校样徽章） |
| `color::booksMagenta` | `#EF274C` (`rgb(239,39,76)`) | `#C93C4D` (`rgb(201,60,77)`) | 强调/警示装饰 |

### 1.3 播放器与进度浮窗控件色（`Assets.car`）
| Token 名称 | Light Mode | Dark Mode |
|---|---|---|
| `bk_playerStatusBackgroundColor` | `#FFFFFF` | `#4D4D4D` |
| `bk_playerStatusBorderColor` | `#0000004D` (`alpha 0.30`) | `#00000033` (`alpha 0.20`) |
| `bk_playerVolumeKnobFillColor` | `#FFFFFF` | `#8C8C8C` |
| `bk_playerVolumeThumbHighlightedFillColor` | `#F0F0F0` | `#A6A6A6` |
| `bk_playerVolumeThumbStrokeColor` | `#D9D9D9` | `#808080` |
| `BKScrubberCalloutPopFloatInnerBorderColor` | `#00000000` (`alpha 0.0`) | `#FFFFFF33` (`alpha 0.20`) |
| `BKScrubberCalloutPopFloatOuterBorderColor` | `#0000001A` (`alpha 0.10`) | `#00000066` (`alpha 0.40`) |
| `BKScrubberCalloutPopFloatShadowColor` | `#00000040` (`alpha 0.25`) | `#00000040` (`alpha 0.25`) |

---

## 2. 阅读器主题规范

### 2.1 `IMThemePage` 底层 4 套经典色调（`BookCore` 实测值）
| 元素 | White (`2`) | Sepia (`3`) | Gray (`4`) | Night (`5`) |
|---|---|---|---|---|
| `primaryBackgroundColor` | `#FFFFFF` | `#F7F1E4` (`rgb(247,241,228)`) | `#48484A` (`rgb(72,72,74)`) | `systemBackground` (Dark `#000000`/`#1C1C1E`) |
| `secondaryBackgroundColor` | `#F2F2F7` | `#EAE5D7` (`rgb(234,229,215)`) | `#57575B` (`rgb(87,87,91)`) | `secondarySystemBackground` |
| `groupedBackgroundColor` | `#F2F2F7` | `#EAE5D7` | `#3A3A3C` (`rgb(58,58,60)`) | `systemGroupedBackground` |
| `secondaryGroupedBackgroundColor` | `#FFFFFF` | `#FFF9EC` (`rgb(255,249,236)`) | `#4D4D4F` (`rgb(77,77,79)`) | `secondarySystemGroupedBackground` |
| `backPageTintColor` (卷页背面) | `#B2B2B2` | `#AEA78B` (`rgb(174,167,139)`) | `#AAAAAA80` | `#000000` |
| `primaryTextColor` | `label` (`#000000`) | `#4A3320` (`rgb(74,51,32)`) | `rgba(255,255,255, 0.77)` | `rgba(255,255,255, 0.67)` |
| `secondaryTextColor` | `secondaryLabel` | `rgba(74,51,32, 0.50)` | `rgba(235,235,245, 0.40)` | `secondaryLabel` (Dark) |
| `tertiaryTextColor` | `tertiaryLabel` | `rgba(74,51,32, 0.30)` | `rgba(235,235,245, 0.30)` | `tertiaryLabel` (Dark) |
| `separatorColor` | `separator` | `rgba(74,51,32, 0.29)` | `rgba(235,235,245, 0.19)` | `separator` (Dark) |
| `linkColor` | `systemBlue` | `#BF9230` (`rgb(191,146,48)`) | `#009DDC` (`booksCyan`) | `#009DDC` (`booksCyan`) |
| `HUDBackgroundColor` | `#1C1C1E` | `#614D3B` (`rgb(97,77,59)`) | `#66666B` (`rgb(102,102,107)`) | `tertiarySystemBackground` |
| `buttonFillColor` | `systemBackground` | `#D4C69F` (`rgb(212,198,159)`) | `#5A5A5C` (`rgb(90,90,92)`) | `#333333` |

### 2.2 iOS 27.2.1 官方 6 大现代阅读主题（`Localizable.loctable`）
> [!WARNING]
> **证据边界**：6 个主题的**名称与中文译名**已在 iOS 27.2.1 `Localizable.loctable` 中直接核实。但它们的**具体色值未能从 v13.0 二进制中提取**：`Assets.car` 的颜色渲染扫描返回 0 条，主题定义的 Swift 反汇编也未完成。下表中只有引用 `IMThemePageSepia`（`#F7F1E4` / `#4A3320`）和 `IMThemePageGray`（`#48484A` / `77%` 白字）的值是实测值（来自 v8.4 `BookCore`）；其余色值（安静浅色、纸张深色、平静、专注，以及粗体主题的字重）均为**估算**，实施前应在真机上取色校准。

| ID | 中文名 (`zh_CN`) | 英文名 (`en`) | 设计特征与默认排版语义（含独立 `自动 / 浅色 / 深色` 切换） |
|---|---|---|---|
| `original` | **原始** | `Original` | 经典高对比白底/黑底（`#FFFFFF` / `#000000`），忠实还原默认/衬线阅读体验 |
| `quiet` | **安静** | `Quiet` | 柔和低眩光灰调（深态对应 `IMThemePageGray` `#48484A` + `77%` 白字，浅态柔和浅灰 `#EBEBEB`），适合夜间护眼 |
| `paper` | **纸张** | `Paper` | 仿实体纸张暖棕褐底（浅态对应 `IMThemePageSepia` `#F7F1E4` + `#4A3320` 棕墨字；深态 `#24211D` + `#D9D2C5`），搭配衬线字体 |
| `bold` | **粗体** | `Bold` | 纯白/纯黑高对比底色，默认启用 **粗体文本（`Bold Text` >= `w600`）** 与无衬线清晰字体 |
| `calm` | **平静** | `Calm` | 温润米暖色调（浅 `#EFE9DC` / 深 `#2B2823`），适度拉开行距与页边距，缓解长篇阅读视觉疲劳 |
| `focus` | **专注** | `Focus` | 极简清透底色（浅 `#FFFCF5` / 深 `#18181A`），略微增大默认字号与无衬线清晰度，聚焦中心正文 |

---

## 3. 标注与高亮色板（`AEAnnotationThemeLegacy.plist`）

6 种官方标注样式在不同阅读背景下的精确 RGB 值：

| 标注样式 | Default / White | Sepia (纸张) | Gray (灰) | Night (夜间) |
|---|---|---|---|---|
| **黄色 (`yellow`, 默认)** | `#FCDC3F` (`252,220,63`) | `#F7D83E` (`247,216,62`) | `#B39D4D` (`179,157,77`) | `#82611A` (`130,97,26`) |
| **绿色 (`green`)** | `#99DC82` (`153,220,130`) | `#95D67F` (`149,214,127`) | `#7CB36A` (`124,179,106`) | `#3D6621` (`61,102,33`) |
| **蓝色 (`blue`)** | `#95B9FF` (`149,185,255`) | `#93B7FC` (`147,183,252`) | `#7DD6FF` (`125,214,255`) | `#335191` (`51,81,145`) |
| **粉色 (`pink`)** | `#FF9BB4` (`255,155,180`) | `#F796AF` (`247,150,175`) | `#D17F94` (`209,127,148`) | `#7A3D58` (`122,61,88`) |
| **紫色 (`purple`)** | `#C5AFFB` (`197,175,251`) | `#C0ABF5` (`192,171,245`) | `#A08ECC` (`160,142,204`) | `#5E4582` (`94,69,130`) |
| **下划线 (`underline`)** | 线 `#FF0000` / 注 `#D1D1D6` | 线 `#FF0000` / 注 `#C7C1B1` | 线 `#FF0000` / 注 `#8E8E93` | 线 `#FF0000` / 注 `#5E5E63` |

- 批注文字颜色：`#3C3C43`（Light/Sepia）/ `#EBEBF5`（Gray/Night）；侧边栏文字 `#56819C`；删除线 `#D90B00`。

---

## 4. 中文阅读字体与行高曲线（`FontPresets-zh_cn.plist` + CSS）

### 4.1 简体中文 15 级 `(fontSize倍率, lineHeight)` 非线性联动表
- **苹方 (`PingFang SC`, `Light`/`Medium`, 默认索引 `3`)**：
  `(0.96, 1.65), (1.05, 1.61), (1.20, 1.64), (1.37, 1.68), (1.53, 1.72), (1.65, 1.78), (1.75, 1.66), (1.95, 1.69), (2.05, 1.67), (2.31, 1.67), (2.55, 1.58), (2.96, 1.61), (3.55, 1.61), (5.20, 1.51), (6.20, 1.42)`
- **宋体 (`Songti SC`, `Regular`/`Bold`, 默认索引 `2`)**：
  同苹方曲线（第 1 档为 `(0.96, 1.67)`）。
- **楷体 (`Kaiti SC`, `Regular`/`Bold`, 16 档)**：
  `(1.18, 1.39), (1.25, 1.47), (1.35, 1.43), (1.45, 1.39), (1.55, 1.36), (1.65, 1.34), (1.80, 1.31), (1.96, 1.34), (2.15, 1.35), (2.47, 1.35), (2.65, 1.30), (2.80, 1.42), (3.06, 1.44), (3.55, 1.52), (5.21, 1.58), (6.20, 1.73)`
- **圆体 (`Yuanti SC`, `Light`/`Regular`, 14 档)**：
  `(0.96, 1.58), (1.05, 1.61), (1.20, 1.64), (1.37, 1.68), (1.53, 1.72), (1.75, 1.66), (1.95, 1.69), (2.05, 1.67), (2.31, 1.67), (2.55, 1.58), (2.96, 1.61), (3.55, 1.61), (5.20, 1.51), (6.20, 1.42)`

### 4.2 核心排版 CSS 规则（`user_stylesheet_*.css`）
- 暗色模式剥离内嵌元素底色：`:root *:not(a) { background-color: transparent !important; color: var(--text-color) !important; }`，`svg|text { fill: var(--text-color) !important; }`。
- 断词规则：`-webkit-hyphenate-limit-before: 3; -webkit-hyphenate-limit-after: 3; -webkit-hyphenate-limit-lines: 2;`。
- 孤寡行控制：`p { widows: 2; orphans: 2; }`。
- 粗体文本开关：`:root[__ibooks_content_is_bold], :root[__ibooks_content_is_bold] * { font-weight: bold !important; }`。

---

## 5. 排版分级、网格断点、封面几何与组件尺寸（`.tpkg` & `BookCore`）

### 5.1 衬线 vs 无衬线字体分工（`shared.tpkg/font-styles.xml`）
- **使用衬线体（New York / Serif）**：
  - `toolbar`（页面超大标题）：`bold title0 serif`（Mac `32pt`）
  - `standardNavBar`（导航栏标题）：`bold 18pt serif`（Mac `16pt`）
  - `sectionHeader`（分区标题）：`bold title2 serif`（Mac `semibold 19pt`）
  - `smallSectionHeader`：`semibold body serif`（Mac `15pt`）
  - `flowcaseTitle` / `flowcaseAuthor`：`title2 serif`（`19pt`）
  - `chartNumber`（榜单大序号）：`26pt serif`（Mac `22pt`）
  - 阅读目标主数值（`goals-widget.xml`）：`72pt`（窄屏 `56pt`）或 `88pt`（窄屏 `68pt`）`serif`
  - `editorsReview` / `notes`：正文衬线体
- **使用无衬线体（SF Pro / Default）**：
  - `title`（图书列表/卡片标题）：`medium footnote`（Mac `12pt`）
  - `author`（作者）：`caption1`（Mac `12pt`）
  - `preheader`：`semibold all-caps caption1 rounded monospacedDigits`
  - `buttons`：`17pt`（Mac `15pt`），`smallButtonTitle`：`bold 14pt`
  - `badge` / `progress`：`semibold caption2`（全大写 `11pt`）

### 5.2 间距、圆角、封面与交互常量（`common.xml` & `BKLibraryBookshelfConfiguration.tpkg`）
- **间距阶梯**：`xxxs=2, xxs=4, xs=6, s=8, m=12, l=16, xl=20, xxl=24, xxxl=32, xxxxl=40`
- **垂直区块节奏**：`head1=40, head2=18, head3=14, head4=12, head5=6`；`tail1=40, tail2=24, tail3=16, tail4=12, tail5=20`
- **图书封面几何**：
  - 图书纵横比：**`1 : 1.56`**（宽:高 ≈ `0.6410`；`max-aspect-ratio = 1.56`）
  - 有声书纵横比：**`1 : 1`**（`max-aspect-ratio = 1.0`）
  - 有声书角标：`20×20`, `continuous-corners=true`, `corner-radius=10`, 右下偏移 `(-4, -4)`, `shadowOffset=(0,2)`, `shadowOpacity=0.5`, `shadowRadius=4`, `headphones 13pt`
  - 封面阴影：`shadowRadius=8`, `shadowOffset=(0, 8)`, `shadowOpacity=0.3`
  - 按压缩放：**封面 `0.95` / 按钮 `0.98`**
- **书库网格断点（`libraryGrid`）**：
  - 宽度断点：`320:'xs'`, `500:'s'`, `700:'m'`, `1000:'l'`, `1200:'xl'`
  - 列数：`{xs: 2, s: 3, m: 4, l: 5, xl: 6}`
  - 间距：`gutter = 24`（常规）/ `16`（紧凑），`margins = 40`（常规）/ `32`（紧凑）
  - 列表封面：`65×97`（紧凑 `52×78`）
- **按钮规范**：
  - 大号 CTA：`height = 50`, `cornerRadius = 25`, `borderWidth = 2`
  - 中号胶囊：`height = 30`, `cornerRadius = 16`；导航栏按钮：`height = 28`, `cornerRadius = 14`
- **进度条浮窗（`BKScrubberCalloutView` ARM64 实测）**：
  - 轨道厚度 `2.0pt`，圆点 `8×8pt`，现代滑块长 `26.0pt`，触摸热区 `65.0×31.0pt`
  - 浮窗：`UIBlurEffect(systemChromeMaterial)`，连续圆角 `16.0pt`（标准 `6.0pt`），外描边 `0.5pt`，阴影 `offset(0,4) radius 16 opacity 0.25`
  - 字体：`10.0pt monospacedDigit` 副标题 + `15.0pt` 页码标签
- **有声书预览/迷你条（`BSUIConfiguration.tpkg/audiobooksPreviewPlayer`）**：
  - 默认高度 `64pt`（AX `60..84`），`max-width = 398`，`corner-radius = 12`，外边距 `8pt`，内边距 `(10, 10, 10, 16)`，暂停键 `44×44`（`border-width = 2`, 图标 `14×14`）。

---

## 6. 动效弹簧与贝塞尔曲线（`.caar` / `.tpkg` / `.parameterGroup`）

| 动效名称 | 参数 | 来源 |
|---|---|---|
| 全局默认交互弹簧 | `Spring(mass: 1, stiffness: 300, damping: 30)` | `.tpkg symt` |
| 阅读目标完成圆环弹跳 | `CASpringAnimation(damping: 22.0, stiffness: 200.0)` | `ic_ReadingMeter-Checkmark_58_v4~AMH.caar` |
| 阅读目标对勾描边 | `CASpringAnimation(beginTime: 0.22, damping: 28.0, stiffness: 225.0)` | `ic_ReadingMeter-Checkmark_58_v4~AMH.caar` |
| 已读完徽章弹跳 | `CASpringAnimation(damping: 25.0, stiffness: 325.0)` | `ic_Read-Checkmark_32_v4~AMH.caar` |
| 卷页（无回弹）曲线 | `cubic-bezier(0.3953, 0.0048, 0.3993, 1.0)` | `Flip.parameterGroup` |
| 卷页（带回弹）曲线 | `cubic-bezier(0.5666, 0.0, 0.8334, 1.0)` | `Flip.parameterGroup` |
| 平移（Push）入场曲线 | `cubic-bezier(0.4971, 0.0, 0.4981, 0.996)` | `Push.parameterGroup` |

---

## 7. iOS 27.2.1 官方 `zh_CN` 术语表（`Localizable.loctable`）

- **主导航**：`主页` (`Home`) / `书库` (`Library`) / `书店` (`Book Store`) / `有声书` (`Audiobooks`) / `搜索` (`Search`)
- **书库操作与排序**：`排序` / `排序方式`（`最近阅读` / `标题` / `作者` / `手动`）、`显示` / `显示为`（`网格视图` / `列表视图` / `网格` / `列表`）、`藏书` (`Collections`)、`欲读清单` (`Want to Read`)、`已读完` (`Finished`)、`标记为已读完`、`标记为仍在阅读中`
- **阅读器主题与排版**：`主题与设置` (`Themes & Settings`)、`原始` (`Original`)、`安静` (`Quiet`)、`纸张` (`Paper`)、`粗体` (`Bold`)、`平静` (`Calm`)、`专注` (`Focus`)、`自定义主题` (`Customize Theme`)、`粗体文本` (`Bold Text`)、`行间距` (`LINE SPACING`)、`字符间距` (`CHARACTER SPACING`)、`词间距` (`WORD SPACING`)、`页边空白` (`MARGINS`)、`翻页` (`Page Turning`)、`垂直滚动` (`Vertical Scrolling`)
- **标注与菜单**：`拷贝` / `查询` / `重点` / `笔记` / `搜索` / `共享` / `翻译` / `朗读`；重点色：`黄色` / `绿色` / `蓝色` / `粉色` / `紫色` / `下划线`
- **目标与有声书**：`阅读目标`、`每日阅读目标`、`年度阅读目标`、`已达成今日阅读目标`；`播放速度`（`0.75倍速`–`2倍速`）、`睡眠定时`（`5/10/15/30/45分钟`、`1小时`、`当前章节结束时`）
