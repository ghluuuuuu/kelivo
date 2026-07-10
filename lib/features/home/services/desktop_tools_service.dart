import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

class DesktopToolNames {
  const DesktopToolNames._();

  static const String fileRead = 'desktop_file_read';
  static const String fileWrite = 'desktop_file_write';
  static const String fileEdit = 'desktop_file_edit';
  static const String glob = 'desktop_glob';
  static const String grep = 'desktop_grep';
  static const String bash = 'desktop_bash';
  static const String todoWrite = 'desktop_todo_write';

  static const Set<String> allNames = {
    fileRead,
    fileWrite,
    fileEdit,
    glob,
    grep,
    bash,
    todoWrite,
  };

  static const Set<String> fileToolNames = {
    fileRead,
    fileWrite,
    fileEdit,
    glob,
    grep,
  };
}

class DesktopToolsService {
  const DesktopToolsService._();

  // Session-level todo state: conversationId -> list of todo items
  static final Map<String, List<Map<String, dynamic>>> _todoState = {};

  static List<Map<String, dynamic>> buildToolDefinitions({
    required String? workingDirectory,
    required bool? allowShellExecution,
  }) {
    if (workingDirectory == null || workingDirectory.isEmpty) {
      return const <Map<String, dynamic>>[];
    }

    final tools = <Map<String, dynamic>>[];

    tools.add({
      'type': 'function',
      'function': {
        'name': DesktopToolNames.fileRead,
        'description':
            'Read a file from the local filesystem. Returns content with line numbers. '
            'Paths are resolved relative to the working directory. '
            'Use offset and limit for partial reads of large files.',
        'parameters': {
          'type': 'object',
          'properties': {
            'path': {
              'type': 'string',
              'description':
                  'Path to the file (relative to working directory or absolute within it)',
            },
            'offset': {
              'type': 'integer',
              'description': 'Starting line number (1-based). Default: 1',
            },
            'limit': {
              'type': 'integer',
              'description': 'Maximum number of lines to read. Default: 2000',
            },
          },
          'required': ['path'],
        },
      },
    });

    tools.add({
      'type': 'function',
      'function': {
        'name': DesktopToolNames.fileWrite,
        'description':
            'Write content to a file on the local filesystem. Overwrites existing files. '
            'Creates parent directories if needed. Paths are resolved relative to the working directory.',
        'parameters': {
          'type': 'object',
          'properties': {
            'path': {
              'type': 'string',
              'description':
                  'Path to the file (relative to working directory or absolute within it)',
            },
            'content': {
              'type': 'string',
              'description': 'The content to write to the file',
            },
          },
          'required': ['path', 'content'],
        },
      },
    });

    tools.add({
      'type': 'function',
      'function': {
        'name': DesktopToolNames.fileEdit,
        'description':
            'Perform exact string replacement in a file. The old_text must be unique in the file '
            'unless replace_all is true. Paths are resolved relative to the working directory.',
        'parameters': {
          'type': 'object',
          'properties': {
            'path': {
              'type': 'string',
              'description':
                  'Path to the file (relative to working directory or absolute within it)',
            },
            'old_text': {
              'type': 'string',
              'description':
                  'The text to replace (must match exactly, including whitespace)',
            },
            'new_text': {
              'type': 'string',
              'description': 'The replacement text',
            },
            'replace_all': {
              'type': 'boolean',
              'description': 'Replace all occurrences. Default: false',
            },
          },
          'required': ['path', 'old_text', 'new_text'],
        },
      },
    });

    tools.add({
      'type': 'function',
      'function': {
        'name': DesktopToolNames.glob,
        'description':
            'Find files matching a glob pattern (e.g. "**/*.dart", "src/**/*.ts"). '
            'Returns matching file paths sorted by modification time (newest first). '
            'Limited to 100 results.',
        'parameters': {
          'type': 'object',
          'properties': {
            'pattern': {
              'type': 'string',
              'description': 'Glob pattern to match files',
            },
          },
          'required': ['pattern'],
        },
      },
    });

    tools.add({
      'type': 'function',
      'function': {
        'name': DesktopToolNames.grep,
        'description':
            'Search file contents using a regular expression. Returns matching lines with file paths and line numbers. '
            'Use include to filter by file extension (e.g. "*.dart"). Limited to 500 matches.',
        'parameters': {
          'type': 'object',
          'properties': {
            'pattern': {
              'type': 'string',
              'description': 'Regular expression pattern to search for',
            },
            'include': {
              'type': 'string',
              'description':
                  'File extension filter (e.g. "*.dart", "*.py"). Default: all files',
            },
          },
          'required': ['pattern'],
        },
      },
    });

    if (allowShellExecution == true) {
      tools.add({
        'type': 'function',
        'function': {
          'name': DesktopToolNames.bash,
          'description':
              'Execute a shell command and return stdout, stderr, and exit code. '
              'The working directory is set to the conversation working directory. '
              'Default timeout is 120 seconds.',
          'parameters': {
            'type': 'object',
            'properties': {
              'command': {
                'type': 'string',
                'description': 'The shell command to execute',
              },
              'timeout': {
                'type': 'integer',
                'description': 'Timeout in seconds. Default: 120, max: 600',
              },
            },
            'required': ['command'],
          },
        },
      });
    }

    tools.add({
      'type': 'function',
      'function': {
        'name': DesktopToolNames.todoWrite,
        'description':
            'Update the todo list for the current session. Use this proactively to track progress on multi-step tasks. '
            'At most one task should be in_progress at a time. Mark tasks as completed only when fully done.',
        'parameters': {
          'type': 'object',
          'properties': {
            'todos': {
              'type': 'array',
              'items': {
                'type': 'object',
                'properties': {
                  'content': {
                    'type': 'string',
                    'description':
                        'Task description in imperative form (e.g. "Run tests")',
                  },
                  'status': {
                    'type': 'string',
                    'enum': ['pending', 'in_progress', 'completed'],
                    'description': 'Task status',
                  },
                  'active_form': {
                    'type': 'string',
                    'description':
                        'Present continuous form (e.g. "Running tests")',
                  },
                },
                'required': ['content', 'status'],
              },
              'description': 'The complete updated todo list',
            },
          },
          'required': ['todos'],
        },
      },
    });

    return tools;
  }

