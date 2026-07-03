import 'package:flutter/material.dart';
import '../../../l10n/app_localizations.dart';
import '../../../icons/lucide_adapter.dart';
import 'package:provider/provider.dart';
import '../../../core/providers/settings_provider.dart';
import '../../../core/providers/assistant_provider.dart';
import '../../../core/models/assistant.dart';
import 'dart:io' show File;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'assistant_settings_edit_page.dart';
import '../../../utils/avatar_cache.dart';
import '../../../utils/sandbox_path_resolver.dart';
import '../../../core/services/haptics.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import '../../../shared/widgets/snackbar.dart';
import '../../../theme/app_font_weights.dart';

class AssistantSettingsPage extends StatefulWidget {
  const AssistantSettingsPage({super.key});

  @override
  State<AssistantSettingsPage> createState() => _AssistantSettingsPageState();
}

class _AssistantSettingsPageState extends State<AssistantSettingsPage> {
  // Drag state: null = not dragging, {'type': 'root'/'sub', 'parentId': id?}
  Map<String, dynamic>? _draggingAssistantType;

  // Collapsed state for root assistants
  final Set<String> _collapsedRootAssistants = {};

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;

    final assistants = context.watch<AssistantProvider>().assistants;

    // Build assistant map for quick lookup
    final assistantMap = {for (final a in assistants) a.id: a};

    // Find all sub-agent IDs
    final subAgentIds = <String>{};
    for (final a in assistants) {
      for (final subId in a.subAgentIds) {
        if (assistantMap.containsKey(subId)) {
          subAgentIds.add(subId);
        }
      }
    }

    // Get root assistants
    final rootAssistants = assistants.where((a) => !subAgentIds.contains(a.id)).toList();

    // Build flat data list
    final flatData = <_DragItemData>[];
    final dragging = _draggingAssistantType;
    final draggingParentId = dragging != null && dragging['type'] == 'sub' ? dragging['parentId'] as String? : null;

    for (int rootIdx = 0; rootIdx < rootAssistants.length; rootIdx++) {
      final root = rootAssistants[rootIdx];
      flatData.add(_DragItemData(
        id: root.id,
        type: _DragItemType.root,
        parentId: null,
        indexInParent: rootIdx,
        level: 0,
      ));
      // Always show subs unless collapsed or dragging a sub that's not this parent's
      final isCollapsed = _collapsedRootAssistants.contains(root.id);
      if (!isCollapsed && (draggingParentId == null || draggingParentId == root.id)) {
        for (int subIdx = 0; subIdx < root.subAgentIds.length; subIdx++) {
          final subId = root.subAgentIds[subIdx];
          final sub = assistantMap[subId];
          if (sub != null) {
            flatData.add(_DragItemData(
              id: sub.id,
              type: _DragItemType.sub,
              parentId: root.id,
              indexInParent: subIdx,
              level: 1,
            ));
          }
        }
      }
    }

