import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../l10n/app_localizations.dart';

/// A vertical pixel-art style progress indicator that shows context usage.
///
/// Displays a 3×8 grid of pixel blocks. Filled blocks represent the ratio of
/// current context tokens to max context tokens. Color shifts from green
/// to amber to red as usage increases.
/// Tap (mobile) or hover (desktop) to see detailed token breakdown.
class ContextProgressIndicator extends StatelessWidget {
  const ContextProgressIndicator({
    super.key,
    required this.currentTokens,
    required this.maxTokens,
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.width = 8,
    this.height = 17,
  });

  /// Total tokens used in the conversation (input + output).
  final int currentTokens;

  /// Maximum context tokens supported by the model.
  final int maxTokens;

  /// Sum of all prompt tokens (input) across the conversation.
  final int inputTokens;

  /// Sum of all completion tokens (output) across the conversation.
  final int outputTokens;

  /// Width of the indicator in logical pixels.
  final double width;

  /// Height of the indicator in logical pixels.
  final double height;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final l10n = AppLocalizations.of(context)!;

    final ratio = maxTokens > 0
        ? (currentTokens / maxTokens).clamp(0.0, 1.0)
        : 0.0;

    // Color based on usage level
    Color fillColor;
    if (ratio < 0.5) {
      fillColor = isDark ? const Color(0xFF4ADE80) : const Color(0xFF22C55E);
    } else if (ratio < 0.8) {
      fillColor = isDark ? const Color(0xFFFBBF24) : const Color(0xFFF59E0B);
    } else {
      fillColor = isDark ? const Color(0xFFF87171) : const Color(0xFFEF4444);
    }

    final emptyColor = isDark
        ? Colors.white.withValues(alpha: 0.12)
        : Colors.black.withValues(alpha: 0.10);

    // Pixel grid: 3 columns x 8 rows = 24 cells
    const int cols = 3;
    const int rows = 8;
    const double gap = 0.5;
    final cellW = (width - gap * (cols - 1)) / cols;
    final cellH = (height - gap * (rows - 1)) / rows;

    final totalCells = cols * rows;
    final filledCells = (ratio * totalCells).round();

    final inputPct = maxTokens > 0
        ? (inputTokens / maxTokens * 100).clamp(0.0, 100.0).round()
        : 0;
    final outputPct = maxTokens > 0
        ? (outputTokens / maxTokens * 100).clamp(0.0, 100.0).round()
        : 0;
    final totalPct = (ratio * 100).round();

    final tooltipMessage = '${l10n.contextProgressInput}: ${_formatTokens(inputTokens)} · $inputPct%\n'
        '${l10n.contextProgressOutput}: ${_formatTokens(outputTokens)} · $outputPct%\n'
        '${l10n.contextProgressTotal}: ${_formatTokens(currentTokens)} · $totalPct%\n'
        '${l10n.contextProgressMax}: ${_formatTokens(maxTokens)}';

    return Tooltip(
      message: tooltipMessage,
      waitDuration: const Duration(milliseconds: 200),
      triggerMode: TooltipTriggerMode.tap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
        },
        child: SizedBox(
          width: width,
          height: height,
          child: CustomPaint(
            painter: _PixelProgressPainter(
              cols: cols,
              rows: rows,
              cellW: cellW,
              cellH: cellH,
              gap: gap,
              filledCells: filledCells,
              fillColor: fillColor,
              emptyColor: emptyColor,
            ),
          ),
        ),
      ),
    );
  }

  String _formatTokens(int tokens) {
    if (tokens >= 1000000) {
      return '${(tokens / 1000000).toStringAsFixed(1)}M';
    } else if (tokens >= 1000) {
      return '${(tokens / 1000).toStringAsFixed(1)}K';
    }
    return tokens.toString();
  }
}

class _PixelProgressPainter extends CustomPainter {
  const _PixelProgressPainter({
    required this.cols,
    required this.rows,
    required this.cellW,
    required this.cellH,
    required this.gap,
    required this.filledCells,
    required this.fillColor,
    required this.emptyColor,
  });

  final int cols;
  final int rows;
  final double cellW;
  final double cellH;
  final double gap;
  final int filledCells;
  final Color fillColor;
  final Color emptyColor;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();

    // Draw cells bottom-up, left-to-right
    int drawn = 0;
    for (int row = rows - 1; row >= 0; row--) {
      for (int col = 0; col < cols; col++) {
        final x = col * (cellW + gap);
        final y = row * (cellH + gap);
        final rect = Rect.fromLTWH(x, y, cellW, cellH);

        paint.color = drawn < filledCells ? fillColor : emptyColor;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            rect,
            Radius.circular(cellW * 0.2),
          ),
          paint,
        );
        drawn++;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PixelProgressPainter oldDelegate) =>
      filledCells != oldDelegate.filledCells ||
      fillColor != oldDelegate.fillColor ||
      emptyColor != oldDelegate.emptyColor ||
      cellW != oldDelegate.cellW ||
      cellH != oldDelegate.cellH;
}
