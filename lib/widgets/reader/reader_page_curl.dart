import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// 仿真卷页：直折线 + 镜像翻页 + 折线两侧渐变阴影。
///
/// 参考了 Legado `SimulationPageDelegate` 的卷页形态（折线从页角划过、翻起的
/// 部分是“纸背”、折线两侧有阴影），但实现是 fqapp 自己的：Legado 把页面
/// 截图成位图再在 Canvas 上画贝塞尔折线，fqapp 的页面是 widget 树，截图
/// 代价大，这里用裁剪 + 镜像变换做同样的视觉效果：
///
/// - 去页被折线切成两部分：未卷部分原样显示，已卷部分镜像翻回折线另一侧
///   当作纸背，并叠一层暗色模拟纸背。
/// - 折线两侧各一道渐变阴影：去页侧（纸背侧）与来页侧（露出侧）都在折线处
///   最暗、向外淡出。
/// - 折线带一点倾斜：正向翻页从右下角卷起，折线顶端落后于底端；反向对称。
///   倾斜随进度呈正弦变化，起止时折线竖直，不会出现折线越界。
///
/// [progress] 0 表示尚未翻页，1 表示翻完；[forward] 为 true 时从右向左翻。
class ReaderPageCurl extends StatelessWidget {
  final Widget outgoing;
  final Widget incoming;
  final double? progress;
  final Animation<double>? progressListenable;
  final bool forward;
  final Color backgroundColor;

  const ReaderPageCurl({
    super.key,
    required this.outgoing,
    required this.incoming,
    this.progress,
    this.progressListenable,
    required this.forward,
    required this.backgroundColor,
  });

