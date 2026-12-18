import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

/// Steam Deck hardware detection, Linux `/dev/input/js*` gamepad polling,
/// Steam binary `shortcuts.vdf` Non-Steam registration, and Steam OSK helper.
class SteamDeckService {
  static const double steamDeckWidth = 1280;
  static const double steamDeckHeight = 800;

  static const _dmiPaths = [
    '/sys/devices/virtual/dmi/id/product_name',
    '/sys/devices/virtual/dmi/id/board_name',
  ];
  static const _steamDeckProducts = {'jupiter', 'galileo'};

  static bool isSteamDeckHardware({
    Map<String, String>? env,
    List<String>? dmiPaths,
  }) {
    final environment = env ?? Platform.environment;
    final forced = (environment['HIKVISION_STEAM_DECK'] ?? '').trim().toLowerCase();
    if (const {'1', 'true', 'yes', 'on'}.contains(forced)) return true;
    if (const {'0', 'false', 'no', 'off'}.contains(forced)) return false;

    if ((environment['SteamDeck'] ?? '').trim() == '1') return true;
    if ((environment['STEAM_DECK'] ?? '').trim() == '1') return true;

    if (!Platform.isLinux && dmiPaths == null) return false;
    for (final dmiPath in (dmiPaths ?? _dmiPaths)) {
      try {
        final text = File(dmiPath).readAsStringSync().trim().toLowerCase();
        if (_steamDeckProducts.any(text.contains)) return true;
      } catch (_) {
        continue;
      }
    }
    return false;
  }

  static bool isSteamGamingMode({Map<String, String>? env}) {
    final environment = env ?? Platform.environment;
    final forced = (environment['HIKVISION_STEAM_GAMING_MODE'] ?? '').trim().toLowerCase();
    if (const {'1', 'true', 'yes', 'on'}.contains(forced)) return true;
    if (const {'0', 'false', 'no', 'off'}.contains(forced)) return false;

    if ((environment['STEAM_GAMEPADUI'] ?? '').trim() == '1') return true;
    if ((environment['GAMESCOPE_WAYLAND_DISPLAY'] ?? '').trim().isNotEmpty) return true;
    final desktop = (environment['XDG_CURRENT_DESKTOP'] ?? '').trim().toLowerCase();
    return desktop.contains('gamescope');
  }

  static Future<bool> triggerSteamOsk() async {
    try {
      return await launchUrl(Uri.parse('steam://open/keyboard'));
    } catch (_) {
      return false;
    }
  }

  // ===========================================================================
  // Binary VDF (shortcuts.vdf) Parser & Serializer for Non-Steam Registration
  // ===========================================================================
  static const int _vdfTypeMap = 0x00;
  static const int _vdfTypeStr = 0x01;
  static const int _vdfTypeInt = 0x02;
  static const int _vdfEnd = 0x08;

  static int computeSteamShortcutAppId(String exe, String appName) {
    final bytes = utf8.encode('$exe$appName');
    var crc = 0xFFFFFFFF;
    for (final byte in bytes) {
      crc ^= byte;
      for (var i = 0; i < 8; i++) {
        if ((crc & 1) != 0) {
          crc = (crc >> 1) ^ 0xEDB88320;
        } else {
          crc >>= 1;
        }
      }
    }
    crc = (~crc) & 0xFFFFFFFF;
    return (crc | 0x80000000) & 0xFFFFFFFF;
  }

  static (String, int) _readCString(Uint8List data, int offset) {
    var end = offset;
    while (end < data.length && data[end] != 0) {
      end++;
    }
    if (end >= data.length) {
      throw const FormatException('Unterminated string in binary VDF.');
    }
    return (utf8.decode(data.sublist(offset, end), allowMalformed: true), end + 1);
  }

  static (Map<String, Object>, int) _parseVdfMap(Uint8List data, int offset) {
    final result = <String, Object>{};
    while (offset < data.length) {
      final valueType = data[offset++];
      if (valueType == _vdfEnd) {
        return (result, offset);
      }
      final (key, nextOffset) = _readCString(data, offset);
      offset = nextOffset;
      if (valueType == _vdfTypeMap) {
        final (nested, afterMap) = _parseVdfMap(data, offset);
        result[key] = nested;
        offset = afterMap;
      } else if (valueType == _vdfTypeStr) {
        final (val, afterStr) = _readCString(data, offset);
        result[key] = val;
        offset = afterStr;
      } else if (valueType == _vdfTypeInt) {
        if (offset + 4 > data.length) {
          throw const FormatException('Truncated int32 in binary VDF.');
        }
        final bd = ByteData.sublistView(data, offset, offset + 4);
        result[key] = bd.getUint32(0, Endian.little);
        offset += 4;
      } else {
        throw FormatException('Unsupported binary VDF field type: 0x${valueType.toRadixString(16)}');
      }
    }
    return (result, offset);
  }

