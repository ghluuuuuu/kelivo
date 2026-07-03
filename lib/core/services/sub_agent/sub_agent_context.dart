import 'package:flutter/foundation.dart';

import '../api/chat_api_service.dart';

/// Prefix for all sub-agent tool names to avoid collisions with MCP/local tools.
const String subAgentToolPrefix = 'subagent_';

/// Sanitize an assistant ID into a valid function-call tool name.
///
/// OpenAI function names must match `^[a-zA-Z0-9_-]{1,64}$`.
/// Strategy: replace all non-alphanumeric/underscore/hyphen chars with '_',
/// prefix with 'subagent_'. If the result exceeds 64 chars, truncate and
/// append a short hash suffix for uniqueness.
String subAgentToolName(String assistantId) {
  final sanitized = assistantId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
  final name = '$subAgentToolPrefix$sanitized';
  if (name.length <= 64) return name;
  final hash = assistantId.hashCode.toUnsigned(20).toRadixString(36);
  return '${name.substring(0, 64 - hash.length - 1)}_$hash';
}

/// Immutable context threaded through the tool pipeline to support
/// recursive sub-agent delegation (currently depth-limited to 1 level).
class SubAgentContext {
  /// The assistant IDs of all ancestors (including self) in the delegation
  /// chain. Used for cycle detection: if a candidate sub-agent ID is in this
  /// set, the tool handler returns an error instead of running.
  final Set<String> ancestorAssistantIds;

  /// Registry for cancellation propagation.
  final SubAgentCancellationRegistry registry;

  /// The parent request ID (typically the parent conversation ID) used for
  /// cancellation linkage.
  final String parentRequestId;

  /// Callback invoked during sub-agent execution to push real-time progress
  /// (the current message flow) to the parent conversation's UI.
  ///
  /// Parameters:
  /// - [toolCallId]: The tool call ID in the parent conversation.
  /// - [progress]: A map with keys like `subAgentName`, `messages`.
  final void Function(String toolCallId, Map<String, dynamic> progress)?
  onProgress;

  const SubAgentContext({
    required this.ancestorAssistantIds,
    required this.registry,
    required this.parentRequestId,
    this.onProgress,
  });

  /// Whether delegating to [assistantId] would create a cycle.
  bool wouldCycle(String assistantId) =>
      ancestorAssistantIds.contains(assistantId);

  /// Create a child context for a sub-agent run.
  SubAgentContext descend(String assistantId, String childRequestId) {
    return SubAgentContext(
      ancestorAssistantIds: {...ancestorAssistantIds, assistantId},
      registry: registry,
      parentRequestId: childRequestId,
      onProgress: onProgress,
    );
  }
}

/// Registry tracking all active sub-agent request IDs by parent conversation.
///
/// When the parent conversation is cancelled, all child sub-agent streams are
/// cancelled too via [ChatApiService.cancelRequest].
class SubAgentCancellationRegistry {
  final Map<String, Set<String>> _activeByParent = {};
  final Map<String, String> _parentOf = {};
  final Set<String> _cancelled = <String>{};

  void register(String parentRequestId, String subAgentRequestId) {
    _cancelled.remove(subAgentRequestId);
    _activeByParent
        .putIfAbsent(parentRequestId, () => <String>{})
        .add(subAgentRequestId);
    _parentOf[subAgentRequestId] = parentRequestId;
  }

  void unregister(String subAgentRequestId) {
    _cancelled.remove(subAgentRequestId);
    final parent = _parentOf.remove(subAgentRequestId);
    if (parent != null) {
      _activeByParent[parent]?.remove(subAgentRequestId);
      if (_activeByParent[parent]?.isEmpty ?? false) {
        _activeByParent.remove(parent);
      }
    }
  }

  /// Cancel all active sub-agent streams for a given parent conversation.
  void cancelAllForParent(String parentRequestId) {
    final ids = _activeByParent.remove(parentRequestId);
    if (ids == null) return;
    for (final id in ids) {
      _cancelled.add(id);
      _parentOf.remove(id);
      ChatApiService.cancelRequest(id);
    }
  }

  bool isCancelled(String requestId) => _cancelled.contains(requestId);

  @visibleForTesting
  bool hasActiveForParent(String parentRequestId) =>
      _activeByParent.containsKey(parentRequestId) &&
      _activeByParent[parentRequestId]!.isNotEmpty;
}
