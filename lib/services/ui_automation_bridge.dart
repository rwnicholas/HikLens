import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../state/hiklens_controller.dart';

/// Opt-in localhost-only UI inspection bridge used by automated Flatpak /
/// FlatPark UI tests.
///
/// Completely inert unless `HIKLENS_AUTOMATION_PORT` is explicitly set in the
/// environment. Never opens a socket during normal user execution.
class UiAutomationBridge {
  UiAutomationBridge._(this._controller, this._server);

  final HikLensController _controller;
  final HttpServer _server;
  final List<String> _errors = [];
  String? _lastToast;

  static UiAutomationBridge? _instance;

  static Future<UiAutomationBridge?> maybeStart(
    HikLensController controller,
  ) async {
    final raw = Platform.environment['HIKLENS_AUTOMATION_PORT']?.trim();
    if (raw == null || raw.isEmpty) return null;
    final port = int.tryParse(raw);
    if (port == null || port < 0 || port > 65535) return null;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    final bridge = UiAutomationBridge._(controller, server);
    bridge._attachHooks();
    unawaited(bridge._serve());
    _instance = bridge;
    debugPrint('UiAutomationBridge listening on 127.0.0.1:${server.port}');
    return bridge;
  }

  int get port => _server.port;

  void _attachHooks() {
    _controller.addListener(() {
      final toast = _controller.toastMessage;
      if (toast != null && toast.isNotEmpty) {
        _lastToast = toast;
      }
    });

    final prevFlutterError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      _recordError(details.exceptionAsString());
      prevFlutterError?.call(details);
    };

