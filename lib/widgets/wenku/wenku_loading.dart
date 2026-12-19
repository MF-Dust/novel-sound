// Ported from Wenku8_Flutter lib/loading_ui.dart (revision ebcd7f1).
//
// Mechanical substitutions for dependencies fqapp does not ship:
// - `app_language.dart` `AppText` -> `src/app_text.dart` `AppText`. Chinese
//   input is returned unchanged; the upstream locale lookup and OpenCC
//   conversion are intentionally absent.
// - `app_palette.dart` `AppTonalColors` -> `Theme.of(context).colorScheme` /
//   `AppleBooksPalette` tokens.
// - `archive_design.dart` -> `apple_books_design.dart` (`AppleBooksShape` /
//   `AppleBooksPalette`).
// - `archive_shelf_geometry.dart` -> the public sibling port
//   `src/archive_shelf_geometry.dart` (U4 also uses it for the loaded bank).
// - `archive_shelf_loading.dart` `archiveLoadingLift` -> the public sibling
//   port `src/archive_shelf_loading.dart`.
// - `book_collection_layout.dart` -> the sibling fqapp port
//   `book_collection_layout.dart`. That port also carries the upstream
//   `book_grid_density.dart` types (`BookGridDensity`, `BookGridViewport`,
//   `BookGridGeometry`, `BookGridScope`), so the fixed-density paths below
//   are unchanged.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'book_collection_layout.dart';
import 'src/app_text.dart';
import '../apple_books/apple_books_design.dart';

enum SkeletonLayout { detail, bookRow, actions, inline, cover }

/// Static placeholders: no shimmer, repeating ticker, filter or loading mascot.
/// Decorative shapes have one accessible loading label, not separate controls.
class LoadingSkeleton extends StatelessWidget {
  const LoadingSkeleton({
    super.key,
    required this.layout,
    this.topInset = 0,
    this.label = '正在加载',
  });
  final SkeletonLayout layout;
  final double topInset;
  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    liveRegion: true,
    child: IgnorePointer(
      child: ExcludeSemantics(
        child: ClipRect(
          child: RepaintBoundary(
            child: CustomPaint(
              key: ValueKey('skeleton-${layout.name}'),
              painter: _SkeletonPainter(
                layout: layout,
                ink: Theme.of(context).colorScheme.onSurface,
                dark: Theme.of(context).brightness == Brightness.dark,
              ),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    ),
  );
}

class _SkeletonPainter extends CustomPainter {
  const _SkeletonPainter({
    required this.layout,
    required this.ink,
    required this.dark,
  });
  final SkeletonLayout layout;
  final Color ink;
  final bool dark;

  static final Paint _fillPaint = Paint();

  @override
  void paint(Canvas canvas, Size size) {
    final fill = _fillPaint
      ..color = ink.withValues(alpha: dark ? .0825 : .0625);
    void block(double x, double y, double w, double h, [double radius = 2]) {
      if (w <= 0 || h <= 0) return;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, y, w, h),
          Radius.circular(radius),
        ),
        fill,
      );
    }

    if (layout == SkeletonLayout.bookRow) {
      block(0, 13, 56, 76, AppleBooksShape.coverRadius);
      block(71, 20, 65, 7);
      block(71, 35, (size.width - 93) * .87, 15);
      block(71, 64, (size.width - 93) * .55, 10);
      return;
    }
    if (layout == SkeletonLayout.inline) {
      block(0, (size.height - 8) / 2, size.width * .78, 8);
      return;
    }
    if (layout == SkeletonLayout.cover) {
      final inset = size.width * .12;
      block(inset, inset, size.width - inset * 2, size.height * .52);
      block(inset, size.height * .74, size.width * .64, 5);
      block(inset, size.height * .83, size.width * .43, 4);
      return;
    }
    if (layout == SkeletonLayout.actions) {
      if (size.height < 40) {
        block(
          0,
          math.max(0, (size.height - 8) / 2),
          size.width * .72,
          math.min(8, size.height),
        );
        return;
      }
      if (size.height < 72) {
        block(0, 6, size.width * .78, 10);
        block(0, 28, size.width * .51, 8);
        return;
      }
      block(16, 19, (size.width - 32) * .78, 15);
      block(16, 48, (size.width - 32) * .51, 10);
      return;
    }
    if (layout == SkeletonLayout.detail) {
      block(0, 0, 54, 18);
      for (var i = 0; i < 4; i++) {
        block(0, 39 + i * 22, size.width * (i == 3 ? .68 : 1), 11);
      }
      block(0, 158, 54, 18);
      for (var i = 0; i < 3; i++) {
        final y = 198.0 + i * 45;
        block(0, y, 20, 11);
        block(42, y, size.width * (i == 1 ? .52 : .69), 12);
      }
      return;
    }
  }

  @override
  bool shouldRepaint(_SkeletonPainter oldDelegate) =>
      layout != oldDelegate.layout ||
      ink != oldDelegate.ink ||
      dark != oldDelegate.dark;
}

