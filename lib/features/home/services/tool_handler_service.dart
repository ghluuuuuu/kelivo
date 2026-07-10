import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';
import '../../../core/models/assistant.dart';
import '../../../core/providers/assistant_provider.dart';
import '../../../core/providers/mcp_provider.dart';
import '../../../core/providers/memory_provider.dart';
import '../../../core/providers/settings_provider.dart';
import '../../../core/providers/tts_provider.dart';
import '../../../core/services/api/chat_api_service.dart';
import '../../../core/services/mcp/mcp_tool_service.dart';
import '../../../core/services/search/search_tool_service.dart';
import '../../../core/services/sub_agent/sub_agent_context.dart';
import '../../../core/models/conversation.dart';
import '../../../utils/platform_utils.dart';
import 'sub_agent_runner.dart';
import 'ask_user_interaction_service.dart';
import 'desktop_tools_service.dart';
import 'interactive_tool_lock.dart';
import 'local_tools_service.dart';
import 'tool_approval_service.dart';

/// 工具调用处理服务
///
/// 处理各类工具调用：
/// - MCP 工具
/// - Memory 工具 (create/edit/delete)
/// - Search 工具
class ToolHandlerService {
  ToolHandlerService({required this.contextProvider});

  /// Build context (used for accessing providers)
  final BuildContext contextProvider;

  /// Lock for serializing interactive tool calls (ask_user, approval-gated
  /// MCP tools) when tools are executed in parallel by providers.
  final InteractiveToolLock interactiveToolLock = InteractiveToolLock();

  /// Side-channel for sub-agent metadata keyed by toolCallId. The sub-agent
  /// handler stores the conversation flow here before returning the text
  /// result to the LLM. [StreamController] pops the metadata when building
  /// [ToolUIPart] for UI rendering.
  static final Map<String, Map<String, dynamic>> _subAgentMetadata =
      <String, Map<String, dynamic>>{};

  /// Store sub-agent metadata for a tool call. Called by the sub-agent
  /// dispatch path before returning the text result.
  static void setSubAgentMetadata(
    String? toolCallId,
    Map<String, dynamic> meta,
  ) {
    if (toolCallId == null || toolCallId.isEmpty) return;
    _subAgentMetadata[toolCallId] = meta;
  }

  /// Pop sub-agent metadata for a tool call. Returns null if none.
  /// Called by [StreamController] when building ToolUIPart.
  static Map<String, dynamic>? popSubAgentMetadata(String? toolCallId) {
    if (toolCallId == null || toolCallId.isEmpty) return null;
    return _subAgentMetadata.remove(toolCallId);
  }

  // ============================================================================
  // Tool Schema Sanitization
  // ============================================================================

  /// Sanitize/translate JSON Schema to each provider's accepted subset.
  ///
  /// Different providers (Google, OpenAI, Claude) have different requirements
  /// for tool parameter schemas. This method normalizes schemas to work across
  /// all providers.
  static Map<String, dynamic> sanitizeToolParametersForProvider(
    Map<String, dynamic> schema,
    ProviderKind kind,
  ) {
    Map<String, dynamic> clone = _deepCloneMap(schema);
    clone = _sanitizeNode(clone, kind) as Map<String, dynamic>;
    return clone;
  }

