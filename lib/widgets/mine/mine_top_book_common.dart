// 「读得最多」行内零件。
import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/poster_cache.dart';
import '../home/home_media_card.dart';

/// 类型 · 进度 · 最近打开日期；缺的项直接省略。
///
/// 进度按媒介换量词：听书「集」，其余「章」。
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
  _ => '读到第${episode + 1}章',
};

/// 36×48 的小封面：封面图走 [PosterCache]，缺图 / 失败时显示书本图标。
///
/// 占位底色与圆角由调用方传入。
class MineTopBookCover extends StatelessWidget {
  const MineTopBookCover({
    super.key,
    required this.url,
    required this.placeholderColor,
    required this.iconColor,
    this.borderRadius = 3,
    this.isAudiobook = false,
  });

  final String url;
  final Color placeholderColor;
  final Color iconColor;
  final double borderRadius;
  final bool isAudiobook;

  static const _bookWidth = 40.0;
  static const _bookHeight = 62.0;
  static const _audioSize = 46.0;

  @override
  Widget build(BuildContext context) {
    final width = isAudiobook ? _audioSize : _bookWidth;
    final height = isAudiobook ? _audioSize : _bookHeight;
    final placeholder = Container(
      width: width,
      height: height,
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
              width: width,
              height: height,
              fit: BoxFit.cover,
              memCacheWidth: (width * 2).ceil(),
              memCacheHeight: (height * 2).ceil(),
              errorWidget: (_, _, _) => placeholder,
            ),
    );
  }
}
