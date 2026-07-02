import 'dart:async';

/// A simple mutex-like lock for serializing interactive tool calls
/// (ask_user, approval-gated MCP tools) when tools are executed in parallel.
///
/// Non-interactive tools (search, memory, local tools, sub-agent runs) do not
/// acquire this lock, enabling true parallelism. Only interactive tools that
/// would show modal UI are serialized through [withLock].
class InteractiveToolLock {
  Future<void>? _pending = Future<void>.value();

  /// Run [action] exclusively with respect to other [withLock] calls.
  Future<T> withLock<T>(Future<T> Function() action) async {
    final previous = _pending;
    final completer = Completer<void>();
    _pending = completer.future;
    try {
      await previous;
      return await action();
    } finally {
      completer.complete();
    }
  }
}