  static dynamic _sanitizeNode(dynamic node, ProviderKind kind) {
    if (node is List) {
      return node.map((e) => _sanitizeNode(e, kind)).toList();
    }
    if (node is! Map) return node;

    final m = Map<String, dynamic>.from(node);
    // Remove $schema as it's not needed for tool definitions
    m.remove(r'$schema');

    // Convert 'const' to 'enum' for compatibility
    if (m.containsKey('const')) {
      final v = m['const'];
      if (v is String || v is num || v is bool) {
        m['enum'] = [v];
      }
      m.remove('const');
    }

    // Flatten anyOf/oneOf/allOf to first variant for simplicity
    for (final key in [
      'anyOf',
      'oneOf',
      'allOf',
      'any_of',
      'one_of',
      'all_of',
    ]) {
      if (m[key] is List && (m[key] as List).isNotEmpty) {
        final first = (m[key] as List).first;
        final flattened = _sanitizeNode(first, kind);
        m.remove(key);
        if (flattened is Map<String, dynamic>) {
          m
            ..remove('type')
            ..remove('properties')
            ..remove('items');
          m.addAll(flattened);
        }
      }
    }

    // Normalize type array to single type
    final t = m['type'];
    if (t is List && t.isNotEmpty) m['type'] = t.first.toString();

    // Normalize items array to single item
    final items = m['items'];
    if (items is List && items.isNotEmpty) m['items'] = items.first;
    if (m['items'] is Map) m['items'] = _sanitizeNode(m['items'], kind);

    // Recursively sanitize properties
    if (m['properties'] is Map) {
      final props = Map<String, dynamic>.from(m['properties']);
      final norm = <String, dynamic>{};
      props.forEach((k, v) {
        norm[k] = _sanitizeNode(v, kind);
      });
      m['properties'] = norm;
    }

    // Keep only allowed keys based on provider
    Set<String> allowed;
    switch (kind) {
      case ProviderKind.google:
        allowed = {
          'type',
          'description',
          'properties',
          'required',
          'items',
          'enum',
        };
        break;
      case ProviderKind.openai:
      case ProviderKind.claude:
        allowed = {
          'type',
          'description',
          'properties',
          'required',
          'items',
          'enum',
        };
        break;
    }
    m.removeWhere((k, v) => !allowed.contains(k));
    return m;
  }

  static Map<String, dynamic> _deepCloneMap(Map<String, dynamic> input) {
    return jsonDecode(jsonEncode(input)) as Map<String, dynamic>;
  }

  static String _toolError({
    required String error,
    required String message,
    required String tool,
    String? instruction,
  }) {
    return jsonEncode({
      'type': 'tool_error',
      'error': error,
      'message': message,
      'tool': tool,
      if (instruction != null) 'instruction': instruction,
    });
  }

  // ============================================================================
  // Tool Definitions Builder
  // ============================================================================

  /// Build tool definitions for API call.
  ///
  /// Returns a list of tool definitions including:
  /// - Search tool (if enabled and model supports tools)
  /// - Memory tools (if assistant has memory enabled)
  /// - MCP tools (from selected servers for the assistant)
  List<Map<String, dynamic>> buildToolDefinitions(
    SettingsProvider settings,
    Assistant? assistant,
    String providerKey,
    String modelId,
    bool hasBuiltInSearch, {
    required bool Function(String providerKey, String modelId) isToolModel,
    SubAgentContext? subAgentContext,
    Conversation? conversation,
  }) {
    final List<Map<String, dynamic>> toolDefs = <Map<String, dynamic>>[];
    final supportsTools = isToolModel(providerKey, modelId);

    // Search tool (skip when Gemini built-in search is active)
    if (assistant?.searchEnabled == true &&
        !hasBuiltInSearch &&
        supportsTools) {
      toolDefs.add(SearchToolService.getToolDefinition());
    }

    // Memory tools
    if (assistant?.enableMemory == true && supportsTools) {
      toolDefs.addAll(_buildMemoryToolDefinitions());
    }

    // Local tools
    toolDefs.addAll(
      LocalToolsService.buildToolDefinitions(
        assistant: assistant,
        supportsTools: supportsTools,
      ),
    );

    // Desktop tools (file ops, shell, todo)
    if (PlatformUtils.isDesktop && conversation != null) {
      final wd = conversation.workingDirectory;
      if (wd != null && wd.isNotEmpty) {
        toolDefs.addAll(
          DesktopToolsService.buildToolDefinitions(
            workingDirectory: wd,
            allowShellExecution: conversation.allowShellExecution,
          ),
        );
      }
    }

    // MCP tools
    final mcpTools = _buildMcpToolDefinitions(
      settings: settings,
      assistant: assistant,
      providerKey: providerKey,
      supportsTools: supportsTools,
    );
    toolDefs.addAll(mcpTools);

    // Sub-agent tools
    final subAgentToolDefs = _buildSubAgentToolDefinitions(
      assistant: assistant,
      supportsTools: supportsTools,
      subAgentContext: subAgentContext,
    );
    toolDefs.addAll(subAgentToolDefs);

    return toolDefs;
  }

