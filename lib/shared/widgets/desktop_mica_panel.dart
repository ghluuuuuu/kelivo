import 'package:flutter/material.dart';

class DesktopMicaPanel extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final radius = borderRadius ?? BorderRadius.zero;
    final bg = isDark
        ? const Color.fromARGB(189, 18, 18, 20)
        : const Color.fromARGB(182, 255, 255, 255);
    final overlay = isDark
        ? Colors.white.withValues(alpha: 0.01)
        : Colors.white.withValues(alpha: 0.01);
    final resolvedBorder =
        border ??
        Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.10)
              : Colors.black.withValues(alpha: 0.08),
          width: 1,
        );

    return Container(
      width: width,
      height: height,
      padding: padding,
      decoration: BoxDecoration(
        color: Color.alphaBlend(overlay, bg),
        borderRadius: radius,
        border: resolvedBorder,
      ),
      child: child,
    );
  }
}
