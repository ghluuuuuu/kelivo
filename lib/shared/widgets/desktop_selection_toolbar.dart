import 'package:flutter/material.dart';
import 'dart:ui' as ui;
import '../../../icons/lucide_adapter.dart';

/// Custom context menu for SelectionArea / SelectableText on desktop.
/// Shows a compact glass-style menu matching DesktopContextMenu aesthetics
/// instead of the default system toolbar.
Widget desktopSelectionContextMenuBuilder(
  BuildContext context,
  dynamic state, // EditableTextState or SelectableRegionState
) {
  final isDesktop = switch (Theme.of(context).platform) {
    TargetPlatform.windows ||
    TargetPlatform.macOS ||
    TargetPlatform.linux =>
      true,
    _ => false,
  };
  if (!isDesktop) {
    return const SizedBox.shrink();
  }

  final buttons = state.contextMenuButtonItems as List<ContextMenuButtonItem>;
  final anchors = state.contextMenuAnchors as TextSelectionToolbarAnchors;
  final matL10n = MaterialLocalizations.of(context);

  final items = <_SelectionMenuItem>[];
  for (final btn in buttons) {
    IconData? icon;
    String label = btn.label ?? '';

    if (btn.type == ContextMenuButtonType.copy) {
      icon = Lucide.Copy;
      label = matL10n.copyButtonLabel;
    } else if (btn.type == ContextMenuButtonType.selectAll) {
      icon = Lucide.ListTree;
      label = matL10n.selectAllButtonLabel;
    } else if (btn.type == ContextMenuButtonType.cut) {
      icon = Lucide.Clipboard;
      label = matL10n.cutButtonLabel;
    } else if (btn.type == ContextMenuButtonType.paste) {
      icon = Lucide.ClipboardCheck;
      label = matL10n.pasteButtonLabel;
    } else if (btn.type == ContextMenuButtonType.delete) {
      icon = Lucide.Trash2;
      label = matL10n.deleteButtonTooltip;
    }

    items.add(_SelectionMenuItem(
      icon: icon,
      label: label,
      onPressed: () {
        state.hideToolbar();
        btn.onPressed?.call();
      },
    ));
  }

  return _DesktopSelectionMenu(
    anchors: anchors,
    items: items,
  );
}

class _SelectionMenuItem {
  final IconData? icon;
  final String label;
  final VoidCallback onPressed;

  _SelectionMenuItem({
    this.icon,
    required this.label,
    required this.onPressed,
  });
}

class _DesktopSelectionMenu extends StatelessWidget {
  const _DesktopSelectionMenu({
    required this.anchors,
    required this.items,
  });

  final TextSelectionToolbarAnchors anchors;
  final List<_SelectionMenuItem> items;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final screen = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);

    const double menuWidth = 140;
    final double estHeight = items.length * 36.0;

    double x = anchors.primaryAnchor.dx;
    double y = anchors.primaryAnchor.dy;

    final availableBelow = screen.height - padding.bottom - y - 8;
    if (availableBelow < estHeight && y - padding.top > estHeight) {
      y = y - estHeight - 8;
    }

    x = x.clamp(padding.left + 8, screen.width - padding.right - menuWidth - 8);
    y = y.clamp(padding.top + 8, screen.height - padding.bottom - estHeight - 8);

    return Stack(
      children: [
        Positioned(
          left: x,
          top: y,
          child: Container(
            constraints: const BoxConstraints(
              minWidth: menuWidth,
              maxWidth: menuWidth,
            ),
            decoration: ShapeDecoration(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.08)
                      : cs.outlineVariant.withValues(alpha: 0.2),
                  width: 1,
                ),
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF1C1C1E).withValues(alpha: 0.66)
                        : Colors.white.withValues(alpha: 0.66),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final it in items)
                        _SelectionMenuButton(
                          icon: it.icon,
                          label: it.label,
                          onTap: it.onPressed,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SelectionMenuButton extends StatefulWidget {
  const _SelectionMenuButton({
    this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData? icon;
  final String label;
  final VoidCallback onTap;

  @override
  State<_SelectionMenuButton> createState() => _SelectionMenuButtonState();
}

class _SelectionMenuButtonState extends State<_SelectionMenuButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = _hover
        ? (isDark
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.black.withValues(alpha: 0.05))
        : Colors.transparent;
    final ic = cs.onSurface.withValues(alpha: 0.9);

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(color: bg),
          child: Row(
            children: [
              if (widget.icon != null) ...[
                Icon(widget.icon, size: 16, color: ic),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: cs.onSurface,
                    decoration: TextDecoration.none,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