  /// Build tool definitions for each selected sub-agent.
  /// Excludes sub-agents that would create a cycle (already in ancestor set).
  List<Map<String, dynamic>> _buildSubAgentToolDefinitions({
    required Assistant? assistant,
    required bool supportsTools,
    required SubAgentContext? subAgentContext,
  }) {
    if (!supportsTools || assistant == null) return [];
    if (assistant.subAgentIds.isEmpty) return [];

    final ap = contextProvider.read<AssistantProvider>();
    final result = <Map<String, dynamic>>[];

    for (final subId in assistant.subAgentIds) {
      // Cycle detection: skip sub-agents already in the ancestor chain
      if (subAgentContext != null && subAgentContext.wouldCycle(subId)) {
        continue;
      }

      final subAssistant = ap.getById(subId);
      if (subAssistant == null) continue;

      final toolName = subAgentToolName(subId);
      final promptExcerpt = _truncatePrompt(subAssistant.systemPrompt, 200);
      final description = StringBuffer()
        ..write('Delegate a task to assistant "')
        ..write(subAssistant.name)
        ..write(
          '". The sub-agent will process the task and return a text result. ',
        )
        ..write(
          'You can call MULTIPLE instances of this tool IN PARALLEL to handle ',
        )
        ..write('independent subtasks simultaneously for faster completion.');
      if (promptExcerpt.isNotEmpty) {
        description
          ..write(' Context: ')
          ..write(promptExcerpt);
      }

      result.add({
        'type': 'function',
        'function': {
          'name': toolName,
          'description': description.toString(),
          'parameters': {
            'type': 'object',
            'properties': {
              'task': {
                'type': 'string',
                'description':
                    'The task description to delegate to this sub-agent.',
              },
            },
            'required': ['task'],
          },
        },
      });
    }

    return result;
  }

  String _truncatePrompt(String s, int maxLen) {
    if (s.isEmpty) return '';
    final trimmed = s.trim();
    if (trimmed.length <= maxLen) return trimmed;
    return '${trimmed.substring(0, maxLen)}...';
  }

  /// Build memory tool definitions (create/edit/delete).
  List<Map<String, dynamic>> _buildMemoryToolDefinitions() {
    return [
      {
        'type': 'function',
        'function': {
          'name': 'create_memory',
          'description': 'create a memory record',
          'parameters': {
            'type': 'object',
            'properties': {
              'content': {
                'type': 'string',
                'description': 'The content of the memory record',
              },
            },
            'required': ['content'],
          },
        },
      },
      {
        'type': 'function',
        'function': {
          'name': 'edit_memory',
          'description': 'update a memory record',
          'parameters': {
            'type': 'object',
            'properties': {
              'id': {
                'type': 'integer',
                'description': 'The id of the memory record',
              },
              'content': {
                'type': 'string',
                'description': 'The content of the memory record',
              },
            },
            'required': ['id', 'content'],
          },
        },
      },
      {
        'type': 'function',
        'function': {
          'name': 'delete_memory',
          'description': 'delete a memory record',
          'parameters': {
            'type': 'object',
            'properties': {
              'id': {
                'type': 'integer',
                'description': 'The id of the memory record',
              },
            },
            'required': ['id'],
          },
        },
      },
    ];
  }

