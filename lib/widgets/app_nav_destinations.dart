import 'package:cupertino_ui/cupertino_ui.dart';

/// Shared primary navigation destinations for the mobile dock, adaptive rail,
/// and desktop shell.
const kAppNavDestinations =
    <({IconData icon, IconData activeIcon, String label})>[
      (
        icon: CupertinoIcons.book,
        activeIcon: CupertinoIcons.book_fill,
        label: '主页',
      ),
      (
        icon: CupertinoIcons.rectangle_stack,
        activeIcon: CupertinoIcons.rectangle_stack_fill,
        label: '书库',
      ),
      (
        icon: CupertinoIcons.person_crop_circle,
        activeIcon: CupertinoIcons.person_crop_circle_fill,
        label: '我的',
      ),
    ];
