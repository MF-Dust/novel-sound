part of 'main.dart';

class RootShell extends StatefulWidget {
  const RootShell({super.key});

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> with TickerProviderStateMixin {
  int _index = 0;

  /// 页面滑动过渡动画：dock 点击 / 拖动松手 / 页面回调统一经 [_selectTab]
  /// 驱动。页面用 Stack + Transform.translate 按动画值平移（与 PageView
  /// 的滑动观感一致），但挂载时机完全可控——首次访问的目标页先在静止帧
  /// 挂载完，再启动滑动，页面构建不会冻住滑动中的 dock 高亮。
  late final AnimationController _pageMotion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  )..value = 1;

  /// 滑动动画的起点页码（可为小数：打断上一次动画时从当前显示位置继续）。
  double _pageFrom = 0;

  /// 首次访问延迟挂载的目标页：静止帧里先挂载（不 Offstage 但 Transform
  /// 放在屏外），挂载帧结束后清除并启动滑动。
  int? _premount;

  /// 预挂载世代令牌：每次实际切换自增，使待执行的预挂载 post-frame 回调
  /// 失效——同帧多次选择时只有最新一次生效，过期回调不得覆盖 _index。
  int _premountGeneration = 0;

  /// 已挂载过的 tab。未访问的页不进 Stack，避免跨多页切换把沿途页面
  /// 全部提前挂载。
  final Set<int> _visitedTabs = {0};

  /// 页面 widget 缓存：避免 AnimatedBuilder 每帧重建 widget 对象。
  /// State 由框架保活，缓存的 widget 只是配置描述，不影响主题等
  /// inherited 依赖的正常更新。
  final Map<int, Widget> _tabCache = {};

  /// 首页 feed 的滚动控制器，由壳层持有以便底部栏触发回顶部。
  final ScrollController _homeScroll = ScrollController();

  /// 底栏滚动自动隐藏状态（对齐 PiliPlus）：body 的用户拖动驱动，
  /// bottomNavigationBar 经 [DockAutoHideSlide] 滑入滑出，切 tab 强制露出。
  ///
  /// 这套接线在 `331c58e0`（PR #429 整合）里整段丢失过，widget 与
  /// dock_auto_hide_test 一直留着、三条壳层用例却被改成了「底栏常驻」
  /// 守卫（#385/#386 也一直开着），于是按“合并事故”恢复。
  ///
  /// 短路探针：
  /// - 桌面平台：Flutter 会把 PointerScrollEvent 转成
  ///   UserScrollNotification，鼠标滚轮每格都让 dock 抖一下；PiliPlus 只有
  ///   Android/iOS，滚轮语义不同，直接禁用。
  /// - 墨水屏：局部刷新代价高，dock 显隐跳变会看到明显残影，完全禁用。
  final DockAutoHide _dockAutoHide = DockAutoHide(
    disabledProbe: () =>
        isWindowsDesktop || isLinuxDesktop || einkModeNotifier.value,
  );

  /// 盖在 RootShell 之上的路由的动画监听：子路由 pop 回 RootShell 时把
  /// dock 强制露出（对齐 PiliPlus 的 didPopNext）。
  /// 约定：不引入全局 RouteObserver，而是订阅
  /// 本页的 secondaryAnimation，测试里裸 MaterialApp 也能生效。
  late final DockRouteReveal _dockReveal = DockRouteReveal(_dockAutoHide);

  /// 上一次「重复点击底部首页 tab」的时间，用于 800ms 防抖。
  ///
  /// 官方对重复点击用 `throttleFirst(800L, MILLISECONDS)`
  /// （BookshelfVideoMultiTabFragment.java:101）。
  DateTime? _lastHomeTabRepeatAt;

