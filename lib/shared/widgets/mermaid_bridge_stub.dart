import 'dart:math';
import 'dart:io';
import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_windows/webview_windows.dart' as winweb;
import 'mermaid_cache.dart';
import 'package:path_provider/path_provider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_gallery_saver_plus/image_gallery_saver_plus.dart';

final RegExp _erRelationshipLinePattern = RegExp(
  r'^(\s*)("[^"\r\n]+"|\S+?)(\s*)((?:\|\||\|o|o\||o\{|\}o|\|\{|\}\|)(?:--|\.\.)(?:\|\||\|o|o\||o\{|\}o|\|\{|\}\|))(\s*)("[^"\r\n]+"|\S+)(\s*:\s*.*)$',
);
final RegExp _erEntityDeclarationPattern = RegExp(
  r'^(\s*)("[^"\r\n]+"|[^\s\{\[]+)(\s*(?:\[\s*"[^"\r\n]*"\s*\])?\s*)(\{)?(\s*)$',
);
final RegExp _erAttributeLinePattern = RegExp(r'^(\s*)(\S+)(\s+)(\S+)(.*)$');
final RegExp _erAttributeWordPattern = RegExp(
  r'^[*A-Za-z_][A-Za-z0-9\-_\[\]\(\)]*$',
);
final RegExp _erAttributeCommentPattern = RegExp(
  r'^(.*?)(\s*)"([^"\r\n]*)"\s*$',
);

String _normalizeErDiagramCode(String code) {
  final lines = code.split('\n');
  var isErDiagram = false;
  var inAttributeBlock = false;
  var attributeIndex = 0;

  for (var i = 0; i < lines.length; i++) {
    final hasCarriageReturn = lines[i].endsWith('\r');
    final line = hasCarriageReturn
        ? lines[i].substring(0, lines[i].length - 1)
        : lines[i];
    final trimmed = line.trimLeft();

    if (!isErDiagram) {
      if (RegExp(r'^erDiagram\b', caseSensitive: false).hasMatch(trimmed)) {
        isErDiagram = true;
      }
      continue;
    }
    if (inAttributeBlock) {
      if (trimmed.trim() == '}') {
        inAttributeBlock = false;
        continue;
      }
      if (trimmed.trim().isEmpty || trimmed.startsWith('%%')) continue;

      attributeIndex++;
      final normalized = _normalizeErAttributeLine(line, attributeIndex);
      if (normalized != null) {
        lines[i] = hasCarriageReturn ? '$normalized\r' : normalized;
      }
      continue;
    }
    if (trimmed.isEmpty ||
        trimmed.startsWith('%%') ||
        RegExp(
          r'^(?:title|accTitle|accDescr)\b',
          caseSensitive: false,
        ).hasMatch(trimmed)) {
      continue;
    }

    String? normalized;
    final relationship = _erRelationshipLinePattern.firstMatch(line);
    if (relationship != null) {
      normalized =
          '${relationship[1]}${_quoteErEntityName(relationship[2]!)}'
          '${relationship[3]}${relationship[4]}${relationship[5]}'
          '${_quoteErEntityName(relationship[6]!)}${relationship[7]}';
    } else {
      final declaration = _erEntityDeclarationPattern.firstMatch(line);
      if (declaration != null) {
        normalized =
            '${declaration[1]}${_quoteErEntityName(declaration[2]!)}'
            '${declaration[3]}${declaration[4] ?? ''}${declaration[5]}';
        inAttributeBlock = declaration[4] != null;
        if (inAttributeBlock) attributeIndex = 0;
      }
    }
    if (normalized != null) {
      lines[i] = hasCarriageReturn ? '$normalized\r' : normalized;
    }
  }
  return lines.join('\n');
}

String? _normalizeErAttributeLine(String line, int index) {
  final attribute = _erAttributeLinePattern.firstMatch(line);
  if (attribute == null) return null;

  final type = attribute[2]!;
  final name = attribute[4]!;
  final hasValidType = _erAttributeWordPattern.hasMatch(type);
  final hasValidName = _erAttributeWordPattern.hasMatch(name);
  if (hasValidType && hasValidName) return null;

  final originalTokens = <String>[
    if (!hasValidType) type,
    if (!hasValidName) name,
  ].map(_sanitizeErAttributeComment).toList();
  final normalizedType = hasValidType ? type : 'type_$index';
  final normalizedName = hasValidName ? name : 'field_$index';
  final remainder = _appendErAttributeComment(
    attribute[5]!,
    originalTokens.join(' '),
  );
  return '${attribute[1]}$normalizedType${attribute[3]}'
      '$normalizedName$remainder';
}