  /// Build MCP tool definitions from connected servers.
  List<Map<String, dynamic>> _buildMcpToolDefinitions({
    required SettingsProvider settings,
    required Assistant? assistant,
    required String providerKey,
    required bool supportsTools,
  }) {
    if (!supportsTools) return [];

    final mcp = contextProvider.read<McpProvider>();
    final toolSvc = contextProvider.read<McpToolService>();
    final tools = toolSvc.listAvailableToolsForAssistant(
      mcp,
      contextProvider.read<AssistantProvider>(),
      assistant?.id,
    );

    if (tools.isEmpty) return [];

    final providerCfg = settings.getProviderConfig(providerKey);
    final providerKind = ProviderConfig.classify(
      providerCfg.id,
      explicitType: providerCfg.providerType,
    );

    return tools.map((t) {
      Map<String, dynamic> baseSchema;
      if (t.schema != null && t.schema!.isNotEmpty) {
        baseSchema = Map<String, dynamic>.from(t.schema!);
      } else {
        final props = <String, dynamic>{
          for (final p in t.params) p.name: {'type': (p.type ?? 'string')},
        };
        final required = [
          for (final p in t.params.where((e) => e.required)) p.name,
        ];
        baseSchema = {
          'type': 'object',
          'properties': props,
          if (required.isNotEmpty) 'required': required,
        };
      }
      final sanitized = sanitizeToolParametersForProvider(
        baseSchema,
        providerKind,
      );
      return {
        'type': 'function',
        'function': {
          'name': t.name,
          if ((t.description ?? '').isNotEmpty) 'description': t.description,
          'parameters': sanitized,
        },
      };
    }).toList();
  }

  // ============================================================================
  // Tool Call Handler
  // ============================================================================

