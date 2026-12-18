import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/dvr_config.dart';
import '../services/hikvision_sdk_service.dart';
import '../services/steam_deck_service.dart';
import '../state/hiklens_controller.dart';
import '../theme/hiklens_theme.dart';

class SettingsDialog extends StatefulWidget {
  const SettingsDialog({super.key, required this.controller});

  final HikLensController controller;

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  late final TextEditingController _ipCtrl;
  late final TextEditingController _httpPortCtrl;
  late final TextEditingController _rtspPortCtrl;
  late final TextEditingController _sdkPortCtrl;
  late final TextEditingController _usernameCtrl;
  late final TextEditingController _passwordCtrl;
  late final TextEditingController _verificationCtrl;
  late final TextEditingController _channelsCtrl;
  late final TextEditingController _artifactDirCtrl;
  late final TextEditingController _sdkDirCtrl;

  bool _showPassword = false;
  bool _showVerification = false;
  bool _buildingHelper = false;
  String? _errorMsg;
  String? _sdkStatusMsg;

  @override
  void initState() {
    super.initState();
    final cfg = widget.controller.config;
    final settings = widget.controller.settings;
    _ipCtrl = TextEditingController(
      text: cfg.ip == DvrConfig.defaultPlaceholderIp ? '' : cfg.ip,
    );
    _httpPortCtrl = TextEditingController(text: '${cfg.httpPort}');
    _rtspPortCtrl = TextEditingController(text: '${cfg.rtspPort}');
    _sdkPortCtrl = TextEditingController(text: '${cfg.sdkPort}');
    _usernameCtrl = TextEditingController(text: cfg.username);
    _passwordCtrl = TextEditingController(text: cfg.password);
    _verificationCtrl = TextEditingController(text: cfg.streamVerificationCode);
    _channelsCtrl = TextEditingController(text: cfg.channels.join(','));
    _artifactDirCtrl = TextEditingController(text: settings.artifactDirectory);
    _sdkDirCtrl = TextEditingController(text: cfg.sdkDirectory);
  }

  @override
  void dispose() {
    _ipCtrl.dispose();
    _httpPortCtrl.dispose();
    _rtspPortCtrl.dispose();
    _sdkPortCtrl.dispose();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _verificationCtrl.dispose();
    _channelsCtrl.dispose();
    _artifactDirCtrl.dispose();
    _sdkDirCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDirectory(TextEditingController ctrl, String title) async {
    final chosen = await FilePicker.platform.getDirectoryPath(dialogTitle: title);
    if (chosen != null && chosen.isNotEmpty) {
      setState(() => ctrl.text = chosen);
    }
  }

  Future<void> _buildVerifyHelper() async {
    final sdkDir = _sdkDirCtrl.text.trim();
    if (sdkDir.isEmpty) {
      setState(() {
        _sdkStatusMsg = 'Error: Select the extracted Hikvision Linux SDK directory first.';
      });
      return;
    }
    setState(() {
      _buildingHelper = true;
      _sdkStatusMsg = 'Building & verifying Hikvision helper…';
    });
    try {
      final installation = await HikvisionSdkService.buildAndVerifyHelper(sdkDir);
      setState(() {
        _sdkStatusMsg = 'Verified: ${installation.streamHelper.path}';
      });
    } catch (err) {
      setState(() {
        _sdkStatusMsg = 'Error: $err';
      });
    } finally {
      if (mounted) setState(() => _buildingHelper = false);
    }
  }

  void _maybeTriggerSteamOsk() {
    if (widget.controller.steamDeckMode) {
      SteamDeckService.triggerSteamOsk();
    }
  }

  Future<void> _addToSteam() async {
    try {
      final files = SteamDeckService.registerSteamShortcut();
      widget.controller.showToast(
        'Added HikLens to Steam (${files.length} profile${files.length == 1 ? '' : 's'}). Restart Steam to see it.',
      );
    } catch (err) {
      final picked = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Select Steam folder (e.g. ~/.local/share/Steam)',
      );
      if (picked == null) {
        if (mounted) {
          setState(() => _errorMsg = '$err');
        }
        return;
      }
      try {
        final files = SteamDeckService.registerSteamShortcut(customSteamDir: picked);
        widget.controller.showToast(
          'Added HikLens to Steam (${files.length} profile${files.length == 1 ? '' : 's'}).',
        );
      } catch (err2) {
        if (mounted) setState(() => _errorMsg = '$err2');
      }
    }
  }