  static Uint8List _encodeVdfMap(Map<String, Object> mapping) {
    final out = BytesBuilder();
    for (final entry in mapping.entries) {
      final keyBytes = utf8.encode(entry.key);
      final value = entry.value;
      if (value is Map<String, Object>) {
        out.addByte(_vdfTypeMap);
        out.add(keyBytes);
        out.addByte(0);
        out.add(_encodeVdfMap(value));
        out.addByte(_vdfEnd);
      } else if (value is int) {
        out.addByte(_vdfTypeInt);
        out.add(keyBytes);
        out.addByte(0);
        final bd = ByteData(4)..setUint32(0, value & 0xFFFFFFFF, Endian.little);
        out.add(bd.buffer.asUint8List());
      } else {
        out.addByte(_vdfTypeStr);
        out.add(keyBytes);
        out.addByte(0);
        out.add(utf8.encode(value.toString()));
        out.addByte(0);
      }
    }
    return out.toBytes();
  }

  static List<Map<String, Object>> parseShortcutsVdf(Uint8List data) {
    if (data.isEmpty) return [];
    final (root, _) = _parseVdfMap(data, 0);
    Map<String, Object>? shortcutsMap;
    for (final entry in root.entries) {
      if (entry.key.toLowerCase() == 'shortcuts' && entry.value is Map<String, Object>) {
        shortcutsMap = entry.value as Map<String, Object>;
        break;
      }
    }
    if (shortcutsMap == null) return [];
    final entries = <(int, Map<String, Object>)>[];
    for (final entry in shortcutsMap.entries) {
      if (entry.value is Map<String, Object>) {
        final idx = int.tryParse(entry.key) ?? entries.length;
        entries.add((idx, Map<String, Object>.from(entry.value as Map<String, Object>)));
      }
    }
    entries.sort((a, b) => a.$1.compareTo(b.$1));
    return entries.map((e) => e.$2).toList();
  }

  static Uint8List dumpShortcutsVdf(List<Map<String, Object>> shortcuts) {
    final numbered = <String, Object>{};
    for (var i = 0; i < shortcuts.length; i++) {
      numbered['$i'] = shortcuts[i];
    }
    final out = BytesBuilder()
      ..add(_encodeVdfMap({'shortcuts': numbered}))
      ..addByte(_vdfEnd);
    return out.toBytes();
  }

  static List<Directory> findSteamUserdataDirs({
    String? customSteamDir,
    Map<String, String>? env,
  }) {
    final environment = env ?? Platform.environment;
    final seen = <String>{};
    final result = <Directory>[];

    void collect(Directory userdata) {
      if (!userdata.existsSync()) return;
      try {
        final children = userdata.listSync()..sort((a, b) => a.path.compareTo(b.path));
        for (final entity in children) {
          if (entity is! Directory) continue;
          final name = p.basename(entity.path);
          if (int.tryParse(name) == null || name == '0') continue;
          final configDir = Directory(p.join(entity.path, 'config'));
          final canonical = p.normalize(configDir.absolute.path);
          if (seen.add(canonical)) {
            result.add(configDir);
          }
        }
      } catch (_) {}
    }

    if (customSteamDir != null && customSteamDir.trim().isNotEmpty) {
      final dir = Directory(customSteamDir.trim());
      if (p.basename(dir.path) == 'config' &&
          int.tryParse(p.basename(p.dirname(dir.path))) != null) {
        return [dir];
      }
      if (p.basename(dir.path) == 'userdata' && dir.existsSync()) {
        collect(dir);
        if (result.isNotEmpty) return result;
      }
      final nestedUserdata = Directory(p.join(dir.path, 'userdata'));
      if (nestedUserdata.existsSync()) {
        collect(nestedUserdata);
        if (result.isNotEmpty) return result;
      }
    }

    final steamRoots = <String>[];
    final envSteam = (environment['STEAM_DIR'] ?? '').trim();
    if (envSteam.isNotEmpty) steamRoots.add(envSteam);

    if (Platform.isWindows) {
      final pf86 = environment['ProgramFiles(x86)'] ?? r'C:\Program Files (x86)';
      final pf = environment['ProgramFiles'] ?? r'C:\Program Files';
      steamRoots.addAll([p.join(pf86, 'Steam'), p.join(pf, 'Steam')]);
    } else if (Platform.isLinux) {
      final home = environment['HOME'] ?? '';
      final homes = <String>[
        if (home.isNotEmpty) home,
        '/home/deck',
        '/var/home/deck',
      ];
      final xdgData = (environment['XDG_DATA_HOME'] ?? '').trim();
      if (xdgData.isNotEmpty) steamRoots.add(p.join(xdgData, 'Steam'));
      for (final h in homes) {
        steamRoots.addAll([
          p.join(h, '.local', 'share', 'Steam'),
          p.join(h, '.steam', 'steam'),
          p.join(h, '.steam', 'root'),
          p.join(h, '.steam', 'debian-installation'),
          p.join(h, '.var', 'app', 'com.valvesoftware.Steam', '.local', 'share', 'Steam'),
          p.join(h, '.var', 'app', 'com.valvesoftware.Steam', '.steam', 'steam'),
        ]);
      }
    }

    for (final root in steamRoots) {
      collect(Directory(p.join(root, 'userdata')));
    }
    return result;
  }