  /// Build tool call handler function.
  ///
  /// Returns a function that handles tool calls by name and arguments.
  /// Supports:
  /// - Search tool calls
  /// - Memory tool calls (create/edit/delete)
  /// - MCP tool calls
  ToolCallHandler? buildToolCallHandler(
    SettingsProvider settings,
    Assistant? assistant, {
    ToolApprovalService? approvalService,
    AskUserInteractionService? askUserService,
    SubAgentContext? subAgentContext,
    Conversation? conversation,
  }) {
    final mcp = contextProvider.read<McpProvider>();
    final toolSvc = contextProvider.read<McpToolService>();
    // Capture AssistantProvider reference before async gap to avoid
    // use_build_context_synchronously warning
    final assistantProvider = contextProvider.read<AssistantProvider>();

    // Build sub-agent tool name → assistant ID map at closure creation time
    final subAgentToolNameMap = <String, String>{};
    if (assistant != null && assistant.subAgentIds.isNotEmpty) {
      for (final subId in assistant.subAgentIds) {
        if (subAgentContext != null && subAgentContext.wouldCycle(subId)) {
          continue;
        }
        if (assistantProvider.getById(subId) == null) continue;
        subAgentToolNameMap[subAgentToolName(subId)] = subId;
      }
    }

    final allowedToolNames = <String>{
      if (assistant?.searchEnabled == true) SearchToolService.toolName,
      if (assistant?.enableMemory == true) ...const {
        'create_memory',
        'edit_memory',
        'delete_memory',
      },
      ...?assistant?.localToolIds,
      ...subAgentToolNameMap.keys,
      ...toolSvc
          .listAvailableToolsForAssistant(mcp, assistantProvider, assistant?.id)
          .map((t) => t.name),
      if (PlatformUtils.isDesktop &&
          conversation != null &&
          conversation.workingDirectory != null &&
          conversation.workingDirectory!.isNotEmpty)
        ...DesktopToolNames.allNames,
    };

    return (name, args, {toolCallId}) async {
      try {
        bool isCancelled() =>
            subAgentContext != null &&
            subAgentContext.registry.isCancelled(
              subAgentContext.parentRequestId,
            );

        if (isCancelled()) {
          return _toolError(
            error: 'cancelled',
            message: 'The parent assistant request was cancelled.',
            tool: name,
          );
        }

        if (!allowedToolNames.contains(name)) {
          return _toolError(
            error: 'tool_not_enabled',
            message:
                'The tool "$name" is not enabled or not available for the current assistant.',
            tool: name,
            instruction:
                'Choose one of the enabled tools exposed in this turn, or answer without this tool.',
          );
        }

        // Sub-agent tools — checked first so delegation takes priority
        if (subAgentToolNameMap.containsKey(name)) {
          final subAssistantId = subAgentToolNameMap[name]!;
          final subAssistant = assistantProvider.getById(subAssistantId);
          if (subAssistant == null) {
            return _toolError(
              error: 'sub_agent_not_found',
              message: 'The sub-agent assistant no longer exists.',
              tool: name,
            );
          }
          // Cycle detection
          if (subAgentContext != null &&
              subAgentContext.wouldCycle(subAssistantId)) {
            return _toolError(
              error: 'circular_delegation',
              message:
                  'Cannot delegate to "$subAssistantId" — it would create a circular delegation chain.',
              tool: name,
              instruction:
                  'Choose a different sub-agent or handle the task directly.',
            );
          }
          final task = (args['task'] ?? '').toString();
          final runner = SubAgentRunner(
            contextProvider: contextProvider,
            subAgentContext:
                subAgentContext?.descend(
                  assistant!.id,
                  'subagent_${DateTime.now().microsecondsSinceEpoch}',
                ) ??
                SubAgentContext(
                  ancestorAssistantIds: {assistant!.id},
                  registry: SubAgentCancellationRegistry(),
                  parentRequestId:
                      toolCallId ??
                      'subagent_${DateTime.now().microsecondsSinceEpoch}',
                ),
          );
          final result = await runner.run(
            assistant: subAssistant,
            task: task,
            toolCallId: toolCallId,
          );
          if (isCancelled()) {
            return _toolError(
              error: 'cancelled',
              message: 'The parent assistant request was cancelled.',
              tool: name,
            );
          }
          // Store metadata for UI rendering via side-channel
          setSubAgentMetadata(toolCallId, {
            'subAgentName': result.assistantName,
            'subAgentAvatar': subAssistant.avatar,
            'messages': result.messages,
            if (result.error != null) 'error': result.error,
            if (result.elapsedMs != null) 'elapsedMs': result.elapsedMs,
            if (result.usage != null)
              'subAgentUsage': {
                'promptTokens': result.usage!.promptTokens,
                'completionTokens': result.usage!.completionTokens,
                'cachedTokens': result.usage!.cachedTokens,
                'totalTokens': result.usage!.totalTokens,
              },
          });
          return result.text;
        }

        // Search tool
        if (name == SearchToolService.toolName &&
            assistant?.searchEnabled == true) {
          final q = (args['query'] ?? '').toString();
          return await SearchToolService.executeSearch(q, settings);
        }

        // Memory tools
        final memoryResult = await _handleMemoryToolCall(name, args, assistant);
        if (memoryResult != null) {
          return memoryResult;
        }

        // Local tools
        final localResult = await LocalToolsService.tryHandleToolCall(
          name,
          args,
          assistant,
          onSpeakText: (text) async {
            final tts = contextProvider.read<TtsProvider>();
            if (!tts.isAvailable) {
              throw StateError('Text-to-speech is unavailable.');
            }
            unawaited(
              tts.speak(text).catchError((Object error, StackTrace stack) {
                FlutterError.reportError(
                  FlutterErrorDetails(
                    exception: error,
                    stack: stack,
                    library: 'Kelivo local tools',
                    context: ErrorDescription('while playing text-to-speech'),
                  ),
                );
              }),
            );
          },
        );
        if (localResult != null) {
          return localResult;
        }

        // Desktop tools
        if (PlatformUtils.isDesktop && conversation != null) {
          final desktopResult = await DesktopToolsService.tryHandleToolCall(
            name,
            args,
            workingDirectory: conversation.workingDirectory,
            allowShellExecution: conversation.allowShellExecution,
            conversationId: conversation.id,
          );
          if (desktopResult != null) {
            return desktopResult;
          }
        }

        if (name == LocalToolNames.askUser &&
            assistant != null &&
            assistant.localToolIds.contains(LocalToolNames.askUser)) {
          if (askUserService == null) {
            return _toolError(
              error: 'ask_user_unavailable',
              message:
                  'User input is not available in the current context. '
                  'If you need user input, include the question in your response '
                  'so the parent agent or user can address it.',
              tool: name,
            );
          }
          try {
            final result = await interactiveToolLock.withLock(
              () => askUserService.requestAnswer(
                toolCallId: (toolCallId?.trim().isNotEmpty == true)
                    ? toolCallId!.trim()
                    : '${name}_${DateTime.now().microsecondsSinceEpoch}',
                arguments: args,
              ),
            );
            return result.toJsonString();
          } on AskUserInvalidRequestException catch (e) {
            return _toolError(
              error: 'invalid_ask_user_request',
              message: e.message,
              tool: name,
            );
          }
        }

        // Approval gate for MCP tools
        if (approvalService != null && mcp.toolNeedsApproval(name)) {
          // Generate a unique id for this tool call approval request
          final approvalId = '${name}_${DateTime.now().microsecondsSinceEpoch}';
          final result = await interactiveToolLock.withLock(
            () => approvalService.requestApproval(
              toolCallId: approvalId,
              toolName: name,
              arguments: args,
            ),
          );
          if (!result.approved) {
            return _toolError(
              error: 'approval_denied',
              message: result.denyReason ?? 'User denied the tool call',
              tool: name,
            );
          }
        }

        // MCP tools
        final text = await toolSvc.callToolTextForAssistant(
          mcp,
          assistantProvider,
          assistantId: assistant?.id,
          toolName: name,
          arguments: args,
        );
        return text;
      } catch (e) {
        // Catch unexpected exceptions and return error JSON to LLM
        // This prevents tool failures from terminating the chat flow
        return _toolError(
          error: 'execution_error',
          message: e.toString(),
          tool: name,
          instruction:
              'The tool execution failed unexpectedly. You may try again with different parameters or inform the user about the issue.',
        );
      }
    };
  }

