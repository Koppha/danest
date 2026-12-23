import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../data/local/auto_backup_service.dart';
import '../../data/local/cloud_backup_client.dart';
import '../../data/local/sync/cloud_sync.dart';
import '../../design_system/theme.dart';
import '../../design_system/widgets.dart';
import 'backups_screen.dart' show backupHistoryProvider;

final _dateFormat = DateFormat('yyyy-MM-dd HH:mm');

final autoBackupStatusProvider = FutureProvider.autoDispose<AutoBackupStatus>((ref) => ref.watch(autoBackupServiceProvider).status());

String _when(DateTime? t) => t == null ? 'never' : _dateFormat.format(t.toLocal());

/// Status of automatic backups and the cloud copy, with the setup dialog.
/// Shown to the owner only (see BackupsScreen).
class AutoBackupCard extends ConsumerWidget {
  const AutoBackupCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(autoBackupStatusProvider);
    return DnCard(
      child: status.when(
        loading: () => const SizedBox(height: 48, child: Center(child: CircularProgressIndicator())),
        error: (e, _) => Text('Could not load automatic backup settings: $e'),
        data: (s) {
          final on = s.enabled && s.hasBackupPassword;
          final String cloudLine;
          if (!s.cloudAvailable) {
            cloudLine = 'Cloud copy: not set up in this build of the app';
          } else if (s.cloudReady) {
            // The account email is deliberately never shown: the owner's login
            // shouldn't be visible to whoever uses the device.
            cloudLine = 'Cloud copy: "${s.deviceName}" · connected · last upload ${_when(s.lastCloudUploadAt)}';
          } else {
            cloudLine = 'Cloud copy: not connected — backups stay on this device only';
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(on ? Icons.schedule : Icons.schedule_outlined, color: on ? DnColors.green : DnColors.muted),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(on ? 'Automatic backups: on (hourly)' : 'Automatic backups: off', style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text('Last backup: ${_when(s.lastBackupAt)}', style: const TextStyle(color: DnColors.muted, fontSize: 12)),
                    Text(cloudLine, style: const TextStyle(color: DnColors.muted, fontSize: 12)),
                    if (s.lastError != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Problem (${_when(s.lastErrorAt)}): ${s.lastError}',
                        style: const TextStyle(color: DnColors.red, fontSize: 12),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              TextButton(onPressed: () => _showSetupDialog(context, ref, s), child: const Text('Set up')),
            ],
          );
        },
      ),
    );
  }

  void _showSetupDialog(BuildContext context, WidgetRef ref, AutoBackupStatus s) {
    final service = ref.read(autoBackupServiceProvider);
    // Outlives this card, unlike `ref` — the first backup below runs after
    // the dialog has closed.
    final container = ProviderScope.containerOf(context, listen: false);
    final passwordController = TextEditingController();
    final confirmController = TextEditingController();
    // Never pre-filled, so the saved account email is not revealed.
    final emailController = TextEditingController();
    final cloudPasswordController = TextEditingController();
    final deviceNameController = TextEditingController(text: s.deviceName ?? '');
    bool enabled = s.enabled;
    // A connected account stays as it is unless "Change account" is tapped.
    bool changingAccount = !s.cloudReady;
    bool saving = false;
    String? error;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          scrollable: true,
          title: const Text('Automatic backups'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Back up automatically every hour'),
                  subtitle: const Text('Runs even when the app is closed. Keeps the newest 24 on this device.', style: TextStyle(fontSize: 12)),
                  value: enabled,
                  onChanged: saving ? null : (v) => setDialogState(() => enabled = v),
                ),
                const SizedBox(height: 8),
                const Text('Backup password', style: TextStyle(fontWeight: FontWeight.w600)),
                Text(
                  s.hasBackupPassword
                      ? 'Saved on this device. Leave blank to keep it. You need it to restore — write it down somewhere safe.'
                      : 'Used to encrypt every automatic backup. You need it to restore — write it down somewhere safe.',
                  style: const TextStyle(color: DnColors.muted, fontSize: 12),
                ),
                TextField(
                  controller: passwordController,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Backup password'),
                ),
                TextField(
                  controller: confirmController,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Confirm backup password'),
                ),
                if (service.cloudAvailable) ...[
                  const SizedBox(height: 16),
                  const Text('Cloud copy (Supabase)', style: TextStyle(fontWeight: FontWeight.w600)),
                  const Text(
                    'Each backup is also uploaded, already encrypted, so it survives a lost or broken device and the admin can merge it. The newest 72 per device are kept. To stop uploading, change the account and leave the email blank.',
                    style: TextStyle(color: DnColors.muted, fontSize: 12),
                  ),
                  TextField(
                    controller: deviceNameController,
                    decoration: const InputDecoration(labelText: "This device's name (e.g. Counter, Admin)"),
                  ),
                  if (!changingAccount)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        children: [
                          const Icon(Icons.verified_user_outlined, size: 18, color: DnColors.green),
                          const SizedBox(width: 8),
                          const Expanded(child: Text('Cloud account connected')),
                          TextButton(
                            onPressed: saving ? null : () => setDialogState(() => changingAccount = true),
                            child: const Text('Change account'),
                          ),
                        ],
                      ),
                    )
                  else ...[
                    TextField(
                      controller: emailController,
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      decoration: const InputDecoration(labelText: 'Cloud backup email'),
                    ),
                    TextField(
                      controller: cloudPasswordController,
                      obscureText: true,
                      decoration: const InputDecoration(labelText: 'Cloud backup password'),
                    ),
                  ],
                ],
                if (error != null) ...[const SizedBox(height: 8), Text(error!, style: const TextStyle(color: DnColors.red, fontSize: 12))],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      final password = passwordController.text;
                      if (password.isNotEmpty && password.length < 8) {
                        setDialogState(() => error = 'Backup password must be at least 8 characters');
                        return;
                      }
                      if (password != confirmController.text) {
                        setDialogState(() => error = 'Backup passwords do not match');
                        return;
                      }
                      final cloudPassword = cloudPasswordController.text;
                      setDialogState(() {
                        saving = true;
                        error = null;
                      });
                      try {
                        await service.configure(
                          enabled: enabled,
                          backupPassword: password.isEmpty ? null : password,
                          // null keeps the connected account untouched.
                          cloudEmail: service.cloudAvailable && changingAccount ? emailController.text : null,
                          cloudPassword: cloudPassword.isEmpty ? null : cloudPassword,
                          deviceName: deviceNameController.text.trim().isEmpty ? null : deviceNameController.text.trim(),
                        );
                        container.invalidate(autoBackupStatusProvider);
                        // The same login connects cloud sync.
                        container.invalidate(cloudSyncOnProvider);
                        unawaited(container.read(cloudSyncProvider).reconnect());
                        if (ctx.mounted) Navigator.pop(ctx);
                        // Don't wait an hour for the first one.
                        if (enabled) {
                          await service.runIfDue();
                          container.invalidate(autoBackupStatusProvider);
                          container.invalidate(backupHistoryProvider);
                        }
                      } catch (e) {
                        if (ctx.mounted) {
                          setDialogState(() {
                            saving = false;
                            error = e is StateError ? e.message : e.toString();
                          });
                        }
                      }
                    },
              child: saving ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Lists the backups in the Supabase bucket and downloads the chosen one,