  static (String exe, String startDir, String launchOptions, String iconPath)
      resolveSteamLaunchCommand({Map<String, String>? env}) {
    final environment = env ?? Platform.environment;
    final flatpakId = (environment['FLATPAK_ID'] ?? '').trim();
    if (flatpakId.isNotEmpty) {
      final home = environment['HOME'] ?? '';
      return (
        '"/usr/bin/flatpak"',
        '"$home"',
        'run $flatpakId --steam-deck',
        flatpakId,
      );
    }
    final appImage = (environment['APPIMAGE'] ?? '').trim();
    if (appImage.isNotEmpty) {
      return (
        '"$appImage"',
        '"${p.dirname(appImage)}"',
        '--steam-deck',
        '',
      );
    }
    final exe = Platform.resolvedExecutable;
    return (
      '"$exe"',
      '"${p.dirname(exe)}"',
      '--steam-deck',
      '',
    );
  }

  static List<File> registerSteamShortcut({
    String appName = 'HikLens',
    String? customSteamDir,
    Map<String, String>? env,
  }) {
    final environment = env ?? Platform.environment;
    final configDirs = findSteamUserdataDirs(
      customSteamDir: customSteamDir,
      env: environment,
    );
    if (configDirs.isEmpty) {
      final flatpakId = (environment['FLATPAK_ID'] ?? '').trim();
      if (flatpakId.isNotEmpty) {
        throw FileSystemException(
          "Steam's userdata directory is not accessible inside the Flatpak sandbox.\n"
          'Grant access with:\nflatpak override --user --filesystem=xdg-data/Steam:rw $flatpakId',
        );
      }
      throw const FileSystemException(
        'No Steam userdata directory found. Install Steam or choose your Steam folder.',
      );
    }

    final (exe, startDir, launchOptions, iconPath) =
        resolveSteamLaunchCommand(env: environment);
    final appId = computeSteamShortcutAppId(exe, appName);

    final shortcutEntry = <String, Object>{
      'appid': appId,
      'AppName': appName,
      'Exe': exe,
      'StartDir': startDir,
      'icon': iconPath,
      'ShortcutPath': '',
      'LaunchOptions': launchOptions,
      'IsHidden': 0,
      'AllowDesktopConfig': 1,
      'AllowOverlay': 1,
      'OpenVR': 0,
      'Devkit': 0,
      'DevkitGameID': '',
      'DevkitOverrideAppID': 0,
      'LastPlayTime': 0,
      'FlatpakAppID': '',
      'tags': <String, Object>{'0': 'Security', '1': 'CCTV'},
    };

    final updated = <File>[];
    for (final configDir in configDirs) {
      configDir.createSync(recursive: true);
      final vdfFile = File(p.join(configDir.path, 'shortcuts.vdf'));
      var existing = <Map<String, Object>>[];
      if (vdfFile.existsSync()) {
        try {
          existing = parseShortcutsVdf(vdfFile.readAsBytesSync());
        } catch (_) {
          existing = [];
        }
      }
      var replaced = false;
      for (var i = 0; i < existing.length; i++) {
        final name = (existing[i]['AppName'] ?? existing[i]['appname'] ?? '')
            .toString()
            .trim();
        if (name.toLowerCase() == appName.toLowerCase()) {
          existing[i] = shortcutEntry;
          replaced = true;
          break;
        }
      }
      if (!replaced) {
        existing.add(shortcutEntry);
      }
      vdfFile.writeAsBytesSync(dumpShortcutsVdf(existing), flush: true);
      updated.add(vdfFile);
    }
    return updated;
  }
}