  @override
  Widget build(BuildContext context) {
    final listenable =
        progressListenable ?? AlwaysStoppedAnimation<double>(progress ?? 0.0);
    return _ReaderPageCurlRenderWidget(
      progress: listenable,
      forward: forward,
      children: [
        RepaintBoundary(
          child: ColoredBox(color: backgroundColor, child: incoming),
        ),
        RepaintBoundary(
          child: ColoredBox(color: backgroundColor, child: outgoing),
        ),
        RepaintBoundary(
          child: ColoredBox(
            color: backgroundColor,
            child: Stack(
              fit: StackFit.expand,
              children: [
                outgoing,
                const Positioned.fill(
                  child: ColoredBox(color: Color.fromRGBO(0, 0, 0, 0.12)),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ReaderPageCurlRenderWidget extends MultiChildRenderObjectWidget {
  final Animation<double> progress;
  final bool forward;

  const _ReaderPageCurlRenderWidget({
    required this.progress,
    required this.forward,
    required super.children,
  });

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderReaderPageCurl(progress, forward);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderReaderPageCurl renderObject,
  ) {
    renderObject
      ..progress = progress
      ..forward = forward;
  }
}

class _CurlParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderReaderPageCurl extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _CurlParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _CurlParentData> {
  _RenderReaderPageCurl(this._progress, this._forward)
    : _lastProgress = _progress.value;

  Animation<double> _progress;
  bool _forward;
  double _lastProgress;

  final LayerHandle<ClipPathLayer> _visibleClip = LayerHandle<ClipPathLayer>();
  final LayerHandle<TransformLayer> _flapTransform =
      LayerHandle<TransformLayer>();
  final LayerHandle<ClipPathLayer> _flapClip = LayerHandle<ClipPathLayer>();
  final Paint _shadowPaint = Paint();
  final Path _shadowPath = Path();

  set progress(Animation<double> value) {
    if (identical(_progress, value)) return;
    if (attached) _progress.removeListener(_onProgressChanged);
    _progress = value;
    if (attached) _progress.addListener(_onProgressChanged);
    if (_progress.value != _lastProgress) {
      _lastProgress = _progress.value;
      markNeedsPaint();
    }
  }

  set forward(bool value) {
    if (_forward == value) return;
    _forward = value;
    markNeedsPaint();
  }

  void _onProgressChanged() {
    final next = _progress.value;
    if (next == _lastProgress) return;
    _lastProgress = next;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _progress.addListener(_onProgressChanged);
    final next = _progress.value;
    if (next != _lastProgress) {
      _lastProgress = next;
      markNeedsPaint();
    }
  }

  @override
  void detach() {
    _progress.removeListener(_onProgressChanged);
    super.detach();
  }

  @override
  void dispose() {
    _clearLayers();
    super.dispose();
  }

  void _clearLayers() {
    _visibleClip.layer = null;
    _flapTransform.layer = null;
    _flapClip.layer = null;
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _CurlParentData) {
      child.parentData = _CurlParentData();
    }
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    final childConstraints = BoxConstraints.tight(size);
    var child = firstChild;
    while (child != null) {
      child.layout(childConstraints);
      child = childAfter(child);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final p = _progress.value;
    final slot0 = firstChild;
    final slot1 = slot0 == null ? null : childAfter(slot0);
    if (p <= 0.001) {
      return slot1 != null && slot1.hitTest(result, position: position);
    }
    if (p >= 0.999) {
      return slot0 != null && slot0.hitTest(result, position: position);
    }
    return defaultHitTestChildren(result, position: position);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty) {
      _clearLayers();
      return;
    }
    final slot0 = firstChild;
    final slot1 = slot0 == null ? null : childAfter(slot0);
    final slot2 = slot1 == null ? null : childAfter(slot1);
    if (slot0 == null || slot1 == null || slot2 == null) {
      _clearLayers();
      return;
    }
    final p = _progress.value;
    _lastProgress = p;
    if (p <= 0.001) {
      _clearLayers();
      context.paintChild(slot1, offset);
      return;
    }
    if (p >= 0.999) {
      _clearLayers();
      context.paintChild(slot0, offset);
      return;
    }

    final geo = ReaderPageCurlGeometry(
      size: size,
      progress: p,
      forward: _forward,
    );
    final bounds = Offset.zero & size;

    context.paintChild(slot0, offset);
    _visibleClip.layer = context.pushClipPath(
      needsCompositing,
      offset,
      bounds,
      geo.visiblePath,
      (context, offset) {
        context.paintChild(slot1, offset);
      },
      oldLayer: _visibleClip.layer,
    );
    _flapTransform.layer = context.pushTransform(
      needsCompositing,
      offset,
      geo.reflection,
      (context, offset) {
        _flapClip.layer = context.pushClipPath(
          needsCompositing,
          offset,
          bounds,
          geo.flapPath,
          (context, offset) {
            context.paintChild(slot2, offset);
          },
          oldLayer: _flapClip.layer,
        );
      },
      oldLayer: _flapTransform.layer,
    );

    final canvas = context.canvas;
    if (offset != Offset.zero) {
      canvas.save();
      canvas.translate(offset.dx, offset.dy);
    }
    _paintShadowQuad(canvas, geo.incomingShadowQuad, 0.32);
    _paintShadowQuad(canvas, geo.flapShadowQuad, 0.28);
    if (offset != Offset.zero) {
      canvas.restore();
    }
  }

  void _paintShadowQuad(Canvas canvas, List<Offset> quad, double alpha) {
    final foldMid = (quad[0] + quad[1]) / 2;
    final outerMid = (quad[2] + quad[3]) / 2;
    _shadowPaint.shader = ui.Gradient.linear(foldMid, outerMid, [
      Colors.black.withValues(alpha: alpha),
      Colors.black.withValues(alpha: 0),
    ]);
    _shadowPath
      ..reset()
      ..addPolygon(quad, true);
    canvas.drawPath(_shadowPath, _shadowPaint);
  }
}

/// 纯几何：折线、两块裁剪区域、镜像矩阵、两道阴影四边形。无 widget 依赖，
/// 可直接单测。
class ReaderPageCurlGeometry {
  final Size size;
  final double progress;
  final bool forward;

  ReaderPageCurlGeometry({
    required this.size,
    required double progress,
    required this.forward,
  }) : progress = progress.clamp(0.0, 1.0);

  double get _tilt => size.height * 0.18 * math.sin(math.pi * progress);

  /// 折线顶端点。
  Offset get foldTop => forward
      ? Offset(size.width * (1 - progress) + _tilt, 0)
      : Offset(size.width * progress, 0);

  /// 折线底端点。
  Offset get foldBottom => forward
      ? Offset(size.width * (1 - progress), size.height)
      : Offset(size.width * progress - _tilt, size.height);

  /// 去页仍可见的区域：折线未卷过去的一侧。
  Path get visiblePath {
    final path = Path();
    if (forward) {
      path
        ..moveTo(0, 0)
        ..lineTo(foldTop.dx, 0)
        ..lineTo(foldBottom.dx, size.height)
        ..lineTo(0, size.height)
        ..close();
    } else {
      path
        ..moveTo(foldTop.dx, 0)
        ..lineTo(size.width, 0)
        ..lineTo(size.width, size.height)
        ..lineTo(foldBottom.dx, size.height)
        ..close();
    }
    return path;
  }

  /// 去页被卷起的区域：镜像翻回折线另一侧当作纸背。
  Path get flapPath {
    final path = Path();
    if (forward) {
      path
        ..moveTo(foldTop.dx, 0)
        ..lineTo(size.width, 0)
        ..lineTo(size.width, size.height)
        ..lineTo(foldBottom.dx, size.height)
        ..close();
    } else {
      path
        ..moveTo(0, 0)
        ..lineTo(foldTop.dx, 0)
        ..lineTo(foldBottom.dx, size.height)
        ..lineTo(0, size.height)
        ..close();
    }
    return path;
  }

  /// 沿折线做镜像的仿射矩阵：P' = (I - 2nnᵀ)P + 2(n·B)n，其中 n 是折线
  /// 的单位法向量，B 是折线上的任意一点（这里取底端点）。
  Matrix4 get reflection {
    final d = foldTop - foldBottom;
    final length = d.distance;
    if (length < 0.001) return Matrix4.identity();
    final nx = -d.dy / length;
    final ny = d.dx / length;
    final dot = nx * foldBottom.dx + ny * foldBottom.dy;
    final matrix = Matrix4.identity();
    matrix.setEntry(0, 0, 1 - 2 * nx * nx);
    matrix.setEntry(0, 1, -2 * nx * ny);
    matrix.setEntry(1, 0, -2 * nx * ny);
    matrix.setEntry(1, 1, 1 - 2 * ny * ny);
    matrix.setEntry(0, 3, 2 * dot * nx);
    matrix.setEntry(1, 3, 2 * dot * ny);
    return matrix;
  }

  /// 指向来页露出侧的折线单位法向量：取折线法向量中指向已知露出侧
  /// （正向是右边缘，反向是左边缘）的一支。
  Offset get _incomingNormal {
    final d = foldBottom - foldTop;
    final length = d.distance;
    if (length < 0.001) {
      return forward ? const Offset(1, 0) : const Offset(-1, 0);
    }
    var normal = Offset(-d.dy / length, d.dx / length);
    final mid = (foldTop + foldBottom) / 2;
    final sidePoint = forward
        ? Offset(size.width, size.height / 2)
        : Offset(0, size.height / 2);
    if ((sidePoint - mid).dx * normal.dx + (sidePoint - mid).dy * normal.dy <
        0) {
      normal = -normal;
    }
    return normal;
  }

  /// 来页侧阴影四边形：沿折线向外延伸 30px，折线处最暗。
  List<Offset> get incomingShadowQuad {
    final n = _incomingNormal * 30;
    return [foldTop, foldBottom, foldBottom + n, foldTop + n];
  }

  /// 纸背侧阴影四边形：沿折线向内延伸 30px，折线处最暗。
  List<Offset> get flapShadowQuad {
    final n = _incomingNormal * 30;
    return [foldTop, foldBottom, foldBottom - n, foldTop - n];
  }
}