    return Scaffold(
      appBar: AppBar(
        leading: Tooltip(
          message: l10n.settingsPageBackButton,
          child: _TactileIconButton(
            icon: Lucide.ArrowLeft,
            color: cs.onSurface,
            size: 22,
            onTap: () => Navigator.of(context).maybePop(),
          ),
        ),
        title: Text(l10n.assistantSettingsPageTitle),
        actions: [
          Tooltip(
            message: l10n.assistantSettingsAddSheetSave,
            child: _TactileIconButton(
              icon: Lucide.Plus,
              color: cs.onSurface,
              size: 22,
              onTap: () async {
                final assistantProvider = context.read<AssistantProvider>();
                final name = await _showAddAssistantSheet(context);
                if (!context.mounted || name == null) return;
                final id = await assistantProvider.addAssistant(
                  name: name.trim(),
                  context: context,
                );
                if (!context.mounted) return;
                await Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => AssistantSettingsEditPage(assistantId: id),
                  ),
                );
              },
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: ReorderableListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 100),
        itemCount: flatData.length,
        onReorderItem: (oldIndex, newIndex) async {
          try {
            if (oldIndex >= flatData.length || newIndex >= flatData.length) {
              return;
            }
            final oldData = flatData[oldIndex];
            final assistantProvider = context.read<AssistantProvider>();

            if (oldData.type == _DragItemType.root) {
              // Reordering a root: find the actual root indices
              final rootItems = flatData.where((d) => d.type == _DragItemType.root).toList();
              final oldRootIdx = rootItems.indexWhere((d) => d.id == oldData.id);
              if (oldRootIdx == -1) return;

              // Find what root is at the new position in flatData
              int newRootIdx = 0;
              for (int i = 0; i <= newIndex && i < flatData.length; i++) {
                if (flatData[i].type == _DragItemType.root) {
                  newRootIdx = rootItems.indexWhere((d) => d.id == flatData[i].id);
                }
              }

              // If dropped after last root, use last position
              if (newIndex >= flatData.length - 1) {
                newRootIdx = rootItems.length - 1;
              }

              if (oldRootIdx != newRootIdx) {
                await assistantProvider.reorderRootAssistantsWithin(
                  allSubsetIds: assistants.map((a) => a.id).toList(),
                  oldIndex: oldRootIdx,
                  newIndex: newRootIdx,
                );
              }
            } else {
              // Reordering a sub: must stay within same parent
              final parentId = oldData.parentId!;

              // Find all sub items with same parent in flatData
              final subItems = flatData.where((d) => d.type == _DragItemType.sub && d.parentId == parentId).toList();
              final oldSubIdx = subItems.indexWhere((d) => d.id == oldData.id);
              if (oldSubIdx == -1) return;

              // Find what sub is at the new position
              int newSubIdx = oldSubIdx;

              if (newIndex >= 0 && newIndex < flatData.length) {
                final newData = flatData[newIndex];
                if (newData.type == _DragItemType.sub && newData.parentId == parentId) {
                  newSubIdx = subItems.indexWhere((d) => d.id == newData.id);
                } else if (newData.type == _DragItemType.root) {
                  // Dropped on a root: find the parent and decide start/end
                  final parent = assistantMap[parentId];
                  if (parent != null) {
                    final parentFlatIdx = flatData.indexWhere((d) => d.id == parentId);
                    if (newIndex < parentFlatIdx) {
                      newSubIdx = 0;
                    } else {
                      newSubIdx = parent.subAgentIds.length - 1;
                    }
                  }
                }
              }

              // Clamp to valid range
              final parent = assistantMap[parentId];
              if (parent != null) {
                if (newSubIdx < 0) newSubIdx = 0;
                if (newSubIdx >= parent.subAgentIds.length) {
                  newSubIdx = parent.subAgentIds.length - 1;
                }

                if (oldSubIdx != newSubIdx) {
                  await assistantProvider.reorderSubAgents(
                    parentId: parentId,
                    oldIndex: oldSubIdx,
                    newIndex: newSubIdx,
                  );
                }
              }
            }
          } catch (_) {}
          if (mounted) {
            setState(() {
              _draggingAssistantType = null;
            });
          }
        },
        proxyDecorator: (child, index, animation) {
          return AnimatedBuilder(
            animation: animation,
            builder: (context, _) {
              final t = Curves.easeOutBack.transform(animation.value);
              return Transform.scale(
                scale: 0.98 + 0.02 * t,
                child: Material(
                  elevation: 0, // remove drag shadow
                  shadowColor: Colors.transparent,
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(14),
                  child: child,
                ),
              );
            },
          );
        },
        itemBuilder: (context, index) {
          final data = flatData[index];
          final item = assistantMap[data.id]!;
          final hasSubs = data.type == _DragItemType.root && item.subAgentIds.isNotEmpty;
          final isCollapsed = _collapsedRootAssistants.contains(item.id);

          Widget card = Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _AssistantCard(
              item: item,
              hasSubAgents: hasSubs,
              isCollapsed: isCollapsed,
              onToggleCollapse: hasSubs
                  ? () {
                      setState(() {
                        if (_collapsedRootAssistants.contains(item.id)) {
                          _collapsedRootAssistants.remove(item.id);
                        } else {
                          _collapsedRootAssistants.add(item.id);
                        }
                      });
                    }
                  : null,
              level: data.level,
            ),
          );

          card = Listener(
            key: ValueKey('assistant-${data.id}-${data.type}'),
            onPointerDown: (_) {
              setState(() {
                if (data.type == _DragItemType.root) {
                  _draggingAssistantType = {'type': 'root', 'parentId': null};
                } else {
                  _draggingAssistantType = {'type': 'sub', 'parentId': data.parentId};
                }
              });
            },
            onPointerUp: (_) {
              setState(() {
                _draggingAssistantType = null;
              });
            },
            onPointerCancel: (_) {
              setState(() {
                _draggingAssistantType = null;
              });
            },
            child: ReorderableDelayedDragStartListener(
              index: index,
              child: card,
            ),
          );

          return card;
        },
      ),
    );
  }
}