  static Future<String?> tryHandleToolCall(
    String name,
    Map<String, dynamic> args, {
    required String? workingDirectory,
    required bool? allowShellExecution,
    required String conversationId,
  }) async {
    if (!DesktopToolNames.allNames.contains(name)) return null;
    if (workingDirectory == null || workingDirectory.isEmpty) return null;

    switch (name) {
      case DesktopToolNames.fileRead:
        return _handleFileRead(args, workingDirectory);
      case DesktopToolNames.fileWrite:
        return _handleFileWrite(args, workingDirectory);
      case DesktopToolNames.fileEdit:
        return _handleFileEdit(args, workingDirectory);
      case DesktopToolNames.glob:
        return _handleGlob(args, workingDirectory);
      case DesktopToolNames.grep:
        return _handleGrep(args, workingDirectory);
      case DesktopToolNames.bash:
        if (allowShellExecution != true) {
          return jsonEncode({
            'error': 'shell_execution_not_allowed',
            'message': 'Shell execution is not enabled for this conversation.',
          });
        }
        return _handleBash(args, workingDirectory);
      case DesktopToolNames.todoWrite:
        return _handleTodoWrite(args, conversationId);
      default:
        return null;
    }
  }

  // ─── Path resolution & security ──────────────────────────────────────────

  static String _resolvePath(String input, String workingDir) {
    final resolved = p.isAbsolute(input) ? input : p.join(workingDir, input);
    final canonical = p.canonicalize(resolved);
    final canonicalRoot = p.canonicalize(workingDir);
    if (!p.isWithin(canonicalRoot, canonical)) {
      throw ArgumentError(
        'Path "$input" resolves outside the working directory.',
      );
    }
    return canonical;
  }

  // ─── File Read ───────────────────────────────────────────────────────────

  static const int _maxFileReadBytes = 10 * 1024 * 1024; // 10 MB
  static const int _defaultReadLimit = 2000;

