import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/storage.dart';

/// 输入栏「+」菜单里的动作：相册 + 当前助手模式的快捷动作。
enum ComposerAction { album, impersonate, suggestions }

/// 动作卡的一行：值、文案、图标、可用 / loading 状态。
///
/// 弹层不关心业务，只把 [value] 原样回传给 `onSelected`；ChatScreen 负责
/// 决定相册 / 助手动作的启用条件。
class ComposerActionMenuItem<T> {
  const ComposerActionMenuItem({
    required this.value,
    required this.label,
    required this.icon,
    this.enabled = true,
    this.loading = false,
  });

  final T value;
  final String label;
  final IconData icon;
  final bool enabled;
  final bool loading;
}

/// 动作卡根节点 / 行的稳定 key，方便聊天页与测试定位。
const Key composerActionMenuCardKey = ValueKey('composerActionMenuCard');

/// 相册常驻；`替我说一句` / `生成建议回复` 只跟当前 [AssistMode] 走。
///
/// 与旧 PopupMenu 的行为一致：生成 / 摘要中相册与助手动作都禁用；
/// 替我说一句进行中显示 spinner，建议回复进行中禁用但不加 spinner。
List<ComposerActionMenuItem<ComposerAction>> buildComposerActionItems({
  required AssistMode assistMode,
  required bool busy,
  required bool impersonating,
  required bool suggesting,
}) {
  return [
    ComposerActionMenuItem(
      value: ComposerAction.album,
      label: '从相册添加图片',
      icon: Icons.image_outlined,
      enabled: !busy,
    ),
    if (assistMode == AssistMode.impersonate)
      ComposerActionMenuItem(
        value: ComposerAction.impersonate,
        label: '替我说一句',
        icon: Icons.record_voice_over_outlined,
        enabled: !(impersonating || busy),
        loading: impersonating,
      ),
    if (assistMode == AssistMode.suggestions)
      ComposerActionMenuItem(
        value: ComposerAction.suggestions,
        label: '生成建议回复',
        icon: Icons.auto_awesome_outlined,
        enabled: !(suggesting || busy),
      ),
  ];
}

/// 一张锚定在「+」按钮上方的紧凑动作卡（不是全屏 bottom sheet）。
///
/// 深色时用聊天输入胶囊同款的暖黑 `#2A2824` + 奶油字；浅色时用主题
/// surface + 细描边 + 软阴影。18dp 圆角、24dp 线性图标、48dp 行高。
class ComposerActionMenuCard<T> extends StatelessWidget {
  const ComposerActionMenuCard({
    super.key,
    required this.items,
    required this.onSelected,
    this.dark = false,
  });

  /// 卡片默认宽度；锚点左侧对齐，右侧越界时由弹层整体左移。
  static const double defaultWidth = 232;

  /// 深色 / 场景模式下的暖黑表面（与输入胶囊一致）。
  static const Color darkSurface = Color(0xFF2A2824);

  static const double radius = 18;
  static const double iconSize = 24;
  static const double rowMinHeight = 48;