  /// 底部 tab 被选中。重复点当前 tab 时回到首页顶部。
  ///
  /// 官方把它放在底部栏而不是页内：`onBottomTabRepeatClick()` 转发到当前
  /// fragment，最终是 `scrollToPosition(0)`（BookshelfVideoTabFragment.java:247）。
  /// 首页头部是普通 sliver（不是折叠 AppBar），把 offset 归零即等价，吸顶的
  /// 分类栏会自己重新吸住。
  void _selectTab(int index) {
    // 切 tab 是「回到入口」的明确动作：dock 收起时用户够不到它，必须在
    // 这类操作里无条件露出（与 DockAutoHide.reveal 的约定一致）。
    _dockAutoHide.reveal();
    if (index != _index) {
      FrameStats.mark('shell tab $index');
      // 先广播可见性：页面据此暂停/恢复播放器与定时器，不靠 TickerMode 翻转
      // 触发整页重建。
      shellVisibleTab.value = index;
      // 任何实际切换都使待执行的预挂载回调失效，防止过期回调覆盖新选择。
      final generation = ++_premountGeneration;
      final viewport = MediaQuery.sizeOf(context);
      if (viewport.width >= kSideNavBreakpoint &&
          viewport.height >= kShortViewportHeight) {
        setState(() {
          _index = index;
          _premount = null;
          _visitedTabs.add(index);
        });
        _pageMotion.value = 1;
        _pageFrom = index.toDouble();
        return;
      }
      if (_visitedTabs.contains(index) ||
          einkModeNotifier.value ||
          MediaQuery.disableAnimationsOf(context)) {
        // 已访问过 / eink / 减弱动态效果：目标页已挂载（或不需要动画），
        // 直接切换，不走预挂载帧。
        final from = _currentPage();
        setState(() {
          _index = index;
          _premount = null;
          _visitedTabs.add(index);
        });
        _startPageMotion(from, index);
        return;
      }
      // 首次访问：先在静止帧把目标页挂载完（不 Offstage 但 Transform
      // 放在屏外，页面还停在旧 tab、dock 高亮未动），挂载帧结束后再
      // 同步启动页面滑动与 dock 弹簧。页面构建的开销发生在动画开始前
      // 而不是滑动中段，dock 高亮不会被冻结在中途项上再跳变。
      setState(() {
        _visitedTabs.add(index);
        _premount = index;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _premountGeneration) return;
        final from = _currentPage();
        setState(() {
          _index = index;
          _premount = null;
        });
        _startPageMotion(from, index);
      });
      return;
    }
    if (index != 0) return; // 只有首页有 feed 需要回顶
    final now = DateTime.now();
    final last = _lastHomeTabRepeatAt;
    if (last != null && now.difference(last).inMilliseconds < 800) return;
    _lastHomeTabRepeatAt = now;
    if (!_homeScroll.hasClients) return;
    // 官方是瞬间跳转（scrollToPosition(0)），没有动画。
    _homeScroll.jumpTo(_homeScroll.position.minScrollExtent);
  }

  /// 启动页面滑动：与 dock 高亮的弹簧滑动同帧开始、同起同终。
  /// [from] 必须在 setState 改变 [_index] 之前捕获（否则起点=终点，
  /// 动画无效）。eink / 系统减弱动态效果不做动画，直接落位。
  void _startPageMotion(double from, int index) {
    if (einkModeNotifier.value || MediaQuery.disableAnimationsOf(context)) {
      _pageMotion.value = 1;
      _pageFrom = index.toDouble();
      return;
    }
    _pageFrom = from;
    _pageMotion.forward(from: 0);
  }

  /// 当前显示的连续页码（动画中为小数，静止时等于 [_index]）。
  double _currentPage() =>
      _pageFrom +
      (_index - _pageFrom) * Curves.easeOutCubic.transform(_pageMotion.value);

  Widget _tabChild(int index) =>
      _tabCache.putIfAbsent(index, () => _buildTabChild(index));

  Widget _buildTabChild(int index) {
    switch (index) {
      case 0:
        return HomePage(scrollController: _homeScroll);
      case 1:
        // 空书架上的「去书城找书」切回首页 tab。
        return LibraryPage(onBrowse: () => _selectTab(0), shellIndex: 1);
      default:
        return const MinePage();
    }
  }

  String? _backendError;
  bool _railExpanded = true;

  void _openSettings() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
    );
  }

  void _toggleRailExpanded() {
    setState(() => _railExpanded = !_railExpanded);
  }

  @override
  void initState() {
    super.initState();
    // 墨水屏切换后重建壳层:部分子组件据此降级动效。
    einkModeNotifier.addListener(_onEinkModeChanged);
    // 初始可见页：页面据此决定是否暂停播放器/定时器。
    shellVisibleTab.value = _index;
    _startBackend();
  }

  void _onEinkModeChanged() {
    // 墨水屏开启时 dock 必须常驻（见 _dockAutoHide 的 disabledProbe）：
    // 切換前若正处于收起态，不主动 reveal 就会永远停在屏幕外。
    if (einkModeNotifier.value) _dockAutoHide.reveal();
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 子路由（详情页等）pop 回 RootShell 时把 dock 强制露出：离开前 dock
    // 可能已被滚动手势收起，但用户直觉上认为「回到入口页 dock 应该可见」。
    _dockReveal.attach(context);
  }

  /// 壳层 body 冒泡上来的用户拖动 → 底栏收起/露出。
  ///
  /// 横轴（频道 pager、卡片横排）由控制器忽略；平台与墨水屏的短路在
  /// disabledProbe 里。返回 false 让通知继续上冒，不影响既有消费者。
  bool _onShellUserScroll(UserScrollNotification notification) {
    _dockAutoHide.handleUserScroll(notification);
    return false;
  }

  Future<void> _startBackend() async {
    setState(() {
      _backendError = null;
    });
    try {
      await BackendService.instance.start();
    } catch (e) {
      if (mounted) {
        setState(() {
          _backendError = '$e';
        });
      }
    }
  }

  Future<void> _resetProxyAndRetry() async {
    setState(() => _backendError = null);
    try {
      await NetworkProxyPreferences.instance.save(const NetworkProxyConfig());
      if (mounted) await _startBackend();
    } catch (_) {
      if (mounted) setState(() => _backendError = '代理配置保存失败，请重试。');
    }
  }

  @override
  void dispose() {
    einkModeNotifier.removeListener(_onEinkModeChanged);
    _dockReveal.detach();
    _homeScroll.dispose();
    _dockAutoHide.dispose();
    _pageMotion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 后端起不来时保留整屏错误页：原因、重试与服务面板入口都必须在。
    // 本地服务没起来时用户仍要能进离线阅读、查服务面板、或重置代理再试
    // （#318 只动成功路径的等待提示）。
    if (_backendError != null) return _backendFailureView(context);
    // 成功路径不再整屏遮罩：壳层与首页立刻出现，本地服务在后台静默启动，
    // 等待反馈交给首页自己的骨架。核心就绪后数据直接落位，用户无需重试
    // （传输层会把启动期间的请求排队到核心就绪为止）。
    if (isWindowsDesktop) {
      return ValueListenableBuilder<int>(
        valueListenable: desktopTab,
        builder: (context, index, _) {
          AudioFloatingRouteScope.configure(context, hidden: false);
          return MainShellLayoutScope(
            usesSideNavigation: true,
            child: LazyIndexedStack(
              index: index,
              children: [
                const HomePage(),
                LibraryPage(
                  onBrowse: () => desktopTab.value = 0,
                  shellIndex: 1,
                ),
                const MinePage(),
              ],
            ),
          );
        },
      );
    }
    final viewport = MediaQuery.sizeOf(context);
    final screenWidth = viewport.width;
    final usesSideNav =
        screenWidth >= kSideNavBreakpoint &&
        viewport.height >= kShortViewportHeight;
    final canExpandRail = screenWidth >= kSideNavExpandedBreakpoint;
    AudioFloatingRouteScope.configure(
      context,
      hidden: false,
      bottomInset: usesSideNav ? 0 : null,
    );
    final palette = HomePalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final lightSystemIcons = isDark;
    return Scaffold(
      extendBody: !usesSideNav,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value:
            (lightSystemIcons
                    ? SystemUiOverlayStyle.light
                    : SystemUiOverlayStyle.dark)
                .copyWith(
                  statusBarColor: palette.canvas,
                  systemNavigationBarColor: palette.canvas,
                  systemNavigationBarDividerColor: palette.canvas,
                  systemNavigationBarIconBrightness: lightSystemIcons
                      ? Brightness.light
                      : Brightness.dark,
                ),
        child: MainShellLayoutScope(
          usesSideNavigation: usesSideNav,
          child: usesSideNav
              ? SideNavShell(
                  expanded: canExpandRail && _railExpanded,
                  collapsedWidth: 72.0,
                  expandedWidth: 196.0,
                  reduceMotion:
                      palette.eink || MediaQuery.disableAnimationsOf(context),
                  sidebarBuilder: (context, progress, visualWidth) =>
                      AdaptiveNavRail(
                        selectedIndex: _index,
                        onSelectTab: _selectTab,
                        expanded: canExpandRail && _railExpanded,
                        canExpand: canExpandRail,
                        progress: progress,
                        collapsedWidth: 72.0,
                        expandedWidth: 196.0,
                        onToggleExpanded: _toggleRailExpanded,
                        onOpenSettings: _openSettings,
                      ),
                  content: LazyIndexedStack(
                    index: _index,
                    children: [_tabChild(0), _tabChild(1), _tabChild(2)],
                  ),
                )
              : _buildPageStack(),
        ),
      ),
      // 上游 Wenku8 GlassDock：胶囊、拖动预览和液态玻璃选中区；OLED 纯黑下改用同色静态底板。
      //
      // DockAutoHideSlide 把底栏包成“下滚收起 / 上滑露出”（PiliPlus 同参：
      // 500ms 强调三段曲线）。收起只平移不改变槽位高度（extendBody 下内容
      // 本来就画在 dock 下方），滚动位置与安全区都不因它变化。
      bottomNavigationBar: usesSideNav
          ? null
          : DockAutoHideSlide(
              hide: _dockAutoHide,
              // 墨水屏已通过 disabledProbe 完全禁用收起；此处只保证进入 eink 时
              // reveal 回正的过渡零帧落位，不跑 500ms 残影。
              reduceMotion: einkModeNotifier.value,
              child: ShellDock(
                selectedIndex: _index,
                onSelected: _selectTab,
                overVideo: false,
                staticMaterial: shellDockStaticMaterial(overVideo: false),
              ),
            ),
    );
  }

  Widget _buildPageStack() {
    // 底栏滚动自动隐藏（对齐 PiliPlus）：把用户拖动方向递送给控制器。
    // 弹层与上层路由不在本壳层子树、通知不会经过这里，不会被误触发。
    return NotificationListener<UserScrollNotification>(
      onNotification: _onShellUserScroll,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          return AnimatedBuilder(
            animation: _pageMotion,
            builder: (context, _) {
              final page = _currentPage();
              return Stack(
                key: const ValueKey('root-page-stack'),
                fit: StackFit.expand,
                children: [
                  for (var i = 0; i < 3; i++)
                    if (_visitedTabs.contains(i))
                      KeyedSubtree(
                        key: ValueKey('root-tab-$i'),
                        child: Offstage(
                          key: ValueKey('root-tab-offstage-$i'),
                          // 静止时只显示当前页；预挂载帧额外显示目标页
                          // （Transform 放在屏外，完成 layout 但不显示）；
                          // 动画中显示视口范围内的页（旧页滑出 + 新页滑入）。
                          offstage:
                              !(i == _index ||
                                  i == _premount ||
                                  (_pageMotion.isAnimating &&
                                      (i - page).abs() < 1)),
                          child: Transform.translate(
                            offset: Offset((i - page) * width, 0),
                            // RepaintBoundary 把页面内容缓存为独立图层：
                            // 动画期间 Transform 只移动图层（GPU 合成），
                            // 不触发页面内容的逐帧 repaint。
                            child: RepaintBoundary(
                              child: TickerMode(
                                enabled: i == _index,
                                child: _tabChild(i),
                              ),
                            ),
                          ),
                        ),
                      ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  /// 后端启动失败时的整屏错误页。
  ///
  /// 失败路径必须说清原因并留下重试与服务面板入口：本地服务没起来时，用户
  /// 仍要能进离线阅读、查服务面板、或重置代理后再试。成功路径不再显示这层
  /// 整屏提示（#318），所以这里是唯一还会整屏接管的地方。
  Widget _backendFailureView(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  LucideIcons.triangle_alert,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(height: 16),
                const Text('启动失败'),
                TextButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const CachedBooksPage()),
                  ),
                  icon: const Icon(LucideIcons.download),
                  label: const Text('离线阅读'),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Text(
                    _backendError ?? '',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12, color: Colors.red),
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: _startBackend,
                  child: const Text('重试'),
                ),
                TextButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const ApiServicePage()),
                  ),
                  icon: const Icon(LucideIcons.settings),
                  label: const Text('服务面板'),
                ),
                if (isWindowsDesktop || isLinuxDesktop)
                  TextButton(
                    onPressed: _resetProxyAndRetry,
                    child: Text(isLinuxDesktop ? '重置代理为默认连接并重试' : '重置代理为直连并重试'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