  static Future<String> _handleFileRead(
    Map<String, dynamic> args,
    String workingDir,
  ) async {
    final inputPath = (args['path'] ?? '').toString().trim();
    if (inputPath.isEmpty) {
      return _error('invalid_path', 'The "path" parameter is required.');
    }

    final String filePath;
    try {
      filePath = _resolvePath(inputPath, workingDir);
    } on ArgumentError catch (e) {
      return _error('path_outside_working_dir', e.message);
    }

    final file = File(filePath);
    if (!await file.exists()) {
      return _error('file_not_found', 'File not found: $inputPath');
    }

    final stat = await file.stat();
    if (stat.size > _maxFileReadBytes) {
      return _error(
        'file_too_large',
        'File size (${stat.size} bytes) exceeds the 10MB limit.',
      );
    }

    final offset = (args['offset'] as num?)?.toInt() ?? 1;
    final limit = (args['limit'] as num?)?.toInt() ?? _defaultReadLimit;

    try {
      final lines = await file.readAsLines();
      final totalLines = lines.length;
      final start = (offset - 1).clamp(0, totalLines);
      final end = (start + limit).clamp(0, totalLines);

      final sb = StringBuffer();
      for (int i = start; i < end; i++) {
        sb.writeln('${i + 1}\t${lines[i]}');
      }
      return jsonEncode({
        'path': inputPath,
        'content': sb.toString(),
        'startLine': start + 1,
        'totalLines': totalLines,
        'linesRead': end - start,
      });
    } catch (e) {
      return _error('read_failed', e.toString());
    }
  }

  // ─── File Write ──────────────────────────────────────────────────────────

  static Future<String> _handleFileWrite(
    Map<String, dynamic> args,
    String workingDir,
  ) async {
    final inputPath = (args['path'] ?? '').toString().trim();
    final content = (args['content'] ?? '').toString();
    if (inputPath.isEmpty) {
      return _error('invalid_path', 'The "path" parameter is required.');
    }

    final String filePath;
    try {
      filePath = _resolvePath(inputPath, workingDir);
    } on ArgumentError catch (e) {
      return _error('path_outside_working_dir', e.message);
    }

    try {
      final file = File(filePath);
      final existed = await file.exists();
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
      return jsonEncode({
        'path': inputPath,
        'action': existed ? 'updated' : 'created',
        'message':
            'File ${existed ? "updated" : "created"} successfully: $inputPath',
      });
    } catch (e) {
      return _error('write_failed', e.toString());
    }
  }

  // ─── File Edit ───────────────────────────────────────────────────────────

  static Future<String> _handleFileEdit(
    Map<String, dynamic> args,
    String workingDir,
  ) async {
    final inputPath = (args['path'] ?? '').toString().trim();
    final oldText = (args['old_text'] ?? '').toString();
    final newText = (args['new_text'] ?? '').toString();
    final replaceAll = (args['replace_all'] as bool?) ?? false;

    if (inputPath.isEmpty) {
      return _error('invalid_path', 'The "path" parameter is required.');
    }
    if (oldText == newText) {
      return _error('no_change', 'old_text and new_text must differ.');
    }

    final String filePath;
    try {
      filePath = _resolvePath(inputPath, workingDir);
    } on ArgumentError catch (e) {
      return _error('path_outside_working_dir', e.message);
    }

    final file = File(filePath);
    if (!await file.exists()) {
      return _error('file_not_found', 'File not found: $inputPath');
    }

    try {
      final content = await file.readAsString();
      final count = _countOccurrences(content, oldText);

      if (count == 0) {
        return _error(
          'string_not_found',
          'The old_text was not found in the file. Ensure exact whitespace and character matching.',
        );
      }

      if (count > 1 && !replaceAll) {
        return _error(
          'multiple_matches',
          'Found $count occurrences of old_text. Use replace_all=true or provide more context to make it unique.',
        );
      }

      final newContent = replaceAll
          ? content.replaceAll(oldText, newText)
          : content.replaceFirst(oldText, newText);

      await file.writeAsString(newContent);

      return jsonEncode({
        'path': inputPath,
        'replacements': replaceAll ? count : 1,
        'message': 'File updated successfully: $inputPath',
      });
    } catch (e) {
      return _error('edit_failed', e.toString());
    }
  }

  static int _countOccurrences(String source, String pattern) {
    if (pattern.isEmpty) return 0;
    int count = 0;
    int idx = 0;
    while ((idx = source.indexOf(pattern, idx)) != -1) {
      count++;
      idx += pattern.length;
    }
    return count;
  }

  // ─── Glob ────────────────────────────────────────────────────────────────

