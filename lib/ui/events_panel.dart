import 'package:material_ui/material_ui.dart';

import '../models/dvr_config.dart';
import '../theme/hiklens_theme.dart';

/// Activity & Motion Events panel used as a docked right sidebar on Desktop
/// and a modal bottom sheet on Mobile.
class EventsPanel extends StatelessWidget {
  const EventsPanel({
    super.key,
    required this.alertStatus,
    required this.logs,
    required this.autoSaveOnMotion,
    required this.onAutoSaveChanged,
    required this.onClear,
    this.alertsEnabled,
    this.onAlertsEnabledChanged,
    this.onClose,
  });

  final String alertStatus;
  final List<ActivityLogEntry> logs;
  final bool autoSaveOnMotion;
  final ValueChanged<bool> onAutoSaveChanged;
  final VoidCallback onClear;
  final bool? alertsEnabled;
  final ValueChanged<bool>? onAlertsEnabledChanged;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final active = alertStatus.toLowerCase().contains('active');
    return Material(
      color: HikColors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
            child: Row(
              children: [
                const Icon(Icons.notifications_active, size: 17, color: HikColors.sky),
                const SizedBox(width: 6),
                const Expanded(
                  child: Text(
                    'Activity & Motion',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                      color: HikColors.textPrimary,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: logs.isEmpty ? null : onClear,
                  child: const Text('Clear'),
                ),
                if (onClose != null)
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    tooltip: 'Hide Events Panel',
                    onPressed: onClose,
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: active ? HikColors.green : HikColors.amber,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    alertStatus,
                    style: const TextStyle(color: HikColors.textSecondary, fontSize: 12),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          if (alertsEnabled != null && onAlertsEnabledChanged != null)
            SwitchListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              title: const Text(
                'Motion AlertStream',
                style: TextStyle(fontSize: 12, color: HikColors.textPrimary),
              ),
              value: alertsEnabled!,
              onChanged: onAlertsEnabledChanged,
            ),
          SwitchListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12),
            title: const Text(
              'Save on Motion',
              style: TextStyle(fontSize: 12, color: HikColors.textPrimary),
            ),
            value: autoSaveOnMotion,
            onChanged: onAutoSaveChanged,
          ),
          const Divider(height: 1),
          Expanded(
            child: logs.isEmpty
                ? const Center(
                    child: Text(
                      'No events recorded yet.',
                      style: TextStyle(color: HikColors.textMuted, fontSize: 12),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(8),
                    itemCount: logs.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (context, index) {
                      final entry = logs[index];
                      final color = switch (entry.level) {
                        'motion' => HikColors.red,
                        'error' => HikColors.red,
                        'warn' => HikColors.amber,
                        _ => HikColors.sky,
                      };
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
                        decoration: BoxDecoration(
                          color: HikColors.background,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: entry.level == 'motion'
                                ? HikColors.red.withValues(alpha: 0.6)
                                : HikColors.border,
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              entry.timestamp,
                              style: const TextStyle(
                                color: HikColors.textMuted,
                                fontSize: 11,
                                fontFamily: 'monospace',
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                entry.channel != null
                                    ? '[Cam ${entry.channel}] ${entry.message}'
                                    : entry.message,
                                style: TextStyle(
                                  color: entry.level == 'info'
                                      ? HikColors.textPrimary
                                      : color,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
