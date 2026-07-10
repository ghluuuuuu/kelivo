import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../icons/lucide_adapter.dart';
import '../l10n/app_localizations.dart';
import '../core/services/chat/chat_service.dart';
import 'package:Kelivo/shared/widgets/ios_switch.dart';

Future<void> showDesktopToolsPopover(
  BuildContext context, {
  required GlobalKey anchorKey,
  required String conversationId,
}) async {
  final overlay = Overlay.maybeOf(context);
  if (overlay == null) return;
  final keyContext = anchorKey.currentContext;
  if (keyContext == null) return;

  final box = keyContext.findRenderObject() as RenderBox?;
  if (box == null) return;
  final offset = box.localToGlobal(Offset.zero);
  final size = box.size;
  final anchorRect = Rect.fromLTWH(
    offset.dx,
    offset.dy,
    size.width,
    size.height,
  );

  late OverlayEntry entry;
  entry = OverlayEntry(
    builder: (ctx) => _DesktopToolsPopover(
      anchorRect: anchorRect,
      anchorWidth: size.width,
      conversationId: conversationId,
      onClose: () {
        try {
          entry.remove();
        } catch (_) {}
      },
    ),
  );
  overlay.insert(entry);
}

class _DesktopToolsPopover extends StatefulWidget {
  const _DesktopToolsPopover({
    required this.anchorRect,
    required this.anchorWidth,
    required this.conversationId,
    required this.onClose,
  });

  final Rect anchorRect;
  final double anchorWidth;
  final String conversationId;
  final VoidCallback onClose;

  @override
  State<_DesktopToolsPopover> createState() => _DesktopToolsPopoverState();
}

class _DesktopToolsPopoverState extends State<_DesktopToolsPopover>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _fadeIn;
  Offset _offset = const Offset(0, 0.12);
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
    );
    _fadeIn = CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      setState(() => _offset = Offset.zero);
      try {
        await _controller.forward();
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    setState(() => _offset = const Offset(0, 1.0));
    try {
      await _controller.reverse();
    } catch (_) {}
    if (mounted) widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.of(context).size;
    final width = (widget.anchorWidth - 16).clamp(260.0, 720.0);
    final left =
        (widget.anchorRect.left + (widget.anchorRect.width - width) / 2).clamp(
          8.0,
          screen.width - width - 8.0,
        );
    final clipHeight = widget.anchorRect.top.clamp(0.0, screen.height);

    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _close,
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: clipHeight,
          child: ClipRect(
            child: Stack(
              children: [
                Positioned(
                  left: left,
                  width: width,
                  bottom: 0,
                  child: FadeTransition(
                    opacity: _fadeIn,
                    child: AnimatedSlide(
                      duration: const Duration(milliseconds: 260),
                      curve: Curves.easeOutCubic,
                      offset: _offset,
                      child: _GlassPanel(
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(14),
                        ),
                        child: _DesktopToolsContent(
                          conversationId: widget.conversationId,
                          onDone: _close,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _GlassPanel extends StatelessWidget {
  const _GlassPanel({required this.child, this.borderRadius});
  final Widget child;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return ClipRRect(
      borderRadius: borderRadius ?? BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: (isDark ? Colors.black : Colors.white).withValues(
              alpha: isDark ? 0.28 : 0.56,
            ),
            border: Border(
              top: BorderSide(
                color: Colors.white.withValues(alpha: isDark ? 0.06 : 0.18),
                width: 0.7,
              ),
              left: BorderSide(
                color: Colors.white.withValues(alpha: isDark ? 0.04 : 0.12),
                width: 0.6,
              ),
              right: BorderSide(
                color: Colors.white.withValues(alpha: isDark ? 0.04 : 0.12),
                width: 0.6,
              ),
            ),
          ),
          child: Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
  }
}

class _DesktopToolsContent extends StatefulWidget {
  const _DesktopToolsContent({
    required this.conversationId,
    required this.onDone,
  });

  final String conversationId;
  final VoidCallback onDone;

  @override
  State<_DesktopToolsContent> createState() => _DesktopToolsContentState();
}

class _DesktopToolsContentState extends State<_DesktopToolsContent> {
  String? _workingDirectory;
  bool _allowShellExecution = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  void _loadState() {
    final chat = context.read<ChatService>();
    setState(() {
      _workingDirectory = chat.getConversationWorkingDirectory(
        widget.conversationId,
      );
      _allowShellExecution =
          chat.getConversation(widget.conversationId)?.allowShellExecution ??
          false;
      _loading = false;
    });
  }

  Future<void> _pickDirectory() async {
    final chat = context.read<ChatService>();
    final result = await FilePicker.platform.getDirectoryPath();
    if (result == null) return;
    await chat.setConversationWorkingDirectory(widget.conversationId, result);
    if (mounted) {
      setState(() {
        _workingDirectory = result;
      });
    }
  }

  Future<void> _clearDirectory() async {
    final chat = context.read<ChatService>();
    await chat.setConversationWorkingDirectory(widget.conversationId, null);
    await chat.setConversationAllowShellExecution(widget.conversationId, false);
    setState(() {
      _workingDirectory = null;
      _allowShellExecution = false;
    });
  }

  Future<void> _toggleShellExecution(bool value) async {
    final chat = context.read<ChatService>();
    await chat.setConversationAllowShellExecution(widget.conversationId, value);
    setState(() {
      _allowShellExecution = value;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    if (_loading) {
      return const SizedBox(
        height: 100,
        child: Center(child: CircularProgressIndicator()),
      );
    }

    return Container(
      constraints: const BoxConstraints(maxHeight: 400),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Row(
            children: [
              Icon(Lucide.FolderTerminal, size: 18, color: cs.primary),
              const SizedBox(width: 8),
              Text(
                l10n.desktopToolsPopoverTitle,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              GestureDetector(
                onTap: widget.onDone,
                child: Icon(Lucide.X, size: 18, color: cs.onSurfaceVariant),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Working directory section
          Text(
            l10n.desktopToolsWorkingDirectoryLabel,
            style: theme.textTheme.labelMedium?.copyWith(
              color: cs.onSurfaceVariant,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 8),
          if (_workingDirectory != null) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _workingDirectory!,
                      style: theme.textTheme.bodySmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: _pickDirectory,
                    child: Icon(Lucide.FolderOpen, size: 16, color: cs.primary),
                  ),
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: _clearDirectory,
                    child: Icon(Lucide.Trash2, size: 16, color: cs.error),
                  ),
                ],
              ),
            ),
          ] else ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.desktopToolsNoWorkingDirectory,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
                GestureDetector(
                  onTap: _pickDirectory,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Lucide.FolderOpen, size: 14, color: cs.primary),
                        const SizedBox(width: 4),
                        Text(
                          l10n.desktopToolsBrowseButton,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: cs.primary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],

          if (_workingDirectory != null) ...[
            const SizedBox(height: 20),
            // Shell execution toggle
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Lucide.Terminal,
                        size: 16,
                        color: cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          l10n.desktopToolsShellExecutionLabel,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      IosSwitch(
                        value: _allowShellExecution,
                        onChanged: _toggleShellExecution,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    l10n.desktopToolsShellExecutionWarning,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: _allowShellExecution
                          ? cs.error.withValues(alpha: 0.8)
                          : cs.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
