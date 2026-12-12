part of '../reader_paged_view.dart';

class _CoverPagePin extends SingleChildRenderObjectWidget {
  final PageController controller;
  final int page;

  const _CoverPagePin({
    required this.controller,
    required this.page,
    required super.child,
  });

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCoverPagePin(controller, page);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderCoverPagePin renderObject,
  ) {
    renderObject
      ..controller = controller
      ..page = page;
  }
}

class _RenderCoverPagePin extends RenderProxyBox {
  _RenderCoverPagePin(this._controller, this._page);

  PageController _controller;
  int _page;
  double _lastShift = 0.0;
  final LayerHandle<TransformLayer> _transformLayer =
      LayerHandle<TransformLayer>();

  set controller(PageController value) {
    if (identical(_controller, value)) return;
    if (attached) _controller.removeListener(_onScroll);
    _controller = value;
    if (attached) _controller.addListener(_onScroll);
    _onScroll();
  }

  set page(int value) {
    if (_page == value) return;
    _page = value;
    _onScroll();
  }

  double _computeShift() {
    ScrollPosition? position;
    for (final p in _controller.positions) {
      if (p.haveDimensions) {
        position = p;
        break;
      }
    }
    if (position == null || !position.haveDimensions) return 0.0;
    final width = position.viewportDimension;
    if (width <= 0) return 0.0;
    final current = position.pixels / width;
    final delta = current - _page;
    if (delta > 0 && delta < 1) {
      return delta * width;
    }
    return 0.0;
  }

  void _onScroll() {
    final next = _computeShift();
    if ((next - _lastShift).abs() > 0.01 || (next == 0 && _lastShift != 0)) {
      _lastShift = next;
      markNeedsPaint();
    }
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _controller.addListener(_onScroll);
    final next = _computeShift();
    if (next != _lastShift) {
      _lastShift = next;
      markNeedsPaint();
    }
  }

  @override
  void detach() {
    _controller.removeListener(_onScroll);
    super.detach();
  }

  @override
  void dispose() {
    _transformLayer.layer = null;
    super.dispose();
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final shift = _lastShift;
    if (shift == 0.0) {
      return super.hitTestChildren(result, position: position);
    }
    return result.addWithPaintOffset(
      offset: Offset(shift, 0.0),
      position: position,
      hitTest: (BoxHitTestResult result, Offset transformed) =>
          super.hitTestChildren(result, position: transformed),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final shift = _lastShift;
    if (shift != 0.0) {
      transform.translateByDouble(shift, 0.0, 0.0, 1.0);
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) {
      _transformLayer.layer = null;
      return;
    }
    final shift = _computeShift();
    _lastShift = shift;
    if (shift == 0.0) {
      _transformLayer.layer = null;
      context.paintChild(child!, offset);
      return;
    }
    _transformLayer.layer = context.pushTransform(
      needsCompositing,
      offset,
      Matrix4.translationValues(shift, 0.0, 0.0),
      (context, offset) {
        context.paintChild(child!, offset);
      },
      oldLayer: _transformLayer.layer,
    );
  }
}

class ReaderPageContent extends StatelessWidget {
  final ReaderTextPage page;
  final ReaderLayoutSpec spec;
  final ReaderImageProviderFactory? imageProviderFactory;
  final void Function(ReaderContentBlock block, Offset globalPosition)?
  onParagraphLongPress;
  final void Function(Offset globalPosition)? onParagraphLongPressMoveUpdate;
  final void Function(Offset globalPosition)? onParagraphLongPressEnd;
  final ReaderSelectionScope? selectionScope;
  final ReaderTextSelection? selection;
  final List<ReaderRangeUnderline> rangeUnderlines;
  final (int, int)? narrationRange;

  const ReaderPageContent({
    super.key,
    required this.page,
    required this.spec,
    this.imageProviderFactory,
    this.onParagraphLongPress,
    this.onParagraphLongPressMoveUpdate,
    this.onParagraphLongPressEnd,
    this.selectionScope,
    this.selection,
    this.rangeUnderlines = const [],
    this.narrationRange,
  });

