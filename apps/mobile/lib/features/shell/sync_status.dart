import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:powersync/powersync.dart' show SyncStatus;

import '../../data/local/sync/cloud_sync.dart';
import '../../design_system/theme.dart';

/// App-bar pill for cloud sync: whether this device is in step with the
/// others. Hidden in builds without cloud sync. (It used to show the
/// retired NestJS server's outbox.)
class SyncStatusIndicator extends ConsumerWidget {
  const SyncStatusIndicator({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(cloudSyncStatusProvider).valueOrNull;
    if (status == null) return const SizedBox.shrink();
    final view = _view(status);
    // Below this width, drop the text label and show just the icon — the
    // app bar has too little room alongside the title and logout button.
    final compact = MediaQuery.of(context).size.width < 380;

    return Tooltip(
      message: view.detail,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () => ref.read(cloudSyncProvider).reconnect(),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10, vertical: 6),
          margin: const EdgeInsets.only(right: 8),
          decoration: BoxDecoration(
            color: view.warn ? DnColors.amber.withValues(alpha: 0.2) : const Color(0xFF12305C),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(view.icon, size: 14, color: view.warn ? DnColors.amber : Colors.white70),
              if (!compact) ...[
                const SizedBox(width: 6),
                Text(
                  view.label,
                  style: TextStyle(fontSize: 11, color: view.warn ? DnColors.amber : Colors.white70, fontWeight: FontWeight.w600),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  ({IconData icon, String label, String detail, bool warn}) _view(SyncStatus s) {
    final last = s.lastSyncedAt == null ? 'never' : DateFormat('d MMM HH:mm').format(s.lastSyncedAt!.toLocal());
    if (s.anyError != null && !s.connected) {
      return (
        icon: Icons.cloud_off,
        label: 'Sync paused',
        detail: 'Cloud sync can\'t reach the server; changes are kept and sent later. Last synced: $last',
        warn: true,
      );
    }
    if (s.connecting) return (icon: Icons.cloud_sync_outlined, label: 'Connecting', detail: 'Connecting to cloud sync. Last synced: $last', warn: false);
    if (!s.connected) {
      return (icon: Icons.cloud_off, label: 'Sync off', detail: 'Cloud sync is off. Set up the cloud login under Backups → Automatic backups.', warn: true);
    }
    if (s.uploading || s.downloading) {
      return (icon: Icons.cloud_sync_outlined, label: 'Syncing', detail: 'Sending and receiving changes. Last synced: $last', warn: false);
    }
    return (icon: Icons.cloud_done_outlined, label: 'Synced', detail: 'In step with the other devices. Last synced: $last', warn: false);
  }
}