class SearchSkeleton extends StatelessWidget {
  const SearchSkeleton({super.key, this.status});
  final String? status;
  @override
  Widget build(BuildContext context) => Semantics(
    label: status ?? '正在找故事',
    liveRegion: true,
    child: ClipRect(
      child: OverflowBox(
        alignment: Alignment.topCenter,
        maxHeight: double.infinity,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            22,
            MediaQuery.paddingOf(context).top + 76,
            22,
            0,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (status case final text?)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: AppText(text),
                ),
              const SizedBox(
                height: 54,
                child: LoadingSkeleton(layout: SkeletonLayout.actions),
              ),
              const BookCollectionSkeleton(rows: 6),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Uses the arriving collection's cover geometry instead of an automatic grid.
class BookCollectionSkeleton extends StatelessWidget {
  const BookCollectionSkeleton({
    super.key,
    this.rows = 3,
    this.label = '正在载入书籍',
    this.grid = false,
    this.gridDensity = const BookGridDensity.auto(),
  });
  final int rows;
  final String label;
  final bool grid;
  final BookGridDensity gridDensity;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final geometry = grid && !gridDensity.automatic
          ? BookGridViewport(
              width: constraints.maxWidth,
              height: MediaQuery.sizeOf(context).height,
              textScaler: MediaQuery.textScalerOf(context),
            ).resolve(gridDensity)
          : null;
      final columns = grid
          ? geometry?.columns ??
                BookCollectionLayout.gridColumnsFor(constraints.maxWidth)
          : BookCollectionLayout.columnsFor(constraints.maxWidth);
      final gap = grid
          ? BookCollectionLayout.gridGap
          : BookCollectionLayout.gap;
      final collection = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var row = 0; row < rows; row++)
            Padding(
              padding: EdgeInsets.only(
                bottom: !grid
                    ? 0
                    : geometry?.fixed == true
                    ? BookCollectionLayout.gridGap
                    : BookCollectionLayout.gap,
              ),
              child: Row(
                children: [
                  for (var column = 0; column < columns; column++) ...[
                    if (column != 0) SizedBox(width: gap),
                    Expanded(
                      child: grid
                          ? BookGridSkeleton(label: label)
                          : BookRowSkeleton(label: label),
                    ),
                  ],
                ],
              ),
            ),
        ],
      );
      return geometry?.fixed == true
          ? BookGridScope(geometry: geometry!, child: collection)
          : collection;
    },
  );
}

/// Reserve a real metadata line without showing an unconfirmed count or label.
class InlineSkeleton extends StatelessWidget {
  const InlineSkeleton({
    super.key,
    this.width = double.infinity,
    this.height = 18,
    this.label = '正在加载信息',
  });
  final double width;
  final double height;
  final String label;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: height,
    child: LoadingSkeleton(layout: SkeletonLayout.inline, label: label),
  );
}

class BookRowSkeleton extends StatelessWidget {
  const BookRowSkeleton({super.key, this.label = '正在载入书籍'});
  final String label;
  @override
  Widget build(BuildContext context) => SizedBox(
    height: 102,
    width: double.infinity,
    child: LoadingSkeleton(layout: SkeletonLayout.bookRow, label: label),
  );
}

class BookGridSkeleton extends StatelessWidget {
  const BookGridSkeleton({super.key, this.label = '正在载入书籍'});
  final String label;

  @override
  Widget build(BuildContext context) {
    final geometry = BookGridScope.of(context);
    if (geometry?.fixed == true) {
      return Semantics(
        label: label,
        child: ExcludeSemantics(
          child: SizedBox(
            height: geometry!.rowHeight,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: SizedBox(
                    width: geometry.coverWidth,
                    height: geometry.coverHeight,
                    child: const LoadingSkeleton(layout: SkeletonLayout.cover),
                  ),
                ),
                const SizedBox(height: 10),
                InlineSkeleton(height: geometry.viewport.titleHeight),
                const SizedBox(height: 4),
                InlineSkeleton(height: geometry.viewport.authorHeight),
                const SizedBox(height: 4),
                InlineSkeleton(height: geometry.viewport.progressHeight),
              ],
            ),
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final coverHeight =
            (constraints.maxWidth / BookCollectionLayout.gridCoverAspectRatio)
                .clamp(0.0, constraints.maxHeight);
        final captionHeight = constraints.maxHeight - coverHeight;
        return Semantics(
          label: label,
          liveRegion: true,
          child: ExcludeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: coverHeight,
                  child: const LoadingSkeleton(layout: SkeletonLayout.cover),
                ),
                // Auto-layout cells reserve their own footer space. Keep the
                // cover ratio and only draw captions that fit the actual cell.
                if (captionHeight >= 28) ...[
                  const SizedBox(height: 10),
                  const InlineSkeleton(height: 18),
                ],
                if (captionHeight >= 48) ...[
                  const SizedBox(height: 6),
                  InlineSkeleton(width: constraints.maxWidth * .65, height: 14),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
