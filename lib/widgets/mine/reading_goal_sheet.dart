import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/reading_goal_preferences.dart';
import '../apple_books/apple_books_design.dart';

/// 每日阅读目标选择弹层：预设档位 + 自定义分钟数。
Future<void> showReadingGoalSheet(
  BuildContext context, {
  ReadingGoalPreferences? preferences,
}) async {
  final prefs = preferences ?? ReadingGoalPreferences.instance;
  await prefs.load();
  if (!context.mounted) return;
  await showAppleBooksSheet<void>(
    context: context,
    title: '每日阅读目标',
    useRootNavigator: false,
    contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
    builder: (_) =>
        SingleChildScrollView(child: _ReadingGoalSheetBody(preferences: prefs)),
  );
}

class _ReadingGoalSheetBody extends StatefulWidget {
  const _ReadingGoalSheetBody({required this.preferences});

  final ReadingGoalPreferences preferences;

  @override
  State<_ReadingGoalSheetBody> createState() => _ReadingGoalSheetBodyState();
}

class _ReadingGoalSheetBodyState extends State<_ReadingGoalSheetBody> {
  late final TextEditingController _customController;
  String? _customError;

  @override
  void initState() {
    super.initState();
    final current = widget.preferences.value;
    _customController = TextEditingController(
      text: current > 0 ? '$current' : '',
    );
  }

  @override
  void dispose() {
    _customController.dispose();
    super.dispose();
  }

  Future<void> _select(int minutes) async {
    await widget.preferences.setGoalMinutes(minutes);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _applyCustom() async {
    final parsed = int.tryParse(_customController.text.trim());
    if (parsed == null ||
        parsed < 5 ||
        parsed > ReadingGoalPreferences.maxMinutes) {
      setState(
        () => _customError =
            '请输入 5 到 ${ReadingGoalPreferences.maxMinutes} 之间的整数分钟',
      );
      return;
    }
    await _select(parsed);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final current = widget.preferences.value;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '统计今日小说与听书累计时长，用于个人页目标进度提示。',
          style: TextStyle(
            fontSize: 13,
            height: 1.5,
            color: palette.secondaryInk,
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final preset in ReadingGoalPreferences.presets)
              ChoiceChip(
                key: ValueKey('reading-goal-preset-$preset'),
                label: Text(preset == 0 ? '关闭目标' : '$preset 分钟'),
                selected: current == preset,
                onSelected: (_) => _select(preset),
              ),
          ],
        ),
        const SizedBox(height: 18),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('reading-goal-custom-input'),
                controller: _customController,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(
                  labelText: '自定义分钟数',
                  hintText: '5 – ${ReadingGoalPreferences.maxMinutes}',
                  errorText: _customError,
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
                onChanged: (_) {
                  if (_customError != null) {
                    setState(() => _customError = null);
                  }
                },
                onSubmitted: (_) => _applyCustom(),
              ),
            ),
            const SizedBox(width: 10),
            FilledButton.icon(
              key: const ValueKey('reading-goal-custom-apply'),
              onPressed: _applyCustom,
              icon: const Icon(LucideIcons.check, size: 16),
              label: const Text('确定'),
            ),
          ],
        ),
      ],
    );
  }
}