String _appendErAttributeComment(String remainder, String originalTokens) {
  final existingComment = _erAttributeCommentPattern.firstMatch(remainder);
  if (existingComment == null) return '$remainder "$originalTokens"';

  final comment = existingComment[3]!.isEmpty
      ? originalTokens
      : '$originalTokens | ${existingComment[3]}';
  return '${existingComment[1]}${existingComment[2]}"$comment"';
}

String _sanitizeErAttributeComment(String value) {
  return value.replaceAll('"', "'");
}

String _quoteErEntityName(String name) {
  if (name.startsWith('"') && name.endsWith('"')) return name;
  if (!name.runes.any((rune) => rune > 0x7f)) return name;
  if (name.contains('%') || name.contains(r'\')) return name;
  return '"$name"';
}

class MermaidViewHandle {
  final Widget widget;
  final Future<bool> Function() exportPng;
  final Future<Uint8List?> Function()? exportPngBytes;
  MermaidViewHandle({
    required this.widget,
    required this.exportPng,
    this.exportPngBytes,
  });
}

class _MermaidInlineWindowsView extends StatefulWidget {
  final String code;
  final bool dark;
  final Map<String, String>? themeVars;
  const _MermaidInlineWindowsView({
    super.key,
    required this.code,
    required this.dark,
    this.themeVars,
  });

  @override
  State<_MermaidInlineWindowsView> createState() =>
      _MermaidInlineWindowsViewState();
}

class _MermaidInlineWindowsViewState extends State<_MermaidInlineWindowsView> {
  late final winweb.WebviewController _controller;
  late final Future<void> _initialization;
  StreamSubscription? _msgSub;
  double _height = 200;
  String? _lastThemeVarsSig;
  String? _tempFilePath;
  Completer<bool> _documentReady = Completer<bool>();
  Completer<String?>? _exportCompleter;
  Future<Uint8List?>? _exportInFlight;
  String? _exportFailureReason;
  Timer? _heightDebounce;
  int _documentGeneration = 0;
  bool _controllerReady = false;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    try {
      final cached = MermaidHeightCache.get(widget.code);
      if (cached != null) _height = cached;
    } catch (_) {}
    _controller = winweb.WebviewController();
    _initialization = _init();
  }

  Future<void> _init() async {
    try {
      await _controller.initialize();
      if (_disposed) return;
      _controllerReady = true;
      try {
        await _controller.setBackgroundColor(const Color(0x00000000));
      } catch (_) {}
      if (_disposed) return;
      _msgSub = _controller.webMessage.listen((event) {
        String text;
        try {
          final dynamic e = event;
          if (e is String) {
            text = e;
          } else {
            text = (e.content?.toString() ?? e.toString());
          }
        } catch (_) {
          text = event.toString();
        }
        _handleWebMessage(text);
      });
      unawaited(_loadHtml());
    } catch (error, stackTrace) {
      if (!_disposed) {
        debugPrint(
          'Windows Mermaid WebView initialization failed: '
          '$error\n$stackTrace',
        );
      }
    }
  }

  void _handleWebMessage(String message) {
    try {
      final map = json.decode(message) as Map<String, dynamic>;
      final type = map['type'] as String?;
      final generation = (map['generation'] as num?)?.toInt();
      if (generation != _documentGeneration) return;

      if (type == 'ready') {
        if (!_documentReady.isCompleted) _documentReady.complete(true);
        return;
      }
      if (type == 'height') {
        final v = (map['value'] as num?)?.toDouble();
        if (v != null && mounted) {
          _heightDebounce?.cancel();
          _heightDebounce = Timer(const Duration(milliseconds: 60), () {
            if (!mounted) return;
            setState(() {
              _height = max(120, v + 16);
            });
            try {
              MermaidHeightCache.put(widget.code, _height);
            } catch (_) {}
          });
        }
      } else if (type == 'export') {
        final b64 = map['data'] as String?;
        _exportFailureReason = map['error'] as String?;
        if (_exportCompleter != null && !(_exportCompleter!.isCompleted)) {
          _exportCompleter!.complete(b64?.isNotEmpty == true ? b64 : null);
        }
      }
    } catch (_) {}
  }

  @override
  void didUpdateWidget(covariant _MermaidInlineWindowsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final themeSig = _themeVarsSignature(widget.themeVars);
    final themeChanged = _lastThemeVarsSig != themeSig;
    if (oldWidget.code != widget.code ||
        oldWidget.dark != widget.dark ||
        themeChanged) {
      unawaited(_reloadHtml());
    } else {
      unawaited(_postHeight());
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeInOutCubic,
      width: double.infinity,
      height: _height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: winweb.Webview(_controller),
      ),
    );
  }

  Future<void> _loadHtml() async {
    if (_disposed || !_controllerReady) return;
    final generation = ++_documentGeneration;
    final previousReady = _documentReady;
    if (!previousReady.isCompleted) previousReady.complete(false);
    final documentReady = Completer<bool>();
    _documentReady = documentReady;
    String? nextTempFilePath;
    try {
      final mermaidJs = await rootBundle.loadString('assets/mermaid.min.js');
      if (_disposed) return;
      final html = _buildWindowsHtml(
        widget.code,
        widget.dark,
        mermaidJs,
        widget.themeVars,
        generation,
      );
      final dir = await getTemporaryDirectory();
      final file = File(
        '${dir.path}/mermaid_${DateTime.now().millisecondsSinceEpoch}.html',
      );
      await file.writeAsString(html, flush: true);
      nextTempFilePath = file.path;
      if (_disposed) return;
      await _controller.loadUrl(Uri.file(file.path).toString());
      if (_disposed) return;
      final previousTempFilePath = _tempFilePath;
      _tempFilePath = nextTempFilePath;
      nextTempFilePath = null;
      _lastThemeVarsSig = _themeVarsSignature(widget.themeVars);
      _deleteTempFile(previousTempFilePath);
    } catch (error, stackTrace) {
      if (!documentReady.isCompleted) documentReady.complete(false);
      if (!_disposed) {
        debugPrint('Windows Mermaid HTML load failed: $error\n$stackTrace');
      }
    } finally {
      _deleteTempFile(nextTempFilePath);
    }
  }

  Future<void> _reloadHtml() async {
    try {
      await _initialization;
      if (_disposed || !_controllerReady) return;
      await _loadHtml();
    } catch (error, stackTrace) {
      if (!_disposed) {
        debugPrint('Windows Mermaid reload failed: $error\n$stackTrace');
      }
    }
  }

  Future<void> _postHeight() async {
    try {
      await _initialization;
      if (_disposed || !_controllerReady) return;
      await _controller.executeScript('postHeight();');
    } catch (error, stackTrace) {
      if (!_disposed) {
        debugPrint('Windows Mermaid height update failed: $error\n$stackTrace');
      }
    }
  }

  String _themeVarsSignature(Map<String, String>? vars) {
    if (vars == null || vars.isEmpty) return '';
    final entries = vars.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return entries.map((e) => '${e.key}=${e.value}').join('&');
  }

  Future<Uint8List?> exportPngBytes() {
    final pending = _exportInFlight;
    if (pending != null) return pending;

    late final Future<Uint8List?> operation;
    operation = _performPngExport().whenComplete(() {
      if (identical(_exportInFlight, operation)) {
        _exportInFlight = null;
      }
    });
    _exportInFlight = operation;
    return operation;
  }

  Future<Uint8List?> _performPngExport() async {
    Completer<String?>? completer;
    try {
      await _initialization;
      if (_disposed || !_controllerReady) return null;
      final documentReady = _documentReady;
      final ready = await documentReady.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () => false,
      );
      if (!ready || _disposed || !identical(documentReady, _documentReady)) {
        if (!_disposed) {
          debugPrint(
            '[Mermaid][Windows][${_debugLabel()}] PNG export failed: '
            'document_ready_timeout_or_replaced',
          );
        }
        return null;
      }

      completer = Completer<String?>();
      _exportCompleter = completer;
      _exportFailureReason = null;
      await _controller.executeScript('exportSvgToPng();');
      if (_disposed) return null;
      final b64 = await completer.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => null,
      );
      if (b64 == '__UNSUPPORTED__') {
        throw UnsupportedError(
          _exportFailureReason ?? 'Mermaid PNG export is unsupported',
        );
      }
      if (b64 == null || b64.isEmpty) {
        final failureReason =
            _exportFailureReason ?? 'png_callback_timeout_or_empty';
        if (!_disposed) {
          debugPrint(
            '[Mermaid][Windows][${_debugLabel()}] PNG export failed: '
            '$failureReason',
          );
        }
        if (failureReason.startsWith('mermaid_render_error')) {
          throw FormatException(failureReason);
        }
        return null;
      }
      return base64Decode(b64);
    } on UnsupportedError catch (error) {
      if (!_disposed) {
        debugPrint(
          '[Mermaid][Windows][${_debugLabel()}] PNG export unsupported: '
          '$error',
        );
      }
      rethrow;
    } on FormatException catch (error) {
      if (!_disposed) {
        debugPrint(
          '[Mermaid][Windows][${_debugLabel()}] Mermaid parse failed: '
          '${error.message}',
        );
      }
      rethrow;
    } catch (error, stackTrace) {
      if (!_disposed) {
        debugPrint(
          '[Mermaid][Windows][${_debugLabel()}] PNG export exception: '
          '$error\n$stackTrace',
        );
      }
      return null;
    } finally {
      if (identical(_exportCompleter, completer)) {
        _exportCompleter = null;
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    try {
      _heightDebounce?.cancel();
    } catch (_) {}
    _heightDebounce = null;
    if (!_documentReady.isCompleted) _documentReady.complete(false);
    final exportCompleter = _exportCompleter;
    if (exportCompleter != null && !exportCompleter.isCompleted) {
      exportCompleter.complete(null);
    }
    _exportCompleter = null;
    unawaited(_cancelMessageSubscription());
    _msgSub = null;
    unawaited(_disposeController());
    _deleteTempFile(_tempFilePath);
    _tempFilePath = null;
    super.dispose();
  }

  Future<void> _cancelMessageSubscription() async {
    try {
      await _msgSub?.cancel();
    } catch (_) {}
  }

  Future<void> _disposeController() async {
    try {
      await _controller.dispose();
    } catch (error, stackTrace) {
      debugPrint(
        'Windows Mermaid WebView disposal failed: $error\n$stackTrace',
      );
    }
  }

  void _deleteTempFile(String? path) {
    if (path == null) return;
    try {
      final file = File(path);
      if (file.existsSync()) file.deleteSync();
    } catch (_) {}
  }

  String _debugLabel() {
    final hash = widget.code.hashCode.toUnsigned(32).toRadixString(16);
    return 'codeHash=$hash chars=${widget.code.length} '
        'generation=$_documentGeneration';
  }

  String _buildWindowsHtml(
    String code,
    bool dark,
    String mermaidJs,
    Map<String, String>? themeVars,
    int generation,
  ) {
    final bg = dark ? '#212121' : '#f8f8f8';
    final fg = dark ? '#eaeaea' : '#222222';
    final escaped = _normalizeErDiagramCode(
      code,
    ).replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
    String themeVarsJson = '{}';
    if (themeVars != null && themeVars.isNotEmpty) {
      final entries = themeVars.entries
          .map((e) => '"${e.key}": "${e.value}"')
          .join(',');
      themeVarsJson = '{$entries}';
    }
    return '''
<!DOCTYPE html>
<html>
  <head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0, user-scalable=yes, maximum-scale=5.0">
    <title>Mermaid</title>
    <script>$mermaidJs</script>
    <style>
      html,body{margin:0;padding:0;background:$bg;color:$fg;}
      .wrap{padding:24px;box-sizing:border-box;}
      .mermaid{width:100%; text-align:center;}
    </style>
  </head>
  <body>
    <div class="wrap">
      <div class="mermaid">$escaped</div>
    </div>
    <script>
      let mermaidRunError = '';
      function postHeight(){
        try{
          const el = document.querySelector('.mermaid');
          const r = el.getBoundingClientRect();
          const scale = window.visualViewport ? window.visualViewport.scale : 1;
          const h = Math.ceil((r.height + 8) * scale);
          if (window.chrome && window.chrome.webview) {
            window.chrome.webview.postMessage(JSON.stringify({type:'height', value: h, generation:$generation}));
          }
        }catch(e){}
      }
      function postReady(){
        if (window.chrome && window.chrome.webview) {
          window.chrome.webview.postMessage(JSON.stringify({type:'ready', generation:$generation}));
        }
      }
      function formatMermaidError(error){
        try {
          if (!error) return 'unknown_error';
          const details = [];
          const add = function(value){
            if (value === undefined || value === null || value === '') return;
            const text = String(value);
            if (!details.includes(text)) details.push(text);
          };
          add(error.name);
          add(error.message);
          add(error.str);
          const hash = error.hash;
          if (hash) {
            if (hash.loc) {
              add('line=' + String(hash.loc.first_line || hash.loc.last_line || '?') +
                  ' column=' + String(hash.loc.first_column ?? hash.loc.last_column ?? '?'));
            }
            if (hash.token) add('token=' + String(hash.token));
            if (hash.text) add('text=' + String(hash.text));
            if (Array.isArray(hash.expected)) add('expected=' + hash.expected.join(', '));
          }
          if (details.length === 0) {
            try { add(JSON.stringify(error)); } catch (_) {}
          }
          if (details.length === 0) add(Object.prototype.toString.call(error));
          return details.join(' | ').replace(/\\s+/g, ' ').slice(0, 640);
        } catch (formatError) {
          return 'error_format_failed:' + String(formatError);
        }
      }
      function exportSvgToPng(){
        try{
          if (!hasCanvasPngSupport()) { sendExport('__UNSUPPORTED__', 'canvas_png_unsupported'); return; }
          const root = document.querySelector('.mermaid');
          const svg = root ? root.querySelector('svg') : null;
          if(!svg){ sendExport('', 'svg_missing'); return; }
          const renderError = getMermaidRenderError(root, svg);
          if (renderError) { sendExport('', renderError); return; }
          let w = 0, h = 0;
          try {
            if (svg.viewBox && svg.viewBox.baseVal && svg.viewBox.baseVal.width && svg.viewBox.baseVal.height) {
              w = Math.ceil(svg.viewBox.baseVal.width);
              h = Math.ceil(svg.viewBox.baseVal.height);
            } else if (svg.width && svg.height && svg.width.baseVal && svg.height.baseVal) {
              w = Math.ceil(svg.width.baseVal.value);
              h = Math.ceil(svg.height.baseVal.value);
            } else if (svg.getBBox) {
              const bb = svg.getBBox();
              w = Math.ceil(bb.width);
              h = Math.ceil(bb.height);
            }
          } catch(_) {}
          if (!w || !h) {
            const rect = svg.getBoundingClientRect();
            w = Math.ceil(rect.width);
            h = Math.ceil(rect.height);
          }
          const padding = 24;
          // WebView2 returns `data:,` instead of throwing when a canvas is
          // larger than the GPU texture/pixel limit. Keep exports within a
          // conservative budget and reduce the scale for very large graphs.
          const maxCanvasEdge = 8192;
          const maxCanvasPixels = 32 * 1024 * 1024;
          if (!Number.isFinite(w) || !Number.isFinite(h) || w <= 0 || h <= 0) {
            sendExport('', 'svg_dimensions_invalid');
            return;
          }
          const baseScale = Math.max(1, window.devicePixelRatio || 1);
          const paddedWidth = w + padding * 2;
          const paddedHeight = h + padding * 2;
          const edgeScale = Math.min(
            maxCanvasEdge / paddedWidth,
            maxCanvasEdge / paddedHeight,
          );
          const pixelScale = Math.sqrt(
            maxCanvasPixels / (paddedWidth * paddedHeight),
          );
          const scale = Math.min(baseScale, edgeScale, pixelScale);
          if (!Number.isFinite(scale) || scale <= 0) {
            sendExport('', 'svg_dimensions_too_large');
            return;
          }
          const canvas = document.createElement('canvas');
          canvas.width = Math.max(1, Math.floor(paddedWidth * scale));
          canvas.height = Math.max(1, Math.floor(paddedHeight * scale));
          const ctx = canvas.getContext('2d');
          const xml = new XMLSerializer().serializeToString(svg);
          const img = new Image();
          img.onload = function(){
            try {
              ctx.fillStyle = '$bg';
              ctx.fillRect(0, 0, canvas.width, canvas.height);
              ctx.drawImage(img, padding * scale, padding * scale, w * scale, h * scale);
              const data = canvas.toDataURL('image/png');
              const b64 = data.split(',')[1] || '';
              sendExport(b64, b64 ? '' : 'canvas_data_empty');
            } catch (e) {
              sendExport('__UNSUPPORTED__', 'canvas_draw_failed:' + String(e));
            }
          };
          img.onerror = function(){ sendExport('__UNSUPPORTED__', 'svg_image_load_failed'); };
          img.src = 'data:image/svg+xml;base64,' + btoa(unescape(encodeURIComponent(xml)));
        }catch(e){ sendExport('', 'export_exception:' + String(e)); }
      }
      function hasCanvasPngSupport(){
        try {
          const canvas = document.createElement('canvas');
          return !!canvas.getContext && !!canvas.getContext('2d') && typeof canvas.toDataURL === 'function';
        } catch (_) {
          return false;
        }
      }
      function getMermaidRenderError(root, svg){
        try {
          if (mermaidRunError) return 'mermaid_render_error:' + mermaidRunError;
          if (!root || !svg) return 'mermaid_render_error:svg_root_missing';
          const role = (svg.getAttribute('aria-roledescription') || '').toLowerCase();
          const hasErrorIcon = !!svg.querySelector('.error-icon');
          const errorTextElement = svg.querySelector('.error-text,.error-message');
          if (role === 'error' || (hasErrorIcon && errorTextElement)) {
            const detail = ((errorTextElement && errorTextElement.textContent) || root.textContent || 'unknown').trim().replace(/\\s+/g, ' ').slice(0, 320);
            return 'mermaid_render_error:' + detail;
          }
          return '';
        } catch (_) {
          return 'mermaid_render_error:error_detection_failed';
        }
      }
      function sendExport(b64, error){
        if (window.chrome && window.chrome.webview) {
          window.chrome.webview.postMessage(JSON.stringify({type:'export', data: b64, error: error || '', generation:$generation}));
        }
      }
      if (window.chrome && window.chrome.webview) {
        window.chrome.webview.addEventListener('message', (event) => {
          try {
            const data = JSON.parse(event.data || '{}');
            if (data.action === 'export') {
              exportSvgToPng();
            } else if (data.action === 'height') {
              postHeight();
            }
          } catch (_) {}
        });
      }
      mermaid.initialize({ startOnLoad:false, theme: '${dark ? 'dark' : 'default'}', securityLevel:'loose', fontFamily: 'inherit', themeVariables: $themeVarsJson });
      mermaid.run({ querySelector: '.mermaid' }).then(function(){ postHeight(); postReady(); }).catch(function(error){ mermaidRunError = formatMermaidError(error); postHeight(); postReady(); });
      window.addEventListener('resize', postHeight);
      document.addEventListener('DOMContentLoaded', postHeight);
      setTimeout(postHeight, 200);
    </script>
  </body>
</html>
''';
  }
}

