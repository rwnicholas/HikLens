import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Saves snapshots to `Pictures/HikLens/` and MP4 recordings to
/// `Movies/HikLens/` (Android MediaStore) or `Videos/HikLens/` (Desktop/iOS).
class SnapshotSaver {
  static const MethodChannel _androidChannel =
      MethodChannel('io.github.rwnicholas.hiklens/media_store');

  static Future<String> resolvePicturesDirectory() async {
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
      if (home != null && home.isNotEmpty) {
        return p.join(home, 'Pictures', 'HikLens');
      }
    }
    final docs = await getApplicationDocumentsDirectory();
    return p.join(docs.path, 'HikLens', 'Pictures');
  }

  static Future<String> resolveVideosDirectory() async {
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
      if (home != null && home.isNotEmpty) {
        return p.join(home, 'Videos', 'HikLens');
      }
    }
    final docs = await getApplicationDocumentsDirectory();
    return p.join(docs.path, 'HikLens', 'Videos');
  }

  static Future<String> saveImageBytes({
    required int channel,
    required Uint8List bytes,
    required String extension,
    int width = 0,
    int height = 0,
    String? overrideDirectory,
  }) async {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final ts =
        '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final dims = (width > 0 && height > 0) ? '_${width}x$height' : '';
    final ext = extension.startsWith('.') ? extension.substring(1) : extension;
    final fileName = 'cam${channel}_$ts$dims.$ext';

    if (Platform.isAndroid && (overrideDirectory == null || overrideDirectory.isEmpty)) {
      try {
        final savedPath = await _androidChannel.invokeMethod<String>('saveImage', {
          'fileName': fileName,
          'mimeType': ext == 'png' ? 'image/png' : 'image/jpeg',
          'bytes': bytes,
        });
        if (savedPath != null && savedPath.isNotEmpty) {
          return savedPath;
        }
      } on MissingPluginException {
        // Fallback for tests.
      }
    }

    final dirPath = (overrideDirectory != null && overrideDirectory.isNotEmpty)
        ? overrideDirectory
        : await resolvePicturesDirectory();
    final dir = Directory(dirPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final outFile = File(p.join(dir.path, fileName));
    await outFile.writeAsBytes(bytes, flush: true);
    return outFile.path;
  }

  static Future<String> saveVideoFile({
    required String fileName,
    required String sourcePath,
  }) async {
    if (Platform.isAndroid) {
      try {
        final savedPath = await _androidChannel.invokeMethod<String>('saveVideo', {
          'fileName': fileName,
          'mimeType': 'video/mp4',
          'sourcePath': sourcePath,
        });
        if (savedPath != null && savedPath.isNotEmpty) {
          return savedPath;
        }
      } on MissingPluginException {
        // Fallback for tests.
      }
    }
    return sourcePath;
  }

  static Future<Uint8List?> encodeUiImageAsPng(ui.Image image) async {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData?.buffer.asUint8List();
  }
}
