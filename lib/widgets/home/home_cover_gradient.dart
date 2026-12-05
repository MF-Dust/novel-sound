import 'package:material_ui/material_ui.dart';

/// 没有封面图时的兜底渐变色（起点 → 终点），按媒介取。
///
/// 档案卡、经典封面画师和排行榜书架三处的画法不同（文字 / 圆环 / 书脊），
/// 但兜底颜色必须一致；颜色只留这一份，改一种媒介不用同步三个文件。
const Map<String, List<Color>> homeFallbackCoverGradients = {
  'video': [Color(0xFF734740), Color(0xFF242428)],
  'manju': [Color(0xFF8B557E), Color(0xFF35283D)],
  'manga': [Color(0xFF6F6887), Color(0xFF343349)],
  'audio': [Color(0xFF426C78), Color(0xFF233B42)],
};

/// 小说（未匹配到媒介时的默认）兜底色。
const List<Color> homeDefaultCoverGradient = [
  Color(0xFF6A7964),
  Color(0xFF293C35),
];

List<Color> homeFallbackCoverGradient(String kind) =>
    homeFallbackCoverGradients[kind] ?? homeDefaultCoverGradient;
