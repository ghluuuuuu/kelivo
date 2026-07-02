import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../../core/models/assistant.dart';
import '../../../core/providers/settings_provider.dart';
import '../../../core/services/api/chat_api_service.dart';
import '../../../core/services/sub_agent/sub_agent_context.dart';
import 'tool_handler_service.dart';

/// Result of a sub-agent run, carrying the final text and the full message
/// flow for UI rendering.
class SubAgentRunResult {
  /// The final text result to return to the parent LLM as the tool result.
  final String text;

  /// The complete message flow for UI display:
  /// - `{'role': 'user', 'content': task}`
  /// - `{'role': 'assistant', 'content': finalText, 'toolEvents': [...]}`
  final List<Map<String, dynamic>> messages;

  /// The display name of the sub-agent.
  final String assistantName;

  /// Error message if the run failed.
  final String? error;

  const SubAgentRunResult({
    required this.text,
    required this.messages,
    required this.assistantName,
    this.error,
  });
}

/// Runs a sub-agent to completion by driving [ChatApiService.sendMessageStream]
/// in a self-contained loop. Does NOT use [ChatService] — the sub-agent's
/// messages are collected in-memory and returned via [SubAgentRunResult].
///
/// Design constraints:
/// - **No recursion**: sub-agent tools (`subagent_` prefix) are filtered from
///   the tool list so a sub-agent cannot delegate further.
/// - **No interactive tools**: `askUserService` and `approvalService` are null,
///   so ask_user/approval return error JSON instead of blocking.
/// - **Cancellable**: uses a unique `requestId` registered with
///   [SubAgentCancellationRegistry] for parent-cancel propagation.
class SubAgentRunner {
  SubAgentRunner({
    required this.contextProvider,
    required this.subAgentContext,
  });

  final BuildContext contextProvider;
  final SubAgentContext subAgentContext;

  late final String requestId = 'subagent_${const Uuid().v4()}';