  static const int _maxGlobResults = 100;

  static Future<String> _handleGlob(
    Map<String, dynamic> args,
    String workingDir,
  ) async {
    final pattern = (args['pattern'] ?? '').toString().trim();
    if (pattern.isEmpty) {
      return _error('invalid_pattern', 'The "pattern" parameter is required.');
    }

    final rootDir = Directory(workingDir);
    if (!await rootDir.exists()) {
      return _error('dir_not_found', 'Working directory does not exist.');
    }

    try {
      final matches = <_GlobMatch>[];
      final globPattern = _GlobPattern(pattern);

      await for (final entity in rootDir.list(recursive: true)) {
        if (entity is File) {
          final relative = p.relative(entity.path, from: workingDir);
          if (globPattern.matches(relative)) {
            final stat = await entity.stat();
            matches.add(_GlobMatch(relative, stat.modified));
          }
        }
        if (matches.length >= _maxGlobResults * 2) break;
      }

      matches.sort((a, b) => b.modified.compareTo(a.modified));
      final truncated = matches.length > _maxGlobResults;
      final filenames = matches
          .take(_maxGlobResults)
          .map((m) => m.path)
          .toList();

      return jsonEncode({
        'filenames': filenames,
        'count': filenames.length,
        'truncated': truncated,
      });
    } catch (e) {
      return _error('glob_failed', e.toString());
    }
  }

  // ─── Grep ────────────────────────────────────────────────────────────────

  static const int _maxGrepMatches = 500;
  static const int _maxGrepFiles = 2000;

  static Future<String> _handleGrep(
    Map<String, dynamic> args,
    String workingDir,
  ) async {
    final pattern = (args['pattern'] ?? '').toString();
    final include = (args['include'] ?? '').toString().trim();

    if (pattern.isEmpty) {
      return _error('invalid_pattern', 'The "pattern" parameter is required.');
    }

    RegExp regex;
    try {
      regex = RegExp(pattern);
    } on FormatException catch (e) {
      return _error('invalid_regex', e.message);
    }

    final rootDir = Directory(workingDir);
    if (!await rootDir.exists()) {
      return _error('dir_not_found', 'Working directory does not exist.');
    }

    try {
      final results = <Map<String, dynamic>>[];
      var filesSearched = 0;

      await for (final entity in rootDir.list(recursive: true)) {
        if (entity is! File) continue;
        if (filesSearched >= _maxGrepFiles) break;

        final filename = p.basename(entity.path);
        if (include.isNotEmpty && !_matchesIncludePattern(filename, include)) {
          continue;
        }

        filesSearched++;

        try {
          final lines = await entity.readAsLines();
          for (int i = 0; i < lines.length; i++) {
            if (regex.hasMatch(lines[i])) {
              results.add({
                'file': p.relative(entity.path, from: workingDir),
                'line': i + 1,
                'content': lines[i],
              });
              if (results.length >= _maxGrepMatches) {
                return jsonEncode({
                  'matches': results,
                  'count': results.length,
                  'truncated': true,
                  'filesSearched': filesSearched,
                });
              }
            }
          }
        } catch (_) {
          // Skip binary or unreadable files
        }
      }

      return jsonEncode({
        'matches': results,
        'count': results.length,
        'truncated': false,
        'filesSearched': filesSearched,
      });
    } catch (e) {
      return _error('grep_failed', e.toString());
    }
  }

  static bool _matchesIncludePattern(String filename, String include) {
    // Simple glob: "*.dart" -> ends with ".dart"
    if (include.startsWith('*.')) {
      return filename.endsWith(include.substring(1));
    }
    return filename == include;
  }

  // ─── Bash ────────────────────────────────────────────────────────────────

  static const int _defaultBashTimeout = 120;
  static const int _maxBashTimeout = 600;

