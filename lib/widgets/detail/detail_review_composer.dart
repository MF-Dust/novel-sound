import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../apple_books/apple_books_design.dart';

/// 一份待发表的书评草稿：正文与 0–10 的评分（0 表示不打分）。
@immutable
class BookReviewDraft {
  const BookReviewDraft({required this.text, required this.score});

  final String text;

  /// 上游 `score` 是 0–10 的整数，详情页按 `score / 2` 画五星。
  final int score;
}

/// 发表书评的写作框；返回 null 表示取消。
///
/// 编辑器只给 2/4/6/8/10 五档（再点同一颗星清回 0 = 不评分）：上游收的是
/// 0–10 整数，而界面一直是五星，半星档位没有可靠的显示位置，给了也读不出来。
Future<BookReviewDraft?> showDetailReviewComposer(BuildContext context) =>
    showDialog<BookReviewDraft>(
      context: context,
      builder: (context) => const _ReviewComposerDialog(),
    );

class _ReviewComposerDialog extends StatefulWidget {
  const _ReviewComposerDialog();

  @override
  State<_ReviewComposerDialog> createState() => _ReviewComposerDialogState();
}

class _ReviewComposerDialogState extends State<_ReviewComposerDialog> {
  final TextEditingController _controller = TextEditingController();
  int _score = 0;

  @override
  void initState() {
    super.initState();
    // 发表键跟随正文是否为空，逐字刷新。
    _controller.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _send() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    Navigator.pop(context, BookReviewDraft(text: text, score: _score));
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final filled = false ? palette.ink : AppleBooksPalette.accentLight;
    final empty = false ? palette.surface : palette.separator;
    return AlertDialog(
      key: const Key('detail_review_composer'),
      title: const Text('写书评'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: const Key('detail_review_composer_text'),
              controller: _controller,
              autofocus: true,
              maxLength: 2000,
              minLines: 3,
              maxLines: 6,
              decoration: const InputDecoration(hintText: '写下你的书评'),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                for (var index = 1; index <= 5; index++)
                  IconButton(
                    key: Key('detail_review_composer_star_$index'),
                    tooltip: '${index * 2} 分',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(
                      () => _score = _score == index * 2 ? 0 : index * 2,
                    ),
                    icon: Icon(
                      LucideIcons.star,
                      size: 20,
                      color: _score >= index * 2 ? filled : empty,
                    ),
                  ),
                const SizedBox(width: 8),
                Text(
                  key: const Key('detail_review_composer_score'),
                  _score == 0 ? '未评分' : '$_score 分',
                  style: TextStyle(fontSize: 12, color: palette.secondaryInk),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          key: const Key('detail_review_composer_send'),
          onPressed: _controller.text.trim().isEmpty ? null : _send,
          child: const Text('发表'),
        ),
      ],
    );
  }
}