/// then hands it to [onDownloaded] (the normal restore confirmation). On a
/// new device nothing is saved yet, so it asks for the cloud login first.
Future<void> showRestoreFromCloud(BuildContext context, WidgetRef ref, void Function(File file) onDownloaded) async {
  final service = ref.read(autoBackupServiceProvider);
  final status = await service.status();
  if (!context.mounted) return;

  String? email;
  String? password;
  if (!status.cloudReady) {
    final creds = await askCloudLogin(context, status.cloudEmail);
    if (creds == null || !context.mounted) return;
    (email, password) = creds;
  }

  final messenger = ScaffoldMessenger.of(context);
  List<CloudBackupEntry> entries;
  try {
    entries = await service.listCloudBackups(email: email, password: password);
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Could not reach cloud backups: $e')));
    return;
  }
  if (!context.mounted) return;
  if (entries.isEmpty) {
    messenger.showSnackBar(const SnackBar(content: Text('There are no backups in the cloud yet.')));
    return;
  }

  final chosen = await showDialog<CloudBackupEntry>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('Restore from cloud'),
      content: SizedBox(
        width: double.maxFinite,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: entries.length,
          itemBuilder: (context, i) {
            final e = entries[i];
            return ListTile(
              leading: const Icon(Icons.cloud_outlined),
              title: Text(e.folder.isEmpty ? e.name : '${e.folder} · ${e.name}'),
              subtitle: Text('${_when(e.createdAt)} · ${(e.sizeBytes / 1024).toStringAsFixed(0)} KB'),
              onTap: () => Navigator.pop(ctx, e),
            );
          },
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
    ),
  );
  if (chosen == null || !context.mounted) return;

  messenger.showSnackBar(SnackBar(content: Text('Downloading ${chosen.name}…')));
  try {
    final file = await service.downloadCloudBackup(chosen.path, email: email, password: password);
    messenger.hideCurrentSnackBar();
    if (context.mounted) onDownloaded(file);
  } catch (e) {
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text('Download failed: $e')));
  }
}

Future<(String, String)?> askCloudLogin(BuildContext context, String? savedEmail) {
  // Not pre-filled with [savedEmail]: the account email stays hidden.
  final emailController = TextEditingController();
  final passwordController = TextEditingController();
  return showDialog<(String, String)>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('Cloud backup login'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'The cloud backup account email and password (not the backup password — that comes next).',
            style: TextStyle(color: DnColors.muted, fontSize: 12),
          ),
          TextField(
            controller: emailController,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Cloud backup email'),
          ),
          TextField(
            controller: passwordController,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Cloud backup password'),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        ElevatedButton(
          onPressed: () {
            final email = emailController.text.trim();
            if (email.isEmpty || passwordController.text.isEmpty) return;
            Navigator.pop(ctx, (email, passwordController.text));
          },
          child: const Text('Continue'),
        ),
      ],
    ),
  );
}
