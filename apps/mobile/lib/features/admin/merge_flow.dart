import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

import '../../core/cloud_config.dart';
import '../../core/session.dart';
import '../../data/local/auto_backup_service.dart';
import '../../data/local/backup_repository.dart';
import '../../data/local/cloud_backup_client.dart';
import '../../data/local/device_merge.dart';
import '../../design_system/theme.dart';
import 'auto_backup_card.dart';

final _dateFormat = DateFormat('yyyy-MM-dd HH:mm');

/// "Merge from another device": pick another device's backup (from the
/// cloud, or a file someone sent), and add its records to this device.
/// Nothing on this device is replaced — see [DeviceMergeService].
Future<void> showMergeFromAnotherDevice(BuildContext context, WidgetRef ref) async {
  final source = cloudBackupAvailable
      ? await showDialog<String>(
          context: context,
          builder: (ctx) => SimpleDialog(
            title: const Text('Merge from another device'),
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Text(
                  "Adds the other device's records to this one. Nothing here is replaced, and merging the same backup twice adds nothing.",
                  style: TextStyle(color: DnColors.muted, fontSize: 12),
                ),
              ),
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, 'cloud'),
                child: const ListTile(
                  leading: Icon(Icons.cloud_download_outlined),
                  title: Text('From the cloud'),
                  subtitle: Text("The other device's latest upload"),
                ),
              ),
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, 'file'),
                child: const ListTile(
                  leading: Icon(Icons.file_open_outlined),
                  title: Text('From a backup file'),
                  subtitle: Text('Shared by WhatsApp, Drive, email…'),
                ),
              ),
            ],
          ),
        )
      : 'file';
  if (source == null || !context.mounted) return;

  final picked = source == 'cloud' ? await _pickFromCloud(context, ref) : await _pickFile(context);
  if (picked == null || !context.mounted) return;

  await _runMerge(context, ref, picked.bytes, picked.label);
}

class _Picked {
  final Uint8List bytes;
  final String label;
  const _Picked(this.bytes, this.label);
}

Future<_Picked?> _pickFile(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final result = await FilePicker.platform.pickFiles(dialogTitle: "Choose the other device's backup file");
    final path = result?.files.single.path;
    if (path == null) return null;
    return _Picked(await File(path).readAsBytes(), p.basename(path));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Could not open the file: $e')));
    return null;
  }
}

Future<_Picked?> _pickFromCloud(BuildContext context, WidgetRef ref) async {
  final service = ref.read(autoBackupServiceProvider);
  final messenger = ScaffoldMessenger.of(context);
  final status = await service.status();
  if (!context.mounted) return null;

  String? email;
  String? password;
  if (!status.cloudReady) {
    final creds = await askCloudLogin(context, status.cloudEmail);
    if (creds == null || !context.mounted) return null;
    (email, password) = creds;
  }

  List<CloudBackupEntry> entries;
  try {
    entries = await service.listCloudBackups(email: email, password: password);
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Could not reach cloud backups: $e')));
    return null;
  }
  // Merging this device's own backup would add nothing.
  final ownFolder = status.deviceName == null ? null : AutoBackupService.folderFor(status.deviceName!);
  entries = entries.where((e) => e.folder != ownFolder).toList();
  if (!context.mounted) return null;
  if (entries.isEmpty) {
    messenger.showSnackBar(const SnackBar(content: Text('No other device has uploaded a backup yet.')));
    return null;
  }

  // Newest backup of each device first, then everything else.
  final latestPerDevice = <String, CloudBackupEntry>{};
  for (final e in entries) {
    latestPerDevice.putIfAbsent(e.folder, () => e);
  }
  final ordered = [...latestPerDevice.values, ...entries.where((e) => !latestPerDevice.values.contains(e))];

  final chosen = await showDialog<CloudBackupEntry>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('Which backup?'),
      content: SizedBox(
        width: double.maxFinite,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: ordered.length,
          itemBuilder: (context, i) {
            final e = ordered[i];
            final isLatest = latestPerDevice[e.folder] == e;
            return ListTile(
              leading: Icon(isLatest ? Icons.devices : Icons.history, color: isLatest ? DnColors.blue : DnColors.muted),
              title: Text('${e.folder.isEmpty ? 'Unnamed device' : e.folder}${isLatest ? ' — latest' : ''}'),
              subtitle: Text('${e.createdAt == null ? '' : _dateFormat.format(e.createdAt!)} · ${(e.sizeBytes / 1024).toStringAsFixed(0)} KB'),
              onTap: () => Navigator.pop(ctx, e),
            );
          },
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
    ),
  );
  if (chosen == null) return null;

  messenger.showSnackBar(SnackBar(content: Text('Downloading ${chosen.folder} backup…')));
  try {
    final bytes = await service.downloadCloudBackupBytes(chosen.path, email: email, password: password);
    messenger.hideCurrentSnackBar();
    return _Picked(bytes, chosen.path);
  } catch (e) {
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text('Download failed: $e')));
    return null;
  }
}