    final prevPlatformError = ui.PlatformDispatcher.instance.onError;
    ui.PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
      _recordError('PlatformError: $error');
      return prevPlatformError?.call(error, stack) ?? false;
    };
  }

  void _recordError(String message) {
    if (_errors.length < 100) {
      _errors.add(message);
    }
  }

  Future<void> _serve() async {
    await for (final req in _server) {
      try {
        await _handleRequest(req);
      } catch (err) {
        try {
          req.response
            ..statusCode = HttpStatus.internalServerError
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'error': '$err'}));
          await req.response.close();
        } catch (_) {}
      }
    }
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final path = req.uri.path;
    if (req.method == 'GET' && path == '/health') {
      await _writeJson(req.response, {'ok': true, 'port': _server.port});
      return;
    }
    if (req.method == 'GET' && path == '/state') {
      await _writeJson(req.response, _buildStateSnapshot());
      return;
    }
    if (req.method == 'GET' && path == '/widgets') {
      final onlyCurrentRoute = req.uri.queryParameters['all'] != '1';
      await _writeJson(
        req.response,
        _collectWidgets(onlyCurrentRoute: onlyCurrentRoute),
      );
      return;
    }
    if (req.method == 'POST' && path == '/clear_errors') {
      _errors.clear();
      _lastToast = null;
      await _writeJson(req.response, {'ok': true});
      return;
    }
    if (req.method == 'POST' && path == '/scroll_to') {
      final body = await utf8.decoder.bind(req).join();
      final query = body.isEmpty
          ? const <String, Object?>{}
          : (jsonDecode(body) as Map<String, Object?>);
      final found = await _scrollToWidget(
        text: query['text'] as String?,
        label: query['label'] as String?,
        tooltip: query['tooltip'] as String?,
      );
      await _writeJson(req.response, {'found': found});
      return;
    }
    req.response.statusCode = HttpStatus.notFound;
    await _writeJson(req.response, {'error': 'Not found: $path'});
  }

  Future<void> _writeJson(HttpResponse res, Map<String, Object?> data) async {
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(data));
    await res.close();
  }

  Map<String, Object?> _buildStateSnapshot() {
    final view = ui.PlatformDispatcher.instance.views.firstOrNull;
    final dpr = view?.devicePixelRatio ?? 1.0;
    final physSize = view?.physicalSize ?? Size.zero;
    final logicalSize = dpr > 0
        ? Size(physSize.width / dpr, physSize.height / dpr)
        : physSize;

    final cfg = _controller.config;
    final st = _controller.settings;
    return {
      'window': {
        'logicalWidth': logicalSize.width,
        'logicalHeight': logicalSize.height,
        'physicalWidth': physSize.width,
        'physicalHeight': physSize.height,
        'devicePixelRatio': dpr,
      },
      'config': {
        'isConfigured': cfg.isConfigured,
        'ip': cfg.ip,
        'httpPort': cfg.httpPort,
        'rtspPort': cfg.rtspPort,
        'sdkPort': cfg.sdkPort,
        'username': cfg.username,
        'hasPassword': cfg.password.isNotEmpty,
        'channels': cfg.channels,
        'sdkDirectory': cfg.sdkDirectory,
      },
      'settings': {
        'engine': st.engine.name,
        'engineLabel': st.engine.label,
        'qualityMode': st.qualityMode.name,
        'qualityLabel': st.qualityMode.shortLabel,
        'targetFps': st.targetFps,
        'visibleChannels': st.visibleChannels,
        'eventsVisible': st.eventsVisible,
        'autoSaveOnMotion': st.autoSaveOnMotion,
      },
      'runtime': {
        'focusedChannel': _controller.focusedChannel,
        'selectedGridChannel': _controller.selectedGridChannel,
        'paused': _controller.paused,
        'effectivePaused': _controller.effectivePaused,
        'isFullscreen': _controller.isFullscreen,
        'isRecording': _controller.isRecording,
        'recordingChannel': _controller.recordingChannel,
        'alertStatus': _controller.alertStatus,
        'lastToast': _lastToast,
        'logsCount': _controller.logs.length,
        'recentLogs': _controller.logs
            .take(15)
            .map(
              (e) => {
                'channel': e.channel,
                'level': e.level,
                'message': e.message,
                'timestamp': e.timestamp,
              },
            )
            .toList(),
      },
      'tiles': {
        for (final entry in _controller.tiles.entries)
          '${entry.key}': {
            'channel': entry.value.channel,
            'isOnline': entry.value.isOnline,
            'status': entry.value.status,
            'width': entry.value.width,
            'height': entry.value.height,
            'fps': entry.value.fps,
            'motionActive': entry.value.motionActive,
            'hasJpeg': entry.value.jpegBytes != null,
            'hasSdkImage': entry.value.sdkImage != null,
          },
      },
      'errors': List<String>.from(_errors),
    };
  }

  Map<String, Object?> _collectWidgets({required bool onlyCurrentRoute}) {
    final view = ui.PlatformDispatcher.instance.views.firstOrNull;
    final dpr = view?.devicePixelRatio ?? 1.0;
    final physSize = view?.physicalSize ?? Size.zero;
    final logicalW = dpr > 0 ? physSize.width / dpr : physSize.width;
    final logicalH = dpr > 0 ? physSize.height / dpr : physSize.height;

    final items = <Map<String, Object?>>[];
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) {
      return {'dpr': dpr, 'widgets': items};
    }

    String extractDescendantText(Element el) {
      final parts = <String>[];
      void walk(Element node) {
        final w = node.widget;
        if (w is Text) {
          final txt = (w.data ?? w.textSpan?.toPlainText() ?? '').trim();
          if (txt.isNotEmpty) parts.add(txt);
          return; // Do not descend into Text's internal RichText child.
        }
        node.visitChildren(walk);
      }
      walk(el);
      return parts.join(' ').trim();
    }

    void visit(Element el) {
      final w = el.widget;
      if (w is Offstage && w.offstage) {
        return;
      }
      if (onlyCurrentRoute && w is ModalBarrier) {
        // Navigator paints routes in back-to-front Overlay order, each preceded
        // by its ModalBarrier. Clearing here keeps only the topmost active
        // route/dialog/dropdown/bottom-sheet.
        items.clear();
        return;
      }

      final ro = el.renderObject;
      if (ro is RenderBox && ro.attached && ro.hasSize) {
        final sz = ro.size;
        if (sz.width > 1 && sz.height > 1) {
          final topLeft = ro.localToGlobal(Offset.zero);
          final cx = topLeft.dx + sz.width / 2;
          final cy = topLeft.dy + sz.height / 2;
          final visible = cx >= 0 && cy >= 0 && cx <= logicalW && cy <= logicalH;
          if (visible) {
            Map<String, Object?>? entry;
            if (w is Text) {
              final txt = (w.data ?? w.textSpan?.toPlainText() ?? '').trim();
              if (txt.isNotEmpty) {
                entry = {'type': 'Text', 'text': txt};
              }
            } else if (w is IconButton) {
              entry = {
                'type': 'IconButton',
                'tooltip': w.tooltip ?? '',
                'enabled': w.onPressed != null,
              };
            } else if (w is FloatingActionButton) {
              entry = {
                'type': 'FloatingActionButton',
                'tooltip': w.tooltip ?? '',
                'enabled': w.onPressed != null,
              };
            } else if (w is PopupMenuButton) {
              entry = {
                'type': 'PopupMenuButton',
                'tooltip': w.tooltip ?? '',
                'enabled': w.enabled,
              };
            } else if (w is FilledButton) {
              entry = {
                'type': 'FilledButton',
                'text': extractDescendantText(el),
                'enabled': w.onPressed != null,
              };
            } else if (w is OutlinedButton) {
              entry = {
                'type': 'OutlinedButton',
                'text': extractDescendantText(el),
                'enabled': w.onPressed != null,
              };
            } else if (w is TextButton) {
              entry = {
                'type': 'TextButton',
                'text': extractDescendantText(el),
                'enabled': w.onPressed != null,
              };
            } else if (w is TextField) {
              entry = {
                'type': 'TextField',
                'label': w.decoration?.labelText ?? '',
                'hint': w.decoration?.hintText ?? '',
                'value': w.obscureText ? '***' : (w.controller?.text ?? ''),
                'obscureText': w.obscureText,
                'enabled': w.enabled ?? true,
              };
            } else if (w is SwitchListTile) {
              entry = {
                'type': 'SwitchListTile',
                'text': extractDescendantText(el),
                'value': w.value,
                'enabled': w.onChanged != null,
              };
            } else if (w is CheckboxListTile) {
              entry = {
                'type': 'CheckboxListTile',
                'text': extractDescendantText(el),
                'value': w.value ?? false,
                'enabled': w.onChanged != null,
              };
            } else if (w is ChoiceChip) {
              entry = {
                'type': 'ChoiceChip',
                'text': extractDescendantText(el),
                'selected': w.selected,
                'enabled': w.onSelected != null,
              };
            } else if (w is FilterChip) {
              entry = {
                'type': 'FilterChip',
                'text': extractDescendantText(el),
                'selected': w.selected,
                'enabled': w.onSelected != null,
              };
            } else if (w is ActionChip) {
              entry = {
                'type': 'ActionChip',
                'text': extractDescendantText(el),
                'enabled': w.onPressed != null,
              };
            } else if (w is SimpleDialogOption) {
              entry = {
                'type': 'SimpleDialogOption',
                'text': extractDescendantText(el),
                'enabled': w.onPressed != null,
              };
            } else if (w is PopupMenuItem) {
              entry = {
                'type': 'PopupMenuItem',
                'text': extractDescendantText(el),
                'enabled': w.enabled,
              };
            } else if (w is DropdownButton) {
              entry = {
                'type': 'DropdownButton',
                'text': extractDescendantText(el),
                'value': '${w.value}',
                'enabled': true,
              };
            } else if (w is DropdownMenuItem) {
              entry = {
                'type': 'DropdownMenuItem',
                'text': extractDescendantText(el),
                'value': '${w.value}',
                'enabled': w.enabled,
              };
            } else if (w is ListTile) {
              entry = {
                'type': 'ListTile',
                'text': extractDescendantText(el),
                'selected': w.selected,
                'enabled': w.enabled,
              };
            } else if (w is Tooltip && (w.message?.isNotEmpty ?? false)) {
              entry = {
                'type': 'Tooltip',
                'tooltip': w.message!,
                'text': extractDescendantText(el),
              };
            } else if (w is Slider) {
              entry = {
                'type': 'Slider',
                'value': w.value,
                'min': w.min,
                'max': w.max,
                'enabled': w.onChanged != null,
              };
            }

            if (entry != null) {
              entry['rect'] = {
                'x': (topLeft.dx * dpr).round(),
                'y': (topLeft.dy * dpr).round(),
                'w': (sz.width * dpr).round(),
                'h': (sz.height * dpr).round(),
                'cx': (cx * dpr).round(),
                'cy': (cy * dpr).round(),
              };
              items.add(entry);
            }
          }
        }
      }

      el.visitChildren(visit);
    }

    visit(root);
    return {
      'dpr': dpr,
      'logicalWidth': logicalW,
      'logicalHeight': logicalH,
      'widgets': items,
    };
  }

  Future<bool> _scrollToWidget({
    String? text,
    String? label,
    String? tooltip,
  }) async {
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return false;
    Element? target;

    void visit(Element el) {
      final w = el.widget;
      if (w is Offstage && w.offstage) return;
      if (w is ModalBarrier) {
        target = null;
        return;
      }
      if (label != null &&
          w is TextField &&
          w.decoration?.labelText == label) {
        target = el;
      } else if (tooltip != null && w is IconButton && w.tooltip == tooltip) {
        target = el;
      } else if (text != null && w is Text) {
        final txt = (w.data ?? w.textSpan?.toPlainText() ?? '').trim();
        if (txt == text || txt.contains(text)) {
          target = el;
        }
      }
      el.visitChildren(visit);
    }

    visit(root);
    if (target == null) return false;
    await Scrollable.ensureVisible(
      target!,
      alignment: 0.5,
      duration: const Duration(milliseconds: 100),
    );
    return true;
  }

  static Future<void> stopIfRunning() async {
    final inst = _instance;
    _instance = null;
    if (inst != null) {
      await inst._server.close(force: true);
    }
  }
}
