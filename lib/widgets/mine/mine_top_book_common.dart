// 两种「读得最多」排版（档案版与经典版）共用的行内零件。
//
// 两版的面板 / 点按反馈不同（`ContentPanel` vs `HomePressable`），但
// 元信息文案和兜底封面是同一份信息，所以收敛到这里，避免各写一遍后
// 量词走样（听书误写成「读到第N章」）。
import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/poster_cache.dart';
import '../home/home_media_card.dart';

/// 类型 · 进度 · 最近打开日期；缺的项直接省略。
///
/// 进度按媒介换量词：听书「集」、漫画「话」、短剧 / 漫剧「集」、其余「章」。
String mineTopBookMeta(Map<String, dynamic> entry) {
  final kind = entry['kind']?.toString() ?? 'book';
  final episode = (entry['episode'] as num?)?.toInt();
  final time = (entry['time'] as num?)?.toInt() ?? 0;
  final opened = DateTime.fromMillisecondsSinceEpoch(time);
  return [
    homeKindLabel(kind),
    if (episode != null) _progressLabel(kind, episode),
    if (time > 0) '最近 ${opened.month}月${opened.day}日',
  ].join(' · ');
}

String _progressLabel(String kind, int episode) => switch (kind) {
  'audio' => '听到第${episode + 1}集',
  'manga' => '看到第${episode + 1}话',
  'video' || 'manju' => '看到第${episode + 1}集',
  _ => '读到第${episode + 1}章',
};

/// 36×48 的小封面：封面图走 [PosterCache]，缺图 / 失败时显示书本图标。
///
/// 占位底色与圆角由调用方按自己的皮肤传入（两版底色与圆角不同）。
class MineTopBookCover extends StatelessWidget {
  const MineTopBookCover({
    super.key,
    required this.url,
    required this.placeholderColor,
    required this.iconColor,
    this.borderRadius = 3,
  });

  final String url;
  final Color placeholderColor;
  final Color iconColor;
  final double borderRadius;

  static const _width = 36.0;
  static const _height = 48.0;

  @override
  Widget build(BuildContext context) {
    final placeholder = Container(
      width: _width,
      height: _height,
      color: placeholderColor,
      child: Icon(LucideIcons.book_open, size: 16, color: iconColor),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: url.isEmpty
          ? placeholder
          : CachedNetworkImage(
              cacheManager: PosterCache.instance,
              imageUrl: url,
              width: _width,
              height: _height,
              fit: BoxFit.cover,
              memCacheWidth: 108,
              memCacheHeight: 144,
              errorWidget: (_, _, _) => placeholder,
            ),
    );
  }
}