/// Mobile/desktop (non-web) Mermaid renderer using webview_flutter.
/// Returns a handle with the widget and an export-to-PNG action.
MermaidViewHandle? createMermaidView(
  String code,
  bool dark, {
  Map<String, String>? themeVars,
  GlobalKey? viewKey,
}) {
  // Windows: use webview_windows with messaging for height + export.
  if (Platform.isWindows) {
    final usedKey = viewKey ?? GlobalKey<_MermaidInlineWindowsViewState>();
    final widget = _MermaidInlineWindowsView(
      key: usedKey,
      code: code,
      dark: dark,
      themeVars: themeVars,
    );
    Future<bool> doExport() async {
      try {
        final state = usedKey.currentState;
        if (state is _MermaidInlineWindowsViewState) {
          final bytes = await state.exportPngBytes();
          if (bytes == null || bytes.isEmpty) return false;
          final suggested =
              'mermaid_${DateTime.now().millisecondsSinceEpoch}.png';
          final savePath = await FilePicker.platform.saveFile(
            dialogTitle: 'Save PNG',
            fileName: suggested,
            type: FileType.custom,
            allowedExtensions: const ['png'],
          );
          if (savePath == null || savePath.isEmpty) return false; // cancelled
          await File(savePath).parent.create(recursive: true);
          await File(savePath).writeAsBytes(bytes);
          return true;
        }
      } catch (_) {}
      return false;
    }

    Future<Uint8List?> doExportBytes() async {
      try {
        final state = usedKey.currentState;
        if (state is _MermaidInlineWindowsViewState) {
          return await state.exportPngBytes();
        }
      } on UnsupportedError {
        rethrow;
      } on FormatException {
        rethrow;
      } catch (_) {}
      return null;
    }

    return MermaidViewHandle(
      widget: widget,
      exportPng: doExport,
      exportPngBytes: doExportBytes,
    );
  }

  // Linux: downgrade to plain code block (no WebView, no export)
  if (Platform.isLinux) {
    return null;
  }

  // Other platforms keep using webview_flutter (unchanged behavior).
  final usedKey = viewKey ?? GlobalKey<_MermaidInlineWebViewState>();
  final widget = _MermaidInlineWebView(
    key: usedKey,
    code: code,
    dark: dark,
    themeVars: themeVars,
  );
  Future<bool> doExport() async {
    try {
      final state = usedKey.currentState;
      if (state is _MermaidInlineWebViewState) {
        return await state.exportPng();
      }
    } catch (_) {}
    return false;
  }

  Future<Uint8List?> doExportBytes() async {
    try {
      final state = usedKey.currentState;
      if (state is _MermaidInlineWebViewState) {
        return await state.exportPngBytes();
      }
    } catch (_) {}
    return null;
  }

  return MermaidViewHandle(
    widget: widget,
    exportPng: doExport,
    exportPngBytes: doExportBytes,
  );
}