  Future<void> _save() async {
    final ip = _ipCtrl.text.trim();
    final httpPort = int.tryParse(_httpPortCtrl.text.trim());
    final rtspPort = int.tryParse(_rtspPortCtrl.text.trim());
    final sdkPort = int.tryParse(_sdkPortCtrl.text.trim()) ?? 8000;
    final channels = DvrConfig.parseChannels(_channelsCtrl.text);

    if (ip.isEmpty) {
      setState(() => _errorMsg = 'DVR IP address is required.');
      return;
    }
    if (httpPort == null || httpPort < 1 || httpPort > 65535) {
      setState(() => _errorMsg = 'HTTP port must be between 1 and 65535.');
      return;
    }
    if (rtspPort == null || rtspPort < 1 || rtspPort > 65535) {
      setState(() => _errorMsg = 'RTSP port must be between 1 and 65535.');
      return;
    }
    if (sdkPort < 1 || sdkPort > 65535) {
      setState(() => _errorMsg = 'SDK port must be between 1 and 65535.');
      return;
    }
    if (channels == null) {
      setState(() => _errorMsg = 'Channels must be unique positive numbers (e.g. 1,2,3,4).');
      return;
    }

    await widget.controller.updateDvrConfig(
      DvrConfig(
        ip: ip,
        httpPort: httpPort,
        rtspPort: rtspPort,
        sdkPort: sdkPort,
        username: _usernameCtrl.text.trim(),
        password: _passwordCtrl.text,
        streamVerificationCode: _verificationCtrl.text,
        sdkDirectory: _sdkDirCtrl.text.trim(),
        channels: channels,
      ),
    );
    await widget.controller.setArtifactDirectory(_artifactDirCtrl.text.trim());
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop = widget.controller.isDesktop;
    final availableEngines = VideoEngine.availableForCurrentPlatform();

    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final settings = widget.controller.settings;
        return AlertDialog(
          title: const Text(
            'DVR & Stream Settings',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          content: SizedBox(
            width: isDesktop ? 520 : double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _ipCtrl,
                    decoration: const InputDecoration(
                      labelText: 'DVR IP / Hostname',
                      hintText: '192.168.1.100',
                    ),
                    onTap: _maybeTriggerSteamOsk,
                    onChanged: (_) => setState(() => _errorMsg = null),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _httpPortCtrl,
                          keyboardType: TextInputType.number,
                          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                          onTap: _maybeTriggerSteamOsk,
                          decoration: const InputDecoration(labelText: 'HTTP Port'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _rtspPortCtrl,
                          keyboardType: TextInputType.number,
                          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                          onTap: _maybeTriggerSteamOsk,
                          decoration: const InputDecoration(labelText: 'RTSP Port'),
                        ),
                      ),
                      if (Platform.isLinux) ...[
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: _sdkPortCtrl,
                            keyboardType: TextInputType.number,
                            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                            onTap: _maybeTriggerSteamOsk,
                            decoration: const InputDecoration(labelText: 'SDK Port'),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _usernameCtrl,
                    onTap: _maybeTriggerSteamOsk,
                    decoration: const InputDecoration(
                      labelText: 'Username',
                      hintText: 'admin',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _passwordCtrl,
                    obscureText: !_showPassword,
                    onTap: _maybeTriggerSteamOsk,
                    decoration: InputDecoration(
                      labelText: 'Password',
                      suffixIcon: IconButton(
                        icon: Icon(
                          _showPassword ? Icons.visibility_off : Icons.visibility,
                        ),
                        onPressed: () =>
                            setState(() => _showPassword = !_showPassword),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _channelsCtrl,
                    onTap: _maybeTriggerSteamOsk,
                    decoration: const InputDecoration(
                      labelText: 'Channels (comma-separated)',
                      hintText: '1,2,3,4',
                    ),
                    onChanged: (_) => setState(() => _errorMsg = null),
                  ),
                  if (_errorMsg != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _errorMsg!,
                      style: const TextStyle(color: HikColors.red, fontSize: 12),
                    ),
                  ],
                  const Divider(height: 22),
                  const Text(
                    'Video Engine',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final engine in availableEngines)
                        ChoiceChip(
                          label: Text(engine.shortLabel),
                          selected: settings.engine == engine,
                          onSelected: (_) => widget.controller.setEngine(engine),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'RTSP uses hardware-accelerated libmpv decoding on Windows, Linux, Android, and iOS; HTTP uses fast Digest snapshot polling.',
                    style: TextStyle(color: HikColors.textMuted, fontSize: 11),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Quality',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final mode in QualityMode.values)
                        ChoiceChip(
                          label: Text(mode.shortLabel),
                          selected: settings.qualityMode == mode,
                          onSelected: (_) => widget.controller.setQualityMode(mode),
                        ),
                    ],
                  ),
                  if (settings.engine != VideoEngine.rtsp) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'Target FPS',
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final fps in const [5, 10, 15, 30])
                          ChoiceChip(
                            label: Text('$fps FPS'),
                            selected: settings.targetFps == fps,
                            onSelected: (_) => widget.controller.setTargetFps(fps),
                          ),
                      ],
                    ),
                  ],
                  const Divider(height: 22),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Motion AlertStream'),
                    subtitle: const Text(
                      'Listen to ISAPI motion events',
                      style: TextStyle(fontSize: 11, color: HikColors.textMuted),
                    ),
                    value: settings.eventsVisible,
                    onChanged: (v) => widget.controller.setEventsVisible(v),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Save Snapshot on Motion'),
                    subtitle: const Text(
                      'Auto-save full-resolution snapshot on motion',
                      style: TextStyle(fontSize: 11, color: HikColors.textMuted),
                    ),
                    value: settings.autoSaveOnMotion,
                    onChanged: (v) => widget.controller.setAutoSaveOnMotion(v),
                  ),
                  if (isDesktop) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _artifactDirCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Snapshots & Recordings Folder',
                              hintText: 'Default: Pictures/HikLens',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: () => _pickDirectory(
                            _artifactDirCtrl,
                            'Select Snapshots & Recordings Folder',
                          ),
                          child: const Text('Browse…'),
                        ),
                      ],
                    ),
                  ],
                  if (Platform.isLinux) ...[
                    const Divider(height: 22),
                    const Text(
                      'Optional Hikvision Linux SDK (Encrypted Stream & Recordings)',
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _verificationCtrl,
                      obscureText: !_showVerification,
                      decoration: InputDecoration(
                        labelText: 'Streaming Verification Code',
                        hintText: 'Platform Access encryption key',
                        suffixIcon: IconButton(
                          icon: Icon(
                            _showVerification
                                ? Icons.visibility_off
                                : Icons.visibility,
                          ),
                          onPressed: () => setState(
                            () => _showVerification = !_showVerification,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _sdkDirCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Hikvision SDK Directory',
                              hintText: '~/Downloads/EN-HCNetSDK..._linux64',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: () => _pickDirectory(
                            _sdkDirCtrl,
                            'Select Extracted Hikvision Linux SDK Root',
                          ),
                          child: const Text('Browse…'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () => launchUrl(
                            Uri.parse(HikvisionSdkService.sdkDownloadUrl),
                          ),
                          icon: const Icon(Icons.download, size: 16),
                          label: const Text('Get SDK'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _buildingHelper ? null : _buildVerifyHelper,
                          icon: _buildingHelper
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.build, size: 16),
                          label: const Text('Build / Verify Helper'),
                        ),
                      ],
                    ),
                    if (_sdkStatusMsg != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        _sdkStatusMsg!,
                        style: TextStyle(
                          fontSize: 11,
                          color: _sdkStatusMsg!.startsWith('Error')
                              ? HikColors.red
                              : HikColors.green,
                        ),
                      ),
                    ],
                  ],
                  if (isDesktop) ...[
                    const Divider(height: 22),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _addToSteam,
                          icon: const Icon(Icons.sports_esports, size: 16),
                          label: const Text('Add to Steam Library'),
                        ),
                        if (widget.controller.steamDeckMode)
                          OutlinedButton.icon(
                            onPressed: SteamDeckService.triggerSteamOsk,
                            icon: const Icon(Icons.keyboard, size: 16),
                            label: const Text('Show Steam Keyboard'),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: _save,
              child: const Text('Save'),
            ),
          ],
        );
      },
    );
  }
}
