import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import '../../core/cloud_config.dart';
import '../../core/session.dart';
import '../../data/local/app_database.dart';
import '../../data/local/auto_backup_service.dart';
import '../../data/local/backup_repository.dart';
import '../../data/local/sync/cloud_sync.dart';
import '../../design_system/theme.dart';
import '../../design_system/widgets.dart';
import 'auto_backup_card.dart';

final _dateFormat = DateFormat('yyyy-MM-dd HH:mm');

final backupHistoryProvider = FutureProvider.autoDispose<List<LocalBackupRun>>((ref) => ref.watch(backupRepositoryProvider).history());

class BackupsScreen extends ConsumerWidget {
  const BackupsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(backupHistoryProvider);
    final user = ref.watch(sessionProvider).user;
    final isOwner = user?.isOwner ?? false;
    // Restoring replaces everything, so it stays owner-only — and is off
    // while cloud sync is on: a restore would push old data to every
    // device. "Merge from another device" is retired: cloud sync gives
    // every device all records, and the merge can't run on the synced
    // database (it ATTACHes files to one connection of a pool).
    final syncOn = ref.watch(cloudSyncOnProvider).valueOrNull ?? false;
    final canRestore = isOwner && !syncOn;
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showBackupDialog(context, ref),
        icon: const Icon(Icons.backup_outlined),
        label: const Text('Back up now'),
      ),
      // One scrolling page rather than a fixed header over an Expanded list:
      // on a phone the header (buttons + automatic-backup card) alone fills
      // most of the screen, and with the keyboard up for a password dialog
      // there was no room left at all.
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 96), // bottom clears the "Back up now" button
        children: [
          const Text('Backups', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          const Text(
            'Encrypted local exports of everything in this app. Keep the password safe — without it, a backup cannot be restored, by anyone. '
            '"Restore" replaces everything on this device.',
            style: TextStyle(color: DnColors.muted),
          ),
          if (isOwner && syncOn) ...[
            const SizedBox(height: 8),
            const Text(
              'Cloud sync is on, so every device already has all records. Restoring is turned off while sync is on — it would send old data to every device.',
              style: TextStyle(color: DnColors.muted, fontSize: 12),
            ),
          ],
          if (isOwner) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (canRestore)
                  OutlinedButton.icon(
                    onPressed: () => _showRestorePickerDialog(context, ref),
                    icon: const Icon(Icons.settings_backup_restore, size: 16, color: DnColors.red),
                    label: const Text('Restore from backup', style: TextStyle(color: DnColors.red)),
                    style: OutlinedButton.styleFrom(side: const BorderSide(color: DnColors.red)),
                  ),
                if (canRestore)
                  OutlinedButton.icon(
                    onPressed: () => _importBackup(context, ref),
                    icon: const Icon(Icons.file_download_outlined, size: 16),
                    label: const Text('Restore from file'),
                  ),
                if (canRestore && cloudBackupAvailable)
                  OutlinedButton.icon(
                    onPressed: () => showRestoreFromCloud(context, ref, (file) => _showRestoreConfirmDialog(context, ref, file)),
                    icon: const Icon(Icons.cloud_download_outlined, size: 16),
                    label: const Text('Restore from cloud'),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            const AutoBackupCard(),
          ],
          const SizedBox(height: 16),
          ...history.when(
            data: (list) => list.isEmpty
                ? [const DnEmptyState(icon: Icons.backup_outlined, title: 'No backups yet', hint: 'Use "Back up now" to create the first one.')]
                : [for (final run in list) _historyRow(context, ref, run)],
            loading: () => [
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
            ],
            error: (e, _) => [Center(child: Text('Could not load backups: $e'))],
          ),
        ],
      ),
    );
  }

  Widget _historyRow(BuildContext context, WidgetRef ref, LocalBackupRun run) {
    final ok = run.status == 'SUCCESS';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: DnCard(
        child: Row(
          children: [
            Icon(ok ? Icons.check_circle_outline : Icons.error_outline, color: ok ? DnColors.green : DnColors.red, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_dateFormat.format(run.createdAt.toLocal()), style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(
                    ok ? '${(run.sizeBytes / 1024).toStringAsFixed(0)} KB' : (run.errorMessage ?? 'Failed'),
                    style: const TextStyle(color: DnColors.muted, fontSize: 12),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (ok) TextButton(onPressed: () => _showVerifyDialog(context, ref, run), child: const Text('Verify')),
            if (ok) TextButton.icon(onPressed: () => _shareBackup(context, run), icon: const Icon(Icons.share_outlined, size: 16), label: const Text('Share')),
          ],
        ),
      ),
    );
  }

  void _showBackupDialog(BuildContext context, WidgetRef ref) {
    final passwordController = TextEditingController();
    final confirmController = TextEditingController();
    bool submitting = false;
    String? error;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          scrollable: true,
          title: const Text('Back up now'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                "Choose a password for this backup. Write it down somewhere safe — it's the only way to restore it, and it isn't stored anywhere.",
                style: TextStyle(color: DnColors.muted, fontSize: 12),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: passwordController,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Password'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: confirmController,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Confirm password'),
              ),
              if (error != null) ...[const SizedBox(height: 8), Text(error!, style: const TextStyle(color: DnColors.red, fontSize: 12))],
            ],
          ),
          actions: [
            TextButton(onPressed: submitting ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: submitting
                  ? null
                  : () async {
                      if (passwordController.text.length < 8) {
                        setDialogState(() => error = 'Password must be at least 8 characters');
                        return;
                      }
                      if (passwordController.text != confirmController.text) {
                        setDialogState(() => error = 'Passwords do not match');
                        return;
                      }
                      setDialogState(() {
                        submitting = true;
                        error = null;
                      });
                      // Captured before any await: the upload below runs
                      // after this dialog has closed.
                      final messenger = ScaffoldMessenger.of(context);
                      final container = ProviderScope.containerOf(context, listen: false);
                      final autoBackup = ref.read(autoBackupServiceProvider);
                      try {
                        await ref.read(backupRepositoryProvider).backupNow(password: passwordController.text);
                        container.invalidate(backupHistoryProvider);
                        if (ctx.mounted) Navigator.pop(ctx);
                      } catch (e) {
                        setDialogState(() {
                          submitting = false;
                          error = 'Backup failed: $e';
                        });
                        return;
                      }
                      // Send it to the cloud straight away when that's set up
                      // (does nothing otherwise).
                      try {
                        if (await autoBackup.uploadLatestIfNeeded()) {
                          messenger.showSnackBar(const SnackBar(content: Text('Backup saved and uploaded to the cloud.')));
                        }
                      } catch (e) {
                        messenger.showSnackBar(SnackBar(content: Text('Backup saved on this device, but the cloud upload failed: $e')));
                      }
                      container.invalidate(autoBackupStatusProvider);
                    },
              child: submitting ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Back up'),
            ),
          ],
        ),
      ),
    );
  }

  void _showVerifyDialog(BuildContext context, WidgetRef ref, LocalBackupRun run) {
    final passwordController = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Verify backup'),
        content: TextField(
          controller: passwordController,
          obscureText: true,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Password'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              final password = passwordController.text;
              Navigator.pop(ctx);
              try {
                await ref.read(backupRepositoryProvider).decryptBackup(File(run.filePath), password: password);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('This backup is valid and restorable.')));
                }
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not verify: $e')));
                }
              }
            },
            child: const Text('Verify'),
          ),
        ],
      ),
    );
  }

  /// Hands the encrypted file to the system share sheet — Google Drive,
  /// WhatsApp, email, Nearby Share, whatever the device has. The file stays
  /// encrypted, so wherever it lands can't read it without the password.
  Future<void> _shareBackup(BuildContext context, LocalBackupRun run) async {
    final file = File(run.filePath);
    if (!await file.exists()) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('That backup file is no longer on this device.')));
      }
      return;
    }
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'application/octet-stream')],
          subject: 'De Nest backup ${_dateFormat.format(run.createdAt.toLocal())}',
        ),
      );
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not share: $e')));
      }
    }
  }

  /// Picks a backup file from anywhere the system picker can reach (Google
  /// Drive included), copies it into this device's backups folder, then
  /// goes straight to the restore confirmation for it. The extension isn't
  /// filtered in the picker: Android has no MIME type for `.denc`, so an
  /// extension filter would hide the very file being looked for — the
  /// header check in [BackupRepository.importBackupFile] rejects anything
  /// that isn't a backup instead.
  Future<void> _importBackup(BuildContext context, WidgetRef ref) async {
    final repo = ref.read(backupRepositoryProvider);
    final FilePickerResult? picked;
    try {
      picked = await FilePicker.platform.pickFiles(dialogTitle: 'Choose a De Nest backup file');
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open the file picker: $e')));
      }
      return;
    }
    final path = picked?.files.single.path;
    if (path == null) return;

    try {
      final imported = await repo.importBackupFile(File(path));
      if (!context.mounted) return;
      _showRestoreConfirmDialog(context, ref, imported);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not import: $e')));
      }
    }
  }

  /// Lists whatever `.denc` files actually sit in the backups folder,
  /// rather than this device's own backup-run history — see
  /// [BackupRepository.availableBackupFiles] for why that distinction
  /// matters for restoring after a wipe/reinstall or onto another device.
  Future<void> _showRestorePickerDialog(BuildContext context, WidgetRef ref) async {
    final files = await ref.read(backupRepositoryProvider).availableBackupFiles();
    if (!context.mounted) return;
    if (files.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No backup files found on this device.')));
      return;
    }
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Restore from backup'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: files.length,
            itemBuilder: (context, i) {
              final file = files[i];
              final stat = file.statSync();
              return ListTile(
                leading: const Icon(Icons.description_outlined),
                title: Text(p.basename(file.path)),
                subtitle: Text('${_dateFormat.format(stat.modified)} · ${(stat.size / 1024).toStringAsFixed(0)} KB'),
                onTap: () {
                  Navigator.pop(ctx);
                  _showRestoreConfirmDialog(context, ref, file);
                },
              );
            },
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
      ),
    );
  }

  /// Stays a single dialog/StatefulBuilder throughout, success included —
  /// restoreFrom closes the app's one database connection on the way to
  /// completing, and every other screen (this one's own backupHistory
  /// list among them) watches it. Popping this dialog and opening a
  /// second one on the outer BackupsScreen context right at that moment
  /// was observed to silently swallow the second dialog in practice; a
  /// dialog swap the connection's closing can't reach avoids the
  /// question entirely.
  void _showRestoreConfirmDialog(BuildContext context, WidgetRef ref, File file) {
    final passwordController = TextEditingController();
    final confirmTextController = TextEditingController();
    bool submitting = false;
    bool confirmed = false;
    bool completed = false;
    String? error;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          scrollable: true,
          title: Text(completed ? 'Restore complete' : 'Restore from backup?'),
          content: completed
              ? const Text('The app will now close. Reopen it to continue with the restored data.')
              : SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'This will ERASE everything currently in the app — every customer, wash, payment, and record — and replace it with "${p.basename(file.path)}". This cannot be undone.',
                        style: const TextStyle(color: DnColors.red, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'A safety copy of what is currently in the app is made automatically before restoring, in case this turns out to be the wrong file — same password.',
                        style: TextStyle(color: DnColors.muted, fontSize: 12),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: passwordController,
                        obscureText: true,
                        decoration: const InputDecoration(labelText: 'Backup password'),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: confirmTextController,
                        decoration: const InputDecoration(labelText: 'Type RESTORE to confirm'),
                        onChanged: (v) => setDialogState(() => confirmed = v == 'RESTORE'),
                      ),
                      if (error != null) ...[const SizedBox(height: 8), Text(error!, style: const TextStyle(color: DnColors.red, fontSize: 12))],
                    ],
                  ),
                ),
          actions: completed
              ? [ElevatedButton(onPressed: () => exit(0), child: const Text('OK'))]
              : [
                  TextButton(onPressed: submitting ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: DnColors.red),
                    onPressed: (submitting || !confirmed)
                        ? null
                        : () async {
                            setDialogState(() {
                              submitting = true;
                              error = null;
                            });
                            try {
                              await ref.read(backupRepositoryProvider).restoreFrom(file, password: passwordController.text);
                              setDialogState(() => completed = true);
                            } catch (e) {
                              setDialogState(() {
                                submitting = false;
                                error = 'Restore failed: $e';
                              });
                            }
                          },
                    child: submitting
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Text('Restore'),
                  ),
                ],
        ),
      ),
    );
  }
}