// (Linux-only view removed; Linux now falls back to code block via null handle.)

class _MermaidInlineWebView extends StatefulWidget {
  final String code;
  final bool dark;
  final Map<String, String>? themeVars;
  const _MermaidInlineWebView({
    super.key,
    required this.code,
    required this.dark,
    this.themeVars,
  });

  @override
  State<_MermaidInlineWebView> createState() => _MermaidInlineWebViewState();
}

class _MermaidInlineWebViewState extends State<_MermaidInlineWebView> {
  late final WebViewController _controller;
  double _height = 160;
  Completer<String?>? _exportCompleter;
  String? _lastThemeVarsSig;
  Timer? _heightDebounce;

  @override
  void initState() {
    super.initState();
    // Seed initial height from cache to reduce layout jumps
    try {
      final cached = MermaidHeightCache.get(widget.code);
      if (cached != null) _height = cached;
    } catch (_) {}
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        'HeightChannel',
        onMessageReceived: (JavaScriptMessage msg) {
          final v = double.tryParse(msg.message);
          if (v != null && mounted) {
            // Debounce rapid height updates to avoid jank
            _heightDebounce?.cancel();
            _heightDebounce = Timer(const Duration(milliseconds: 60), () {
              if (!mounted) return;
              setState(() {
                _height = max(120, v + 16);
              });
              try {
                MermaidHeightCache.put(widget.code, _height);
              } catch (_) {}
            });
          }
        },
      )
      ..addJavaScriptChannel(
        'ExportChannel',
        onMessageReceived: (JavaScriptMessage msg) {
          if (_exportCompleter != null && !(_exportCompleter!.isCompleted)) {
            final b64 = msg.message;
            _exportCompleter!.complete(b64.isEmpty ? null : b64);
          }
        },
      );
    _loadHtml();
  }

  @override
  void didUpdateWidget(covariant _MermaidInlineWebView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final themeSig = _themeVarsSignature(widget.themeVars);
    final themeChanged = _lastThemeVarsSig != themeSig;
    final codeChanged = oldWidget.code != widget.code;
    final darkChanged = oldWidget.dark != widget.dark;
    if (codeChanged || darkChanged || themeChanged) {
      _loadHtml();
    } else {
      // No content change; still re-measure to keep height in sync after rebuilds
      _safePostHeight();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeInOutCubic,
      width: double.infinity,
      height: _height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: WebViewWidget(controller: _controller),
      ),
    );
  }

  Future<void> _loadHtml() async {
    // Load mermaid script from assets and inline it to avoid external requests.
    final mermaidJs = await rootBundle.loadString('assets/mermaid.min.js');
    final html = _buildHtml(
      widget.code,
      widget.dark,
      mermaidJs,
      widget.themeVars,
    );
    await _controller.loadHtmlString(html);
    // Store latest theme signature for change detection
    _lastThemeVarsSig = _themeVarsSignature(widget.themeVars);
  }

  String _buildHtml(
    String code,
    bool dark,
    String mermaidJs,
    Map<String, String>? themeVars,
  ) {
    final bg = dark ? '#212121' : '#f8f8f8';
    final fg = dark ? '#eaeaea' : '#222222';
    final escaped = code
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
    // Build themeVariables JSON
    String themeVarsJson = '{}';
    if (themeVars != null && themeVars.isNotEmpty) {
      final entries = themeVars.entries
          .map((e) => '"${e.key}": "${e.value}"')
          .join(',');
      themeVarsJson = '{$entries}';
    }
    return '''
<!DOCTYPE html>
<html>
  <head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0, user-scalable=yes, maximum-scale=5.0">
    <title>Mermaid</title>
    <script>$mermaidJs</script>
    <style>
      html,body{margin:0;padding:0;background:$bg;color:$fg;}
      .wrap{padding:24px;box-sizing:border-box;}
      .mermaid{width:100%; text-align:center;}
    </style>
  </head>
  <body>
    <div class="wrap">
      <div class="mermaid">$escaped</div>
    </div>
    <script>
      function postHeight(){
        try{
          const el = document.querySelector('.mermaid');
          const r = el.getBoundingClientRect();
          const scale = window.visualViewport ? window.visualViewport.scale : 1;
          const h = Math.ceil((r.height + 8) * scale);
          HeightChannel.postMessage(String(h));
        }catch(e){/*ignore*/}
      }
      window.exportSvgToPng = function(){
        try{
          if (!hasCanvasPngSupport()) { ExportChannel.postMessage('__UNSUPPORTED__'); return; }
          const root = document.querySelector('.mermaid');
          if (hasMermaidRenderError(root)) { ExportChannel.postMessage(''); return; }
          const svg = root ? root.querySelector('svg') : null;
          if(!svg){ ExportChannel.postMessage(''); return; }
          let w = 0, h = 0;
          try {
            if (svg.viewBox && svg.viewBox.baseVal && svg.viewBox.baseVal.width && svg.viewBox.baseVal.height) {
              w = Math.ceil(svg.viewBox.baseVal.width);
              h = Math.ceil(svg.viewBox.baseVal.height);
            } else if (svg.width && svg.height && svg.width.baseVal && svg.height.baseVal) {
              w = Math.ceil(svg.width.baseVal.value);
              h = Math.ceil(svg.height.baseVal.value);
            } else if (svg.getBBox) {
              const bb = svg.getBBox();
              w = Math.ceil(bb.width);
              h = Math.ceil(bb.height);
            }
          } catch(_) {}
          if (!w || !h) {
            const rect = svg.getBoundingClientRect();
            w = Math.ceil(rect.width);
            h = Math.ceil(rect.height);
          }
          const padding = 24;
          const scale = (window.devicePixelRatio || 1) * 2;
          const canvas = document.createElement('canvas');
          canvas.width = Math.max(1, Math.floor((w + padding * 2) * scale));
          canvas.height = Math.max(1, Math.floor((h + padding * 2) * scale));
          const ctx = canvas.getContext('2d');
          const xml = new XMLSerializer().serializeToString(svg);
          const img = new Image();
          img.onload = function(){
            try {
              ctx.fillStyle = '$bg';
              ctx.fillRect(0, 0, canvas.width, canvas.height);
              ctx.drawImage(img, padding * scale, padding * scale, w * scale, h * scale);
              const data = canvas.toDataURL('image/png');
              const b64 = data.split(',')[1] || '';
              ExportChannel.postMessage(b64);
            } catch (_) {
              ExportChannel.postMessage('__UNSUPPORTED__');
            }
          };
          img.onerror = function(){ ExportChannel.postMessage('__UNSUPPORTED__'); };
          img.src = 'data:image/svg+xml;base64,' + btoa(unescape(encodeURIComponent(xml)));
        }catch(e){
          ExportChannel.postMessage('');
        }
      };
      function hasCanvasPngSupport(){
        try {
          const canvas = document.createElement('canvas');
          return !!canvas.getContext && !!canvas.getContext('2d') && typeof canvas.toDataURL === 'function';
        } catch (_) {
          return false;
        }
      }
      function hasMermaidRenderError(root){
        try {
          if (!root) return true;
          if (root.querySelector('.error-icon,.error-text,.error-message')) return true;
          const text = (root.textContent || '').toLowerCase();
          return text.includes('syntax error') || text.includes('parse error');
        } catch (_) {
          return true;
        }
      }
      mermaid.initialize({ startOnLoad:false, theme: '${dark ? 'dark' : 'default'}', securityLevel:'loose', fontFamily: 'inherit', themeVariables: $themeVarsJson });
      mermaid.run({ querySelector: '.mermaid' }).then(postHeight).catch(postHeight);
      window.addEventListener('resize', postHeight);
      document.addEventListener('DOMContentLoaded', postHeight);
      setTimeout(postHeight, 200);
    </script>
  </body>
</html>
  ''';
  }

  void _safePostHeight() {
    try {
      _controller.runJavaScript('postHeight();');
    } catch (_) {}
  }

  String _themeVarsSignature(Map<String, String>? vars) {
    if (vars == null || vars.isEmpty) return '';
    final entries = vars.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return entries.map((e) => '${e.key}=${e.value}').join('&');
  }

  Future<bool> exportPng() async {
    try {
      _exportCompleter = Completer<String?>();
      await _controller.runJavaScript('exportSvgToPng();');
      final b64 = await _exportCompleter!.future.timeout(
        const Duration(seconds: 8),
      );
      if (b64 == null || b64.isEmpty) return false;
      final bytes = base64Decode(b64);
      // Desktop: Save As dialog (use existing file_picker, same as image viewer)
      if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
        final suggested =
            'mermaid_${DateTime.now().millisecondsSinceEpoch}.png';
        final savePath = await FilePicker.platform.saveFile(
          dialogTitle: 'Save PNG',
          fileName: suggested,
          type: FileType.custom,
          allowedExtensions: const ['png'],
        );
        if (savePath == null || savePath.isEmpty) return false; // cancelled
        await File(savePath).parent.create(recursive: true);
        await File(savePath).writeAsBytes(bytes);
        return true;
      }
      // Mobile: save directly to gallery
      final name = 'kelivo-mermaid-${DateTime.now().millisecondsSinceEpoch}';
      final result = await ImageGallerySaverPlus.saveImage(
        bytes,
        quality: 100,
        name: name,
      );
      if (result is Map) {
        final isSuccess =
            result['isSuccess'] == true || result['isSuccess'] == 1;
        final filePath = result['filePath'] ?? result['file_path'];
        return isSuccess || (filePath is String && filePath.isNotEmpty);
      }
      return false;
    } catch (_) {
      return false;
    } finally {
      _exportCompleter = null;
    }
  }

  @override
  void dispose() {
    try {
      _heightDebounce?.cancel();
    } catch (_) {}
    _heightDebounce = null;
    super.dispose();
  }

  Future<Uint8List?> exportPngBytes() async {
    try {
      _exportCompleter = Completer<String?>();
      await _controller.runJavaScript('exportSvgToPng();');
      final b64 = await _exportCompleter!.future.timeout(
        const Duration(seconds: 8),
      );
      if (b64 == '__UNSUPPORTED__') {
        throw UnsupportedError('Mermaid PNG export is unsupported');
      }
      if (b64 == null || b64.isEmpty) return null;
      final bytes = base64Decode(b64);
      return bytes;
    } on UnsupportedError {
      rethrow;
    } catch (_) {
      return null;
    } finally {
      _exportCompleter = null;
    }
  }
}
