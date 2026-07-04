import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../../core/models/assistant.dart';
import '../../../core/models/token_usage.dart';
import '../../../core/providers/settings_provider.dart';
import '../../../core/services/api/chat_api_service.dart';
import '../../../core/services/sub_agent/sub_agent_context.dart';
import '../../../core/services/chat/prompt_transformer.dart';
import '../../../core/providers/user_provider.dart';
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

  /// Token usage of the sub-agent LLM run.
  final TokenUsage? usage;

  /// Execution duration in milliseconds.
  final int? elapsedMs;

  const SubAgentRunResult({
    required this.text,
    required this.messages,
    required this.assistantName,
    this.error,
    this.usage,
    this.elapsedMs,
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
    TokenUsage? usage;
    // Track usage per API round separately, then sum at the end.
    // Within a single round, merge (take max) handles streaming incremental updates.
    // Across rounds, we accumulate.
    final List<TokenUsage> roundUsages = [];
    TokenUsage? currentRoundUsage;

    bool isCancelled() => subAgentContext.registry.isCancelled(requestId);

    void pushProgress({bool streaming = true}) {
      if (toolCallId == null || toolCallId.isEmpty || isCancelled()) return;
      final elapsed = DateTime.now().difference(startTime).inMilliseconds;
      subAgentContext.onProgress?.call(toolCallId, {
        'subAgentName': assistant.name,
        'subAgentAvatar': assistant.avatar,
        'messages': List<Map<String, dynamic>>.of(messages),
        'streaming': streaming,
        'elapsedMs': elapsed,
        if (usage != null)
          'subAgentUsage': {
            'promptTokens': usage.promptTokens,
            'completionTokens': usage.completionTokens,
            'cachedTokens': usage.cachedTokens,
            'totalTokens': usage.totalTokens,
          },
      });
    }

    // Push initial state: task dispatched, waiting for sub-agent response
    pushProgress();

    try {
      // Build API messages: system + user (minimal, clean slate)
      // Resolve system prompt placeholders (e.g. {cur_date}, {cur_time})
      String systemContent;
      if (assistant.systemPrompt.isNotEmpty) {
        final vars = PromptTransformer.buildPlaceholders(
          context: contextProvider,
          assistant: assistant,
          modelId: modelId,
          modelName: modelId,
          userNickname: contextProvider.read<UserProvider>().name,
        );
        systemContent =
            PromptTransformer.replacePlaceholders(assistant.systemPrompt, vars);
      } else {
        systemContent =
            'You are a helpful sub-agent. Complete the delegated task concisely.';
      }
      final apiMessages = <Map<String, dynamic>>[
        {'role': 'system', 'content': systemContent},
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
      final contentBuffer = StringBuffer();
      final reasoningBuffer = StringBuffer();
      final pendingToolEvents = <Map<String, dynamic>>[];
      int? pendingToolEventsMsgIndex;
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
        if (isCancelled()) {
          break;
        }

        if (chunk.usage != null) {
          currentRoundUsage = (currentRoundUsage ?? const TokenUsage())
              .merge(chunk.usage!);
        }

        if ((chunk.reasoning ?? '').isNotEmpty) {
          reasoningBuffer.write(chunk.reasoning);
          // Push reasoning as a streaming message so UI shows it in real-time
          messages.add({
            'role': 'assistant',
            'content': '',
            'type': 'assistant_streaming',
            'reasoning': reasoningBuffer.toString(),
            'toolEvents': const [],
          });
        }

        if (chunk.content.isNotEmpty) {
          contentBuffer.write(chunk.content);
          lastPushedContent = _flushContentSnapshot(
            contentBuffer,
            messages,
            lastPushedContent,
          );
        }

        if (chunk.toolCalls != null) {
          // Start of a new tool round: save previous round's usage
          if (currentRoundUsage != null) {
            roundUsages.add(currentRoundUsage);
            currentRoundUsage = null;
          }
          // Update aggregated usage for progress display
          usage = _aggregateUsage(roundUsages, currentRoundUsage);
          // Clear previous round's events
          pendingToolEvents.clear();
          pendingToolEventsMsgIndex = null;
          // Flush accumulated content before tool calls
          lastPushedContent = _flushContentSnapshot(
            contentBuffer,
            messages,
            lastPushedContent,
          );
          // Add tool_call events with IDs
          for (final tc in chunk.toolCalls!) {
            pendingToolEvents.add({
              'type': 'tool_call',
              'id': tc.id,
              'name': tc.name,
              'arguments': tc.arguments,
            });
          }
          // Push immediately so UI shows loading state
          messages.add({
            'role': 'assistant',
            'content': '',
            'type': 'assistant_streaming',
            'toolEvents': List<Map<String, dynamic>>.of(pendingToolEvents),
          });
          pendingToolEventsMsgIndex = messages.length - 1;
        }

        if (chunk.toolResults != null) {
          // Some providers (e.g. Claude with parallel tool execution) only
          // yield toolResults without a preceding toolCalls chunk. In that
          // case we need to: (1) flush accumulated content, (2) synthesize
          // tool_call events from ToolResultInfo, (3) ensure a message exists.
          final hasExistingCall = pendingToolEvents.any(
            (e) => (e['type'] ?? '') == 'tool_call',
          );
          if (!hasExistingCall) {
            // No tool_call events — this is a provider that only yields results.
            // Flush accumulated content as a text message before tool events.
            lastPushedContent = _flushContentSnapshot(
              contentBuffer,
              messages,
              lastPushedContent,
            );
            // Synthesize tool_call events with correct arguments
            for (final tr in chunk.toolResults!) {
              pendingToolEvents.add({
                'type': 'tool_call',
                'id': tr.id,
                'name': tr.name,
                'arguments': tr.arguments,
              });
            }
          } else {
            // Backfill arguments into existing tool_call events with empty args
            for (final tr in chunk.toolResults!) {
              for (final ev in pendingToolEvents) {
                if ((ev['type'] ?? '') == 'tool_call' &&
                    (ev['id'] ?? '') == tr.id &&
                    (ev['arguments'] as Map?)?.isEmpty == true) {
                  ev['arguments'] = tr.arguments;
                }
              }
            }
          }
          // Add tool_result events with IDs
          for (final tr in chunk.toolResults!) {
            pendingToolEvents.add({
              'type': 'tool_result',
              'id': tr.id,
              'name': tr.name,
              'content': tr.content,
              if (tr.durationMs != null) 'durationMs': tr.durationMs,
            });
          }
          // Ensure tool events appear in messages
          if (pendingToolEventsMsgIndex == null) {
            messages.add({
              'role': 'assistant',
              'content': '',
              'type': 'assistant_streaming',
              'toolEvents': List<Map<String, dynamic>>.of(pendingToolEvents),
            });
            pendingToolEventsMsgIndex = messages.length - 1;
          } else {
            messages[pendingToolEventsMsgIndex] = {
              'role': 'assistant',
              'content': '',
              'type': 'assistant_streaming',
              'toolEvents': List<Map<String, dynamic>>.of(pendingToolEvents),
            };
          }
        }

        // Real-time progress: push current state to parent UI
        pushProgress();

        if (chunk.isDone) break;
      }

      // Finalize usage: add last round if any
      if (currentRoundUsage != null) {
        roundUsages.add(currentRoundUsage);
        currentRoundUsage = null;
      }
      usage = _aggregateUsage(roundUsages, null);

      if (isCancelled()) {
        final elapsedMs = DateTime.now().difference(startTime).inMilliseconds;
        return SubAgentRunResult(
          text: '',
          messages: messages,
          assistantName: assistant.name,
          error: 'cancelled',
          usage: usage,
          elapsedMs: elapsedMs,
        );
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

      final elapsedMs = DateTime.now().difference(startTime).inMilliseconds;
      pushProgress(streaming: false);

      return SubAgentRunResult(
        text: finalText,
        messages: messages,
        assistantName: assistant.name,
        usage: usage,
        elapsedMs: elapsedMs,
      );
    } catch (e) {
      final elapsedMs = DateTime.now().difference(startTime).inMilliseconds;
      pushProgress(streaming: false);
      return SubAgentRunResult(
        text: jsonEncode({
          'type': 'tool_error',
          'error': 'sub_agent_execution_error',
          'message': e.toString(),
        }),
        messages: messages,
        assistantName: assistant.name,
        error: e.toString(),
        usage: usage,
        elapsedMs: elapsedMs,
      );
    } finally {
      subAgentContext.registry.unregister(requestId);
    }
  }

  /// Sum all round usages plus the current (in-progress) round.
  TokenUsage? _aggregateUsage(
    List<TokenUsage> rounds,
    TokenUsage? current,
  ) {
    if (rounds.isEmpty && current == null) return null;
    int prompt = 0, completion = 0, cached = 0, total = 0;
    for (final u in rounds) {
      prompt += u.promptTokens;
      completion += u.completionTokens;
      cached += u.cachedTokens;
      total += u.totalTokens;
    }
    if (current != null) {
      prompt += current.promptTokens;
      completion += current.completionTokens;
      cached += current.cachedTokens;
      total += current.totalTokens;
    }
    final sum = prompt + completion;
    return TokenUsage(
      promptTokens: prompt,
      completionTokens: completion,
      cachedTokens: cached,
      totalTokens: sum > 0 ? sum : total,
    );
  }

  /// Flush the current content buffer into the [messages] snapshot.
  ///
  /// Updates the last assistant streaming text entry when it is still "clean"
  /// (no tool events or reasoning attached); otherwise appends a new entry.
  /// Returns the new value for [lastPushedContent] so callers can keep it in
  /// sync.
  static String _flushContentSnapshot(
    StringBuffer contentBuffer,
    List<Map<String, dynamic>> messages,
    String lastPushedContent,
  ) {
    final currentContent = contentBuffer.toString();
    if (currentContent == lastPushedContent) return lastPushedContent;

    final last = messages.isNotEmpty ? messages.last : null;
    final canUpdateLast = last != null &&
        last['role'] == 'assistant' &&
        last['type'] == 'assistant_streaming' &&
        ((last['toolEvents'] as List?)?.isEmpty ?? true) &&
        ((last['reasoning'] as String?)?.isEmpty ?? true);

    if (canUpdateLast) {
      last['content'] = currentContent;
    } else {
      messages.add({
        'role': 'assistant',
        'content': currentContent,
        'type': 'assistant_streaming',
        'toolEvents': const [],
      });
    }
    return currentContent;
  }
}
