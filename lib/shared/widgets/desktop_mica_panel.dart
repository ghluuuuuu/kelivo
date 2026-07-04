import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

class DesktopMicaPanel extends StatefulWidget {
  const DesktopMicaPanel({
    super.key,
    required this.child,
    this.width,
    this.height,
    this.borderRadius,
    this.padding,
    this.border,
  });

  final Widget child;
  final double? width;
  final double? height;
  final BorderRadius? borderRadius;
  final EdgeInsetsGeometry? padding;
  final BoxBorder? border;

  @override
  State<DesktopMicaPanel> createState() => _DesktopMicaPanelState();
}

class _DesktopMicaPanelState extends State<DesktopMicaPanel>
    with WindowListener {
  bool _focused = true;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    _loadFocus();
  }

  Future<void> _loadFocus() async {
    try {
      final focused = await windowManager.isFocused();
      if (mounted) setState(() => _focused = focused);
    } catch (_) {}
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowFocus() {
    if (mounted) setState(() => _focused = true);
  }

  @override
  void onWindowBlur() {
    if (mounted) setState(() => _focused = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final radius = widget.borderRadius ?? BorderRadius.zero;

    // When window is unfocused, transition to a more opaque, desaturated look
    final bgActive = isDark
        ? const Color.fromARGB(189, 18, 18, 20)
        : const Color.fromARGB(182, 255, 255, 255);
    final bgInactive = isDark
        ? const Color.fromARGB(255, 18, 18, 20)
        : const Color.fromARGB(255, 243, 243, 243);

    final overlayActive = isDark
        ? Colors.white.withValues(alpha: 0.01)
        : Colors.white.withValues(alpha: 0.01);
    final overlayInactive = Colors.transparent;

    final bg = _focused ? bgActive : bgInactive;
    final overlay = _focused ? overlayActive : overlayInactive;

    final resolvedBorder =
        widget.border ??
        Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.10)
              : Colors.black.withValues(alpha: 0.08),
          width: 1,
        );

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      width: widget.width,
      height: widget.height,
      padding: widget.padding,
      decoration: BoxDecoration(
        color: Color.alphaBlend(overlay, bg),
        borderRadius: radius,
        border: resolvedBorder,
      ),
      child: widget.child,
    );
  }
}