  final List<ComposerActionMenuItem<T>> items;
  final ValueChanged<T> onSelected;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final surface = dark ? darkSurface : scheme.surface;
    final labelColor = dark ? const Color(0xFFF5F2EE) : scheme.onSurface;
    final iconColor = dark ? const Color(0xFFD8D2CC) : scheme.onSurfaceVariant;
    final borderColor = dark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.07);
    final radiusValue = BorderRadius.circular(radius);

    return Container(
      key: composerActionMenuCardKey,
      width: defaultWidth,
      decoration: BoxDecoration(
        color: surface,
        borderRadius: radiusValue,
        border: Border.all(color: borderColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.42 : 0.14),
            blurRadius: dark ? 24 : 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Material(
        type: MaterialType.transparency,
        child: ClipRRect(
          borderRadius: radiusValue,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final item in items)
                  _ComposerActionRow<T>(
                    item: item,
                    labelColor: labelColor,
                    iconColor: iconColor,
                    onSelected: onSelected,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ComposerActionRow<T> extends StatelessWidget {
  const _ComposerActionRow({
    required this.item,
    required this.labelColor,
    required this.iconColor,
    required this.onSelected,
  });

  final ComposerActionMenuItem<T> item;
  final Color labelColor;
  final Color iconColor;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final active = item.enabled && !item.loading;
    final textColor = active ? labelColor : labelColor.withValues(alpha: 0.38);
    final leadingColor = active ? iconColor : iconColor.withValues(alpha: 0.34);

    return Semantics(
      button: true,
      enabled: active,
      label: item.label,
      child: InkWell(
        key: ValueKey<String>('composer-action-row-${item.value}'),
        onTap: active ? () => onSelected(item.value) : null,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: ComposerActionMenuCard.rowMinHeight,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              children: [
                SizedBox(
                  width: ComposerActionMenuCard.iconSize,
                  height: ComposerActionMenuCard.iconSize,
                  child: Center(
                    child: item.loading
                        ? SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: leadingColor,
                            ),
                          )
                        : Icon(
                            item.icon,
                            size: ComposerActionMenuCard.iconSize,
                            color: leadingColor,
                          ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.2,
                      fontWeight: FontWeight.w500,
                      color: textColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 从 [anchorKey] 对应的按钮上方弹出动作卡。
///
/// 卡片左侧对齐锚点，靠近屏幕右缘时整体左移；默认向上弹，锚点上方
/// 放不下时才回落到下方。点空白 / 返回键关闭，选择后先关弹层再回调。
Future<void> showComposerActionMenu<T>({
  required BuildContext context,
  required GlobalKey anchorKey,
  required List<ComposerActionMenuItem<T>> items,
  required ValueChanged<T> onSelected,
  bool? dark,
}) {
  assert(items.isNotEmpty);
  final isDark = dark ?? Theme.of(context).brightness == Brightness.dark;
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black.withValues(alpha: 0.08),
    transitionDuration: const Duration(milliseconds: 140),
    pageBuilder: (dialogContext, _, _) => _ComposerActionMenuOverlay<T>(
      anchorKey: anchorKey,
      items: items,
      dark: isDark,
      onSelected: (value) {
        Navigator.of(dialogContext).pop();
        onSelected(value);
      },
    ),
    transitionBuilder: (dialogContext, animation, _, child) => FadeTransition(
      opacity: CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
      child: child,
    ),
  );
}

class _ComposerActionMenuOverlay<T> extends StatelessWidget {
  const _ComposerActionMenuOverlay({
    required this.anchorKey,
    required this.items,
    required this.dark,
    required this.onSelected,
  });

  static const double _gap = 8;
  static const double _screenMargin = 12;

  final GlobalKey anchorKey;
  final List<ComposerActionMenuItem<T>> items;
  final bool dark;
  final ValueChanged<T> onSelected;

  Rect? _anchorRect() {
    final box = anchorKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    final topLeft = box.localToGlobal(Offset.zero);
    return topLeft & box.size;
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final screen = media.size;
    final anchor = _anchorRect();
    final maxLeft = math.max(
      _screenMargin,
      screen.width - ComposerActionMenuCard.defaultWidth - _screenMargin,
    );
    final left = (anchor?.left ?? _screenMargin)
        .clamp(_screenMargin, maxLeft)
        .toDouble();

    final card = ComposerActionMenuCard<T>(
      items: items,
      dark: dark,
      onSelected: onSelected,
    );

    if (anchor == null) {
      return Stack(
        children: [
          Positioned(
            left: left,
            width: ComposerActionMenuCard.defaultWidth,
            bottom: media.padding.bottom + 72,
            child: SingleChildScrollView(child: card),
          ),
        ],
      );
    }

    final topSpace = anchor.top - _gap - media.padding.top - _screenMargin;
    final openUp = topSpace >= 96;
    if (openUp) {
      return Stack(
        children: [
          Positioned(
            left: left,
            width: ComposerActionMenuCard.defaultWidth,
            bottom: screen.height - anchor.top + _gap,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: math.max(48.0, topSpace)),
              child: SingleChildScrollView(child: card),
            ),
          ),
        ],
      );
    }
    return Stack(
      children: [
        Positioned(
          left: left,
          width: ComposerActionMenuCard.defaultWidth,
          top: anchor.bottom + _gap,
          child: SingleChildScrollView(child: card),
        ),
      ],
    );
  }
}