  Future<SubAgentRunResult> run({
    required Assistant assistant,
    required String task,
    String? toolCallId,
  }) async {
    final startTime = DateTime.now();
    final settings = contextProvider.read<SettingsProvider>();

    // Resolve provider/model: assistant override → global default
    final providerKey =
        assistant.chatModelProvider ?? settings.currentModelProvider;
    final modelId = assistant.chatModelId ?? settings.currentModelId;
    if (providerKey == null ||
        modelId == null ||
        providerKey.isEmpty ||
        modelId.isEmpty) {
      return SubAgentRunResult(
        text: jsonEncode({
          'type': 'tool_error',
          'error': 'model_not_configured',
          'message':
              'The sub-agent does not have a model configured and no global default is available.',
        }),
        messages: const [],
        assistantName: assistant.name,
        error: 'model_not_configured',
      );
    }
    final config = settings.getProviderConfig(providerKey);

    // Register for cancellation propagation
    subAgentContext.registry.register(
      subAgentContext.parentRequestId,
      requestId,
    );

    final messages = <Map<String, dynamic>>[
      {'role': 'user', 'content': task, 'type': 'user'},
    ];

    void pushProgress({bool streaming = true, int? elapsedMs}) {
      if (toolCallId == null || toolCallId.isEmpty) return;
      subAgentContext.onProgress?.call(toolCallId, {
        'subAgentName': assistant.name,
        'messages': List<Map<String, dynamic>>.of(messages),
        'streaming': streaming,
        if (elapsedMs != null) 'elapsedMs': elapsedMs,
      });
    }

    // Push initial state: task dispatched, waiting for sub-agent response
    pushProgress();

    try {
      // Build API messages: system + user (minimal, clean slate)
      final apiMessages = <Map<String, dynamic>>[
        {
          'role': 'system',
          'content': assistant.systemPrompt.isNotEmpty
              ? assistant.systemPrompt
              : 'You are a helpful sub-agent. Complete the delegated task concisely.',
        },
        {'role': 'user', 'content': task},
      ];

      // Build sub-agent tools via ToolHandlerService
      final toolHandler = ToolHandlerService(contextProvider: contextProvider);
      final childContext = subAgentContext.descend(assistant.id, requestId);
      var toolDefs = toolHandler.buildToolDefinitions(
        settings,
        assistant,
        providerKey,
        modelId,
        false, // hasBuiltInSearch
        isToolModel: (_, __) => true,
        subAgentContext: childContext,
      );
      // Hard-filter: remove any subagent_ prefix tools (depth=1 hard limit)
      toolDefs = toolDefs
          .where((t) {
            final fn = t['function'];
            return fn is! Map ||
                (fn['name'] as String?)?.startsWith(subAgentToolPrefix) != true;
          })
          .toList(growable: false);
      final onToolCall = toolDefs.isNotEmpty
          ? toolHandler.buildToolCallHandler(
              settings,
              assistant,
              approvalService: null,
              askUserService: null,
              subAgentContext: childContext,
            )
          : null;

      // Consume the stream, buffering content + recording tool events
      // We track content and tools separately to interleave them in the message flow.
      final contentBuffer = StringBuffer();
      final pendingToolEvents = <Map<String, dynamic>>[];
      String lastPushedContent = '';

      await for (final chunk in ChatApiService.sendMessageStream(
        config: config,
        modelId: modelId,
        messages: apiMessages,
        thinkingBudget: assistant.thinkingBudget,
        temperature: assistant.temperature,
        topP: assistant.topP,
        maxTokens: assistant.maxTokens,
        tools: toolDefs.isNotEmpty ? toolDefs : null,
        onToolCall: onToolCall,
        stream: assistant.streamOutput,
        requestId: requestId,
      )) {
        if (chunk.content.isNotEmpty) {
          contentBuffer.write(chunk.content);
        }

        if (chunk.toolCalls != null) {
          for (final tc in chunk.toolCalls!) {
            // Before adding new tool call, flush any accumulated content as a message
            if (contentBuffer.toString() != lastPushedContent) {
              messages.add({
                'role': 'assistant',
                'content': contentBuffer.toString(),
                'type': 'assistant_streaming',
                'toolEvents': const [],
              });
              lastPushedContent = contentBuffer.toString();
            }

            pendingToolEvents.add({
              'type': 'tool_call',
              'name': tc.name,
              'arguments': tc.arguments,
            });
          }
        }

        if (chunk.toolResults != null) {
          for (final tr in chunk.toolResults!) {
            pendingToolEvents.add({
              'type': 'tool_result',
              'name': tr.name,
              'content': tr.content,
            });
          }

          // After receiving tool results, push all pending tool events as one message
          if (pendingToolEvents.isNotEmpty) {
            messages.add({
              'role': 'assistant',
              'content': '',
              'type': 'assistant_streaming',
              'toolEvents': List<Map<String, dynamic>>.of(pendingToolEvents),
            });
            pendingToolEvents.clear();
          }
        }

        // Real-time progress: push current state to parent UI
        pushProgress();

        if (chunk.isDone) break;
      }

      // Final message: any remaining content after tools
      final finalText = contentBuffer.toString().trim();
      if (finalText != lastPushedContent && finalText.isNotEmpty) {
        messages.add({
          'role': 'assistant',
          'content': finalText,
          'type': 'assistant',
          'toolEvents': const [],
        });
      }

      // If there are still pending tool events (no results received), push them
      if (pendingToolEvents.isNotEmpty) {
        messages.add({
          'role': 'assistant',
          'content': '',
          'type': 'assistant',
          'toolEvents': List<Map<String, dynamic>>.of(pendingToolEvents),
        });
      }

      final elapsedMs = DateTime.now().difference(startTime).inMilliseconds;
      pushProgress(streaming: false, elapsedMs: elapsedMs);

      return SubAgentRunResult(
        text: finalText,
        messages: messages,
        assistantName: assistant.name,
      );
    } catch (e) {
      final elapsedMs = DateTime.now().difference(startTime).inMilliseconds;
      pushProgress(streaming: false, elapsedMs: elapsedMs);
      return SubAgentRunResult(
        text: jsonEncode({
          'type': 'tool_error',
          'error': 'sub_agent_execution_error',
          'message': e.toString(),
        }),
        messages: messages,
        assistantName: assistant.name,
        error: e.toString(),
      );
    } finally {
      subAgentContext.registry.unregister(requestId);
    }
  }
}