  static Future<String> _handleBash(
    Map<String, dynamic> args,
    String workingDir,
  ) async {
    final command = (args['command'] ?? '').toString().trim();
    if (command.isEmpty) {
      return _error('empty_command', 'The "command" parameter is required.');
    }

    final timeoutSec =
        ((args['timeout'] as num?)?.toInt() ?? _defaultBashTimeout).clamp(
          1,
          _maxBashTimeout,
        );

    try {
      final isWindows = Platform.isWindows;
      final result = await Process.run(
        isWindows ? 'cmd.exe' : 'bash',
        isWindows ? ['/c', command] : ['-c', command],
        workingDirectory: workingDir,
        runInShell: false,
      ).timeout(Duration(seconds: timeoutSec));

      final stdoutStr = result.stdout.toString();
      final stderrStr = result.stderr.toString();
      final exitCode = result.exitCode;

      // Truncate very large output
      const maxOutput = 50000;
      String truncated(String s) {
        if (s.length <= maxOutput) return s;
        return '${s.substring(0, maxOutput)}\n... (output truncated)';
      }

      return jsonEncode({
        'stdout': truncated(stdoutStr),
        'stderr': truncated(stderrStr),
        'exitCode': exitCode,
        'success': exitCode == 0,
      });
    } on TimeoutException {
      return _error('timeout', 'Command timed out after ${timeoutSec}s.');
    } catch (e) {
      return _error('execution_failed', e.toString());
    }
  }

  // ─── Todo Write ──────────────────────────────────────────────────────────

  static String _handleTodoWrite(
    Map<String, dynamic> args,
    String conversationId,
  ) {
    final todosRaw = args['todos'];
    if (todosRaw is! List) {
      return _error('invalid_todos', 'The "todos" parameter must be an array.');
    }

    final todos = <Map<String, dynamic>>[];
    for (final item in todosRaw) {
      if (item is Map) {
        todos.add({
          'content': (item['content'] ?? '').toString(),
          'status': (item['status'] ?? 'pending').toString(),
          'active_form': (item['active_form'] ?? '').toString(),
        });
      }
    }

    final oldTodos =
        _todoState[conversationId] ?? const <Map<String, dynamic>>[];
    _todoState[conversationId] = todos;

    return jsonEncode({
      'oldTodos': oldTodos,
      'newTodos': todos,
      'message': 'Todo list updated successfully.',
    });
  }

  static List<Map<String, dynamic>>? getTodos(String conversationId) {
    return _todoState[conversationId];
  }

  // ─── Helpers ─────────────────────────────────────────────────────────────

  static String _error(String error, String message) {
    return jsonEncode({'error': error, 'message': message});
  }
}

class _GlobMatch {
  final String path;
  final DateTime modified;
  _GlobMatch(this.path, this.modified);
}

/// Minimal glob pattern matcher supporting **, *, and ?.
class _GlobPattern {
  _GlobPattern(this.pattern);

  final String pattern;

  bool matches(String path) {
    return _match(_tokenize(pattern), _tokenize(path));
  }

  List<String> _tokenize(String s) {
    // Split on '/' but keep track of directory structure
    return s.split('/').where((p) => p.isNotEmpty).toList();
  }

  bool _match(List<String> patternParts, List<String> pathParts) {
    int pi = 0, si = 0;

    while (pi < patternParts.length && si < pathParts.length) {
      if (patternParts[pi] == '**') {
        // ** matches zero or more path segments
        pi++;
        if (pi >= patternParts.length) {
          return true; // ** at end matches everything
        }
        while (si < pathParts.length) {
          if (_matchSegment(patternParts[pi], pathParts[si]) &&
              _match(patternParts.sublist(pi), pathParts.sublist(si))) {
            return true;
          }
          si++;
        }
        return false;
      }
      if (!_matchSegment(patternParts[pi], pathParts[si])) {
        return false;
      }
      pi++;
      si++;
    }

    // Consume trailing ** in pattern
    while (pi < patternParts.length && patternParts[pi] == '**') {
      pi++;
    }

    return pi == patternParts.length && si == pathParts.length;
  }

  bool _matchSegment(String pattern, String segment) {
    // Convert glob to regex: * -> [^/]*, ? -> [^/], escape others
    final sb = StringBuffer('^');
    for (int i = 0; i < pattern.length; i++) {
      final c = pattern[i];
      switch (c) {
        case '*':
          sb.write('[^]*');
        case '?':
          sb.write('[^]');
        case '.':
        case '(':
        case ')':
        case '+':
        case '|':
        case '^':
        case r'$':
        case '\\':
        case '{':
        case '}':
          sb.write('\\$c');
        default:
          sb.write(c);
      }
    }
    sb.write(r'$');
    return RegExp(sb.toString()).hasMatch(segment);
  }
}
