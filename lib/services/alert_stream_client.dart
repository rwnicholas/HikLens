import 'dart:async';
import 'dart:convert';

import '../models/dvr_config.dart';
import 'digest_http_client.dart';

/// Connects to Hikvision ISAPI `/ISAPI/Event/notification/alertStream` and emits
/// real-time motion detection events (VMD / motion / Motion alarm).
class AlertStreamClient {
  AlertStreamClient({
    required this.config,
    required this.onMotion,
    required this.onStatus,
  });

  final DvrConfig config;
  final void Function(int channel, String timestamp) onMotion;
  final void Function(String status) onStatus;

  static const String _closingTag = '</EventNotificationAlert>';
  static final RegExp _channelRegex = RegExp(r'<channelID>(\d+)</channelID>');

  bool _running = false;
  DigestHttpClient? _client;

  void start() {
    if (_running) return;
    _running = true;
    _client = DigestHttpClient(
      username: config.username,
      password: config.password,
    );
    unawaited(_runLoop());
  }

  void stop() {
    _running = false;
    _client?.close();
    _client = null;
  }

  Future<void> _runLoop() async {
    final uri = Uri.parse(config.alertUrl());
    while (_running) {
      final client = _client;
      if (client == null) break;
      try {
        onStatus('Connecting to AlertStream…');
        final response = await client.sendStreamingGet(
          uri,
          timeout: const Duration(seconds: 8),
        );
        if (!_running) break;

        if (response.statusCode != 200) {
          await response.stream.drain<void>();
          onStatus('AlertStream HTTP ${response.statusCode}');
          await Future<void>.delayed(const Duration(seconds: 5));
          continue;
        }

        onStatus('AlertStream Active');
        final buffer = StringBuffer();

        await for (final chunk in response.stream.timeout(const Duration(seconds: 20))) {
          if (!_running) break;
          if (chunk.isEmpty) continue;
          buffer.write(latin1.decode(chunk, allowInvalid: true));
          var content = buffer.toString();

          var endIdx = content.indexOf(_closingTag);
          if (endIdx != -1) {
            while (endIdx != -1) {
              final block = content.substring(0, endIdx);
              content = content.substring(endIdx + _closingTag.length);
              final channel = parseMotionChannel(block);
              if (channel != null) {
                onMotion(channel, formatCurrentTime());
              }
              endIdx = content.indexOf(_closingTag);
            }
            buffer
              ..clear()
              ..write(content);
          } else if (content.length > 100000) {
            buffer
              ..clear()
              ..write(content.substring(content.length - 4096));
          }
        }
      } on TimeoutException {
        // Normal keep-alive read timeout; quietly reconnect.
        if (_running) continue;
      } catch (_) {
        if (!_running) break;
        onStatus('AlertStream reconnecting…');
        await Future<void>.delayed(const Duration(seconds: 3));
      }
    }
  }

  static int? parseMotionChannel(String xmlBlock) {
    final isMotion = xmlBlock.contains('<eventType>VMD</eventType>') ||
        xmlBlock.contains('<eventType>motion</eventType>') ||
        xmlBlock.contains('<eventType>Motion alarm</eventType>');
    if (!isMotion) return null;
    final match = _channelRegex.firstMatch(xmlBlock);
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }

  static String formatCurrentTime([DateTime? now]) {
    final dt = now ?? DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
  }
}