class _AssistantCard extends StatelessWidget {
  const _AssistantCard({
    required this.item,
    this.hasSubAgents = false,
    this.isCollapsed = false,
    this.onToggleCollapse,
    this.level = 0,
  });

  final Assistant item;
  final bool hasSubAgents;
  final bool isCollapsed;
  final VoidCallback? onToggleCollapse;
  final int level;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final baseBg = isDark
        ? Colors.white10
        : Colors.white.withValues(alpha: 0.96);
    final content = _TactileCard(
      onTap: () {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => AssistantSettingsEditPage(assistantId: item.id),
          ),
        );
      },
      builder: (pressed, overlay) {
        return Container(
          decoration: BoxDecoration(
            color: Color.alphaBlend(overlay, baseBg),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: Theme.of(context).colorScheme.outlineVariant.withValues(
                alpha: isDark ? 0.12 : 0.08,
              ),
              width: 0.8,
            ),
          ),
          child: Padding(
            padding: EdgeInsets.fromLTRB(12 + level * 20, 12, 12, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hasSubAgents)
                  _TactileIconButton(
                    icon: isCollapsed ? Lucide.ChevronRight : Lucide.ChevronDown,
                    color: cs.onSurface.withValues(alpha: 0.5),
                    size: 18,
                    onTap: onToggleCollapse ?? () {},
                  ),
                if (hasSubAgents) const SizedBox(width: 8),
                _AssistantAvatar(item: item, size: 44),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              item.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: AppFontWeights.emphasis,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        (item.systemPrompt.trim().isEmpty
                            ? l10n.assistantSettingsNoPromptPlaceholder
                            : item.systemPrompt),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: cs.onSurface.withValues(alpha: 0.7),
                          height: 1.25,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

    return Slidable(
      key: ValueKey('slidable-assistant-${item.id}'),
      endActionPane: ActionPane(
        motion: const StretchMotion(),
        extentRatio: 0.6,
        children: [
          CustomSlidableAction(
            autoClose: true,
            backgroundColor: Colors.transparent,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            onPressed: (_) async {
              final assistantProvider = context.read<AssistantProvider>();
              final newId = await assistantProvider.duplicateAssistant(
                item.id,
                l10n: l10n,
              );
              if (!context.mounted) return;
              if (newId != null) {
                showAppSnackBar(
                  context,
                  message: l10n.assistantSettingsCopySuccess,
                  type: NotificationType.success,
                );
              }
            },
            child: Container(
              width: double.infinity,
              height: double.infinity,
              decoration: BoxDecoration(
                color: isDark
                    ? cs.primary.withValues(alpha: 0.16)
                    : cs.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: cs.primary.withValues(alpha: 0.35)),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: SizedBox.expand(
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Lucide.Copy, color: cs.primary, size: 18),
                        const SizedBox(width: 6),
                        Text(
                          l10n.assistantSettingsCopyButton,
                          style: TextStyle(
                            color: cs.primary,
                            fontWeight: AppFontWeights.emphasis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          CustomSlidableAction(
            autoClose: true,
            backgroundColor: Colors.transparent,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            onPressed: (_) async {
              final assistantProvider = context.read<AssistantProvider>();
              final count = assistantProvider.assistants.length;
              if (count <= 1) {
                showAppSnackBar(
                  context,
                  message: l10n.assistantSettingsAtLeastOneAssistantRequired,
                  type: NotificationType.warning,
                );
                return;
              }
              final ok = await _confirmDelete(context, l10n);
              if (!context.mounted || ok != true) return;
              final success = await assistantProvider.deleteAssistant(item.id);
              if (!context.mounted) return;
              if (success != true) {
                showAppSnackBar(
                  context,
                  message: l10n.assistantSettingsAtLeastOneAssistantRequired,
                  type: NotificationType.warning,
                );
              }
            },
            child: Container(
              width: double.infinity,
              height: double.infinity,
              decoration: BoxDecoration(
                color: isDark
                    ? cs.error.withValues(alpha: 0.22)
                    : cs.error.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: cs.error.withValues(alpha: 0.35)),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: SizedBox.expand(
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Lucide.Trash2, color: cs.error, size: 18),
                        const SizedBox(width: 6),
                        Text(
                          l10n.assistantSettingsDeleteButton,
                          style: TextStyle(
                            color: cs.error,
                            fontWeight: AppFontWeights.emphasis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      child: content,
    );
  }
}

// --- iOS-style tactile helpers ---

class _TactileIconButton extends StatefulWidget {
  const _TactileIconButton({
    required this.icon,
    required this.color,
    required this.onTap,
    this.size = 22,
  });
  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  final double size;
  @override
  State<_TactileIconButton> createState() => _TactileIconButtonState();
}

class _TactileIconButtonState extends State<_TactileIconButton> {
  bool _pressed = false;
  @override
  Widget build(BuildContext context) {
    final base = widget.color;
    final pressColor = base.withValues(alpha: 0.7);
    final icon = Icon(
      widget.icon,
      size: widget.size,
      color: _pressed ? pressColor : base,
    );
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: () {
          Haptics.light();
          widget.onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: icon,
        ),
      ),
    );
  }
}

class _TactileCard extends StatefulWidget {
  const _TactileCard({required this.builder, this.onTap});
  final Widget Function(bool pressed, Color overlay) builder;
  final VoidCallback? onTap;
  @override
  State<_TactileCard> createState() => _TactileCardState();
}

class _TactileCardState extends State<_TactileCard> {
  bool _pressed = false;
  void _set(bool v) {
    if (_pressed != v) setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final overlay = _pressed
        ? (isDark
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.black.withValues(alpha: 0.04))
        : Colors.transparent;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.onTap == null ? null : (_) => _set(true),
      onTapUp: widget.onTap == null ? null : (_) => _set(false),
      onTapCancel: widget.onTap == null ? null : () => _set(false),
      onTap: widget.onTap == null
          ? null
          : () {
              if (context.read<SettingsProvider>().hapticsOnCardTap) {
                Haptics.soft();
              }
              widget.onTap!.call();
            },
      child: AnimatedScale(
        scale: _pressed ? 0.98 : 1.0,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          child: widget.builder(_pressed, overlay),
        ),
      ),
    );
  }
}

Future<String?> _showAddAssistantSheet(BuildContext context) async {
  final l10n = AppLocalizations.of(context)!;
  final controller = TextEditingController();
  String? result;
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      final isDark = Theme.of(ctx).brightness == Brightness.dark;
      final bottomInset = MediaQuery.of(ctx).viewInsets.bottom;
      return SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 12,
            bottom: bottomInset + 16,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: cs.onSurface.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Center(
                child: Text(
                  l10n.assistantSettingsAddSheetTitle,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: AppFontWeights.semibold,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: controller,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: l10n.assistantSettingsAddSheetHint,
                  filled: true,
                  fillColor: isDark ? Colors.white10 : const Color(0xFFF2F3F5),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                      color: cs.outlineVariant.withValues(alpha: 0.4),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                      color: cs.outlineVariant.withValues(alpha: 0.4),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                      color: cs.primary.withValues(alpha: 0.5),
                    ),
                  ),
                ),
                onSubmitted: (_) =>
                    Navigator.of(ctx).pop(controller.text.trim()),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: _IosOutlineButton(
                      label: l10n.assistantSettingsAddSheetCancel,
                      onTap: () => Navigator.of(ctx).pop(),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _IosFilledButton(
                      label: l10n.assistantSettingsAddSheetSave,
                      onTap: () =>
                          Navigator.of(ctx).pop(controller.text.trim()),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  ).then((val) => result = val as String?);
  final trimmed = (result ?? '').trim();
  if (trimmed.isEmpty) return null;
  return trimmed;
}

Future<bool?> _confirmDelete(
  BuildContext context,
  AppLocalizations l10n,
) async {
  return showDialog<bool>(
    context: context,
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      return AlertDialog(
        title: Text(l10n.assistantSettingsDeleteDialogTitle),
        content: Text(l10n.assistantSettingsDeleteDialogContent),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.assistantSettingsDeleteDialogCancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              l10n.assistantSettingsDeleteDialogConfirm,
              style: TextStyle(color: cs.error),
            ),
          ),
        ],
      );
    },
  );
}

class _AssistantAvatar extends StatelessWidget {
  const _AssistantAvatar({required this.item, this.size = 40});
  final Assistant item;
  final double size;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final av = (item.avatar ?? '').trim();
    if (av.isNotEmpty) {
      if (av.startsWith('http')) {
        return FutureBuilder<String?>(
          future: AvatarCache.getPath(av),
          builder: (ctx, snap) {
            final p = snap.data;
            if (p != null && File(p).existsSync()) {
              return ClipOval(
                child: Image(
                  image: FileImage(File(p)),
                  width: size,
                  height: size,
                  fit: BoxFit.cover,
                ),
              );
            }
            return ClipOval(
              child: Image.network(
                av,
                width: size,
                height: size,
                fit: BoxFit.cover,
                errorBuilder: (c, e, s) => _initial(cs),
              ),
            );
          },
        );
      } else if (!kIsWeb && (av.startsWith('/') || av.contains(':'))) {
        final fixed = SandboxPathResolver.fix(av);
        final f = File(fixed);
        if (f.existsSync()) {
          return ClipOval(
            child: Image(
              image: FileImage(f),
              width: size,
              height: size,
              fit: BoxFit.cover,
            ),
          );
        }
        return _initial(cs);
      } else {
        return _emoji(cs, av);
      }
    }
    return _initial(cs);
  }

  Widget _initial(ColorScheme cs) {
    final letter = item.name.isNotEmpty ? item.name.characters.first : '?';
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: 0.15),
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Text(
        letter,
        style: TextStyle(
          color: cs.primary,
          fontWeight: AppFontWeights.emphasis,
          fontSize: size * 0.42,
        ),
      ),
    );
  }

  Widget _emoji(ColorScheme cs, String emoji) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: 0.15),
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Text(
        emoji.characters.take(1).toString(),
        style: TextStyle(fontSize: size * 0.5),
      ),
    );
  }
}