  /// Handle memory tool calls (create/edit/delete).
  ///
  /// Returns null if the tool is not a memory tool or memory is not enabled.
  Future<String?> _handleMemoryToolCall(
    String name,
    Map<String, dynamic> args,
    Assistant? assistant,
  ) async {
    if (assistant?.enableMemory != true) return null;
    if (name != 'create_memory' &&
        name != 'edit_memory' &&
        name != 'delete_memory') {
      return null;
    }

    try {
      final mp = contextProvider.read<MemoryProvider>();

      if (name == 'create_memory') {
        final content = (args['content'] ?? '').toString();
        if (content.isEmpty) {
          return _toolError(
            error: 'invalid_memory_content',
            message: 'Memory content must not be empty.',
            tool: name,
          );
        }
        final m = await mp.add(assistantId: assistant!.id, content: content);
        return m.content;
      } else if (name == 'edit_memory') {
        final id = (args['id'] as num?)?.toInt() ?? -1;
        final content = (args['content'] ?? '').toString();
        if (id <= 0) {
          return _toolError(
            error: 'invalid_memory_id',
            message: 'Memory id must be a positive integer.',
            tool: name,
          );
        }
        if (content.isEmpty) {
          return _toolError(
            error: 'invalid_memory_content',
            message: 'Memory content must not be empty.',
            tool: name,
          );
        }
        final m = await mp.update(id: id, content: content);
        if (m == null) {
          return _toolError(
            error: 'memory_not_found',
            message: 'No memory record was found for id $id.',
            tool: name,
            instruction:
                'Use the available memory records shown in context, or create a new memory instead of editing a missing one.',
          );
        }
        return m.content;
      } else if (name == 'delete_memory') {
        final id = (args['id'] as num?)?.toInt() ?? -1;
        if (id <= 0) {
          return _toolError(
            error: 'invalid_memory_id',
            message: 'Memory id must be a positive integer.',
            tool: name,
          );
        }
        final ok = await mp.delete(id: id);
        if (!ok) {
          return _toolError(
            error: 'memory_not_found',
            message: 'No memory record was found for id $id.',
            tool: name,
            instruction:
                'Use the available memory records shown in context, or skip deleting a missing memory.',
          );
        }
        return 'deleted';
      }
    } catch (e) {
      return _toolError(
        error: 'memory_execution_error',
        message: e.toString(),
        tool: name,
        instruction:
            'The memory tool failed. Retry only after correcting the parameters, or inform the user about the issue.',
      );
    }

    return null;
  }
}
