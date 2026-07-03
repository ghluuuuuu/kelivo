part of 'assistant_settings_edit_page.dart';

class _SubAgentsTab extends StatelessWidget {
  const _SubAgentsTab({required this.assistantId});
  final String assistantId;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final ap = context.watch<AssistantProvider>();
    final assistant = ap.getById(assistantId)!;

    final selected = assistant.subAgentIds.toSet();

    // Find all assistants that are already bound as sub-agents by OTHER main assistants
    final alreadyBoundSubAgentIds = <String>{};
    for (final other in ap.assistants) {
      if (other.id != assistantId) {
        alreadyBoundSubAgentIds.addAll(other.subAgentIds);
      }
    }

    // Find all assistants that have their own sub-agents (cannot be bound as sub-agents)
    final assistantsWithSubAgents = <String>{};
    for (final a in ap.assistants) {
      if (a.subAgentIds.isNotEmpty) {
        assistantsWithSubAgents.add(a.id);
      }
    }

    // List all OTHER assistants (exclude self to prevent self-delegation)
    // AND exclude assistants already bound by other main assistants (unless already selected)
    // AND exclude assistants that have their own sub-agents (unless already selected)
    final candidates = ap.assistants
        .where((a) => a.id != assistantId)
        .where((a) => !alreadyBoundSubAgentIds.contains(a.id) || selected.contains(a.id))
        .where((a) => !assistantsWithSubAgents.contains(a.id) || selected.contains(a.id))
        .toList();

    Future<void> updateSelected(Set<String> ids) {
      return ap.updateAssistant(
        assistant.copyWith(subAgentIds: ids.toList(growable: false)),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      children: [
        _iosSectionCard(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  SizedBox(
                    width: 36,
                    child: Icon(Lucide.Users, size: 20, color: cs.primary),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.subAgentsSheetTitle,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: AppFontWeights.semibold,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          l10n.subAgentsSheetSubtitle,
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurface.withValues(alpha: 0.62),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (candidates.isNotEmpty) ...[
                    IosIconButton(
                      icon: Lucide.X,
                      size: 18,
                      minSize: 34,
                      padding: const EdgeInsets.all(8),
                      onTap: () async {
                        Haptics.light();
                        await updateSelected(<String>{});
                      },
                    ),
                    const SizedBox(width: 2),
                    IosIconButton(
                      icon: Lucide.Check,
                      size: 18,
                      minSize: 34,
                      padding: const EdgeInsets.all(8),
                      onTap: () async {
                        Haptics.light();
                        await updateSelected(
                          candidates.map((a) => a.id).toSet(),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
            if (candidates.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 14, 12, 18),
                child: Center(
                  child: Text(
                    l10n.subAgentsNoCandidatesMessage,
                    style: TextStyle(
                      color: cs.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ),
              )
            else
              for (final candidate in candidates) ...[
                _iosDivider(context),
                _SubAgentRow(
                  assistant: candidate,
                  selected: selected.contains(candidate.id),
                  isBoundByOthers: alreadyBoundSubAgentIds.contains(candidate.id) && !selected.contains(candidate.id),
                  hasOwnSubAgents: assistantsWithSubAgents.contains(candidate.id) && !selected.contains(candidate.id),
                  onChanged: (enabled) async {
                    Haptics.light();
                    final ids = selected.toSet();
                    if (enabled) {
                      ids.add(candidate.id);
                    } else {
                      ids.remove(candidate.id);
                    }
                    await updateSelected(ids);
                  },
                ),
              ],
          ],
        ),
      ],
    );
  }
}

class _SubAgentRow extends StatelessWidget {
  const _SubAgentRow({
    required this.assistant,
    required this.selected,
    required this.isBoundByOthers,
    required this.hasOwnSubAgents,
    required this.onChanged,
  });

  final Assistant assistant;
  final bool selected;
  final bool isBoundByOthers;
  final bool hasOwnSubAgents;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final isDisabled = isBoundByOthers || hasOwnSubAgents;
    return _TactileRow(
      onTap: isDisabled ? null : () => onChanged(!selected),
      builder: (pressed) {
        final baseColor = isDisabled
            ? cs.onSurface.withValues(alpha: 0.38)
            : cs.onSurface.withValues(alpha: 0.9);
        return _AnimatedPressColor(
          pressed: pressed,
          base: baseColor,
          builder: (color) {
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  SizedBox(
                    width: 36,
                    child: Icon(
                      Lucide.Bot,
                      size: 20,
                      color: isDisabled
                          ? cs.onSurface.withValues(alpha: 0.25)
                          : cs.primary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          assistant.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            color: color,
                            fontWeight: AppFontWeights.semibold,
                          ),
                        ),
                        if (isBoundByOthers)
                          Text(
                            l10n.subAgentAlreadyBound,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: cs.onSurface.withValues(alpha: 0.38),
                            ),
                          )
                        else if (hasOwnSubAgents)
                          Text(
                            l10n.subAgentHasSubAgents,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: cs.onSurface.withValues(alpha: 0.38),
                            ),
                          )
                        else if (assistant.systemPrompt.trim().isNotEmpty)
                          Text(
                            assistant.systemPrompt.trim(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: cs.onSurface.withValues(alpha: 0.5),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (isDisabled)
                    Icon(
                      Lucide.XCircle,
                      size: 16,
                      color: cs.onSurface.withValues(alpha: 0.25),
                    )
                  else
                    IosSwitch(value: selected, onChanged: onChanged),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