  @override
  Widget build(BuildContext context) {
    final columnStride = spec.width + spec.columnGap;
    final content = SizedBox(
      width: spec.pageWidth,
      height: page.height,
      child: Stack(
        children: [
          if (spec.columns > 1)
            Positioned(
              top: 0,
              bottom: 0,
              left: spec.width + spec.columnGap / 2,
              width: 1,
              child: IgnorePointer(
                child: ColoredBox(
                  key: const ValueKey('reader-column-divider'),
                  color: (spec.bodyStyle.color ?? Colors.black).withValues(
                    alpha: 0.08,
                  ),
                ),
              ),
            ),
          for (final fragment in page.fragments)
            Positioned(
              top: fragment.top,
              left: fragment.column * columnStride,
              width: spec.width,
              height: fragment.height,
              child: Builder(
                builder: (context) {
                  final keySuffix = fragment.column == 0
                      ? ''
                      : '-c${fragment.column}';
                  // Marks ride inside the block's own coordinate space (the
                  // OverflowBox child under the -sourceTop shift), so wash and
                  // underlines translate with the fragment and clip at its
                  // bounds; the window tells the hit-test registry which
                  // lines this page shows.
                  final text = ReaderBlockText(
                    block: fragment.block,
                    spec: spec,
                  );
                  final marked =
                      selectionScope != null &&
                          !fragment.block.isTitle &&
                          !fragment.block.isImage &&
                          fragment.block.lines.isNotEmpty
                      ? ReaderBlockMarkLayer(
                          key: ValueKey(
                            'reader-block-marks-${fragment.block.index}$keySuffix',
                          ),
                          block: fragment.block,
                          spec: spec,
                          scope: selectionScope!,
                          selection: selection,
                          rangeUnderlines: rangeUnderlines,
                          narrationRange: narrationRange,
                          windowTop: fragment.sourceTop,
                          windowBottom: fragment.sourceTop + fragment.height,
                          child: text,
                        )
                      : text;
                  final body = ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.topLeft,
                      minHeight: fragment.block.height,
                      maxHeight: fragment.block.height,
                      child: Transform.translate(
                        offset: Offset(0, -fragment.sourceTop),
                        child: marked,
                      ),
                    ),
                  );
                  return fragment.block.isImage
                      ? ReaderBlockContent(
                          block: fragment.block,
                          spec: spec,
                          imageProviderFactory: imageProviderFactory,
                        )
                      : Semantics(
                          label: fragment.text,
                          excludeSemantics: true,
                          child: GestureDetector(
                            // Same key the scroll list uses, so both page modes
                            // expose one stable paragraph target.
                            key: ValueKey(
                              'reader-paragraph-press-${fragment.block.index - 1}$keySuffix',
                            ),
                            behavior: HitTestBehavior.translucent,
                            onLongPressStart: onParagraphLongPress == null
                                ? null
                                : (details) => onParagraphLongPress!(
                                    fragment.block,
                                    details.globalPosition,
                                  ),
                            onLongPressMoveUpdate:
                                onParagraphLongPressMoveUpdate == null
                                ? null
                                : (details) => onParagraphLongPressMoveUpdate!(
                                    details.globalPosition,
                                  ),
                            onLongPressEnd: onParagraphLongPressEnd == null
                                ? null
                                : (details) => onParagraphLongPressEnd!(
                                    details.globalPosition,
                                  ),
                            child: body,
                          ),
                        );
                },
              ),
            ),
        ],
      ),
    );
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: spec.horizontalPadding,
        vertical: spec.pagePadding,
      ),
      // Very short landscape windows can be smaller than one scaled text line.
      // Keep that line accessible instead of cropping it or dropping text.
      child: page.height > spec.pageHeight + .001
          ? SingleChildScrollView(primary: false, child: content)
          : Align(alignment: Alignment.topLeft, child: content),
    );
  }
}