/// Tries this device's saved backup password first (devices that merge
/// each other share one), and asks only if that doesn't open the file.
Future<void> _runMerge(BuildContext context, WidgetRef ref, Uint8List bytes, String label) async {
  final merge = ref.read(deviceMergeServiceProvider);
  final actorId = ref.read(sessionProvider).user!.id;
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);

  String? password = await ref.read(autoBackupServiceProvider).savedBackupPassword();
  bool askedOnce = false;
  while (true) {
    if (password == null) {
      if (!context.mounted) return;
      password = await _askBackupPassword(context, wrong: askedOnce);
      if (password == null) return;
      askedOnce = true;
    }

    if (!context.mounted) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        scrollable: true,
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Expanded(child: Text('Merging records…')),
          ],
        ),
      ),
    );
    try {
      final report = await merge.mergeBackupBytes(bytes, password: password, actorId: actorId, sourceLabel: label);
      navigator.pop();
      if (context.mounted) await _showReport(context, report, label);
      return;
    } on WrongBackupPasswordException {
      navigator.pop();
      password = null; // ask (again)
    } catch (e) {
      navigator.pop();
      messenger.showSnackBar(SnackBar(content: Text('Merge failed — nothing was changed. $e'), duration: const Duration(seconds: 8)));
      return;
    }
  }
}

Future<String?> _askBackupPassword(BuildContext context, {required bool wrong}) {
  final controller = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('Backup password'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            wrong ? 'That password did not open the backup. Try again.' : "The password the other device's backups are encrypted with.",
            style: TextStyle(color: wrong ? DnColors.red : DnColors.muted, fontSize: 12),
          ),
          TextField(
            controller: controller,
            obscureText: true,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Backup password'),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        ElevatedButton(onPressed: () => controller.text.isEmpty ? null : Navigator.pop(ctx, controller.text), child: const Text('Merge')),
      ],
    ),
  );
}

Future<void> _showReport(BuildContext context, MergeReport r, String label) {
  String n(String table) => '${r.added[table] ?? 0}';
  final lines = <String>[
    if (r.nothingNew) 'Nothing new — this device already had everything in that backup.',
    if (!r.nothingNew) ...[
      'Washes added: ${n('local_wash_orders')}',
      'Payments added: ${n('local_payments')}',
      'Customers added: ${n('local_customers')}',
      'Vehicles added: ${n('local_vehicles')}',
      'Expenses added: ${n('local_expenses')}',
      'Cash counts added: ${n('local_cash_collections')}',
      'Prepaid wallet entries added: ${n('local_prepaid_wallet_ledger')}',
      if (r.washesUpdated > 0) 'Washes brought up to date: ${r.washesUpdated}',
      if (r.customersMatched > 0) 'Customers already here (matched by phone): ${r.customersMatched}',
      if (r.vehiclesMatched > 0) 'Vehicles already here (matched by registration): ${r.vehiclesMatched}',
    ],
  ];
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('Merge complete'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('From: $label', style: const TextStyle(color: DnColors.muted, fontSize: 12)),
          const SizedBox(height: 8),
          for (final l in lines) Text(l),
        ],
      ),
      actions: [ElevatedButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
    ),
  );
}