/// Polls Linux `/dev/input/js*` joystick events (Steam Deck / Xbox / XInput)
/// and emits semantic HikLens navigation actions.
class LinuxGamepadReader {
  LinuxGamepadReader({
    required this.onAction,
    required this.onConnected,
    this.deviceDir = '/dev/input',
  });

  final void Function(String action) onAction;
  final void Function(String deviceName) onConnected;
  final String deviceDir;

  static const int _jsEventButton = 0x01;
  static const int _jsEventAxis = 0x02;
  static const int _jsEventInit = 0x80;

  static const Map<int, String> _buttonActions = {
    0: 'activate', // A
    1: 'back', // B
    2: 'snapshot', // X
    3: 'recordings', // Y
    4: 'prev_camera', // LB
    5: 'next_camera', // RB
    6: 'toggle_events', // Select / View
    7: 'pause', // Start / Menu
    9: 'fullscreen', // LStick click
    10: 'record', // RStick click
    11: 'dpad_up',
    12: 'dpad_down',
    13: 'dpad_left',
    14: 'dpad_right',
  };

  bool _running = false;
  StreamSubscription<List<int>>? _subscription;
  Timer? _retryTimer;
  Completer<void>? _retryCompleter;
  final Map<int, int> _axisStates = {};

  void start() {
    if (!Platform.isLinux || _running) return;
    _running = true;
    unawaited(_watchLoop());
  }

  Future<void> stop() async {
    _running = false;
    _retryTimer?.cancel();
    _retryTimer = null;
    if (_retryCompleter != null && !_retryCompleter!.isCompleted) {
      _retryCompleter!.complete();
    }
    _retryCompleter = null;
    await _subscription?.cancel();
    _subscription = null;
  }

  Future<void> _cancellableDelay(Duration duration) async {
    if (!_running) return;
    final completer = Completer<void>();
    _retryCompleter = completer;
    _retryTimer = Timer(duration, () {
      if (!completer.isCompleted) completer.complete();
    });
    await completer.future;
    _retryTimer = null;
    _retryCompleter = null;
  }

  String? decodeEvent(Uint8List bytes) {
    if (bytes.length != 8) return null;
    final bd = ByteData.sublistView(bytes);
    final value = bd.getInt16(4, Endian.little);
    final eventType = bd.getUint8(6);
    final number = bd.getUint8(7);
    if ((eventType & _jsEventInit) != 0) return null;

    final baseType = eventType & ~_jsEventInit;
    if (baseType == _jsEventButton) {
      return value == 1 ? _buttonActions[number] : null;
    }
    if (baseType == _jsEventAxis) {
      const threshold = 16000;
      final direction = value < -threshold ? -1 : (value > threshold ? 1 : 0);
      final prev = _axisStates[number] ?? 0;
      _axisStates[number] = direction;
      if (direction == 0 || direction == prev) return null;
      if (number == 0 || number == 6) {
        return direction < 0 ? 'dpad_left' : 'dpad_right';
      }
      if (number == 1 || number == 7) {
        return direction < 0 ? 'dpad_up' : 'dpad_down';
      }
      if (number == 2 && direction > 0 && prev <= 0) return 'seek_back';
      if (number == 5 && direction > 0 && prev <= 0) return 'seek_forward';
    }
    return null;
  }

  File? _findJoystickDevice() {
    final dir = Directory(deviceDir);
    if (!dir.existsSync()) return null;
    try {
      final candidates = dir
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).startsWith('js'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      return candidates.firstOrNull;
    } catch (_) {
      return null;
    }
  }

  Future<void> _watchLoop() async {
    while (_running) {
      final device = _findJoystickDevice();
      if (device == null) {
        await _cancellableDelay(const Duration(seconds: 2));
        continue;
      }

      final completer = Completer<void>();
      final buffer = <int>[];
      try {
        onConnected(p.basename(device.path));
        _subscription = device.openRead().listen(
          (chunk) {
            buffer.addAll(chunk);
            while (buffer.length >= 8) {
              final packet = Uint8List.fromList(buffer.sublist(0, 8));
              buffer.removeRange(0, 8);
              final action = decodeEvent(packet);
              if (action != null) {
                onAction(action);
              }
            }
          },
          onError: (_) {
            if (!completer.isCompleted) completer.complete();
          },
          onDone: () {
            if (!completer.isCompleted) completer.complete();
          },
          cancelOnError: true,
        );
        await completer.future;
      } catch (_) {
        await _cancellableDelay(const Duration(seconds: 1));
      } finally {
        await _subscription?.cancel();
        _subscription = null;
      }
    }
  }
}