class _IosOutlineButton extends StatefulWidget {
  const _IosOutlineButton({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;
  @override
  State<_IosOutlineButton> createState() => _IosOutlineButtonState();
}

class _IosOutlineButtonState extends State<_IosOutlineButton> {
  bool _pressed = false;
  void _set(bool v) {
    if (_pressed != v) setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _set(true),
      onTapUp: (_) =>
          Future.delayed(const Duration(milliseconds: 80), () => _set(false)),
      onTapCancel: () => _set(false),
      onTap: () {
        Haptics.soft();
        widget.onTap();
      },
      child: AnimatedScale(
        scale: _pressed ? 0.97 : 1.0,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: cs.primary.withValues(alpha: 0.5)),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              color: cs.primary,
              fontWeight: AppFontWeights.semibold,
            ),
          ),
        ),
      ),
    );
  }
}

class _IosFilledButton extends StatefulWidget {
  const _IosFilledButton({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;
  @override
  State<_IosFilledButton> createState() => _IosFilledButtonState();
}

class _IosFilledButtonState extends State<_IosFilledButton> {
  bool _pressed = false;
  void _set(bool v) {
    if (_pressed != v) setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _set(true),
      onTapUp: (_) =>
          Future.delayed(const Duration(milliseconds: 80), () => _set(false)),
      onTapCancel: () => _set(false),
      onTap: () {
        Haptics.soft();
        widget.onTap();
      },
      child: AnimatedScale(
        scale: _pressed ? 0.97 : 1.0,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: cs.primary,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              color: cs.onPrimary,
              fontWeight: AppFontWeights.semibold,
            ),
          ),
        ),
      ),
    );
  }
}

enum _DragItemType { root, sub }

class _DragItemData {
  final String id;
  final _DragItemType type;
  final String? parentId;
  final int indexInParent;
  final int level;

  _DragItemData({
    required this.id,
    required this.type,
    required this.parentId,
    required this.indexInParent,
    required this.level,
  });
}
