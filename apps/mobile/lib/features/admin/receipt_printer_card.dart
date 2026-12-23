import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/local/receipt_printer.dart';
import '../../data/local/receipt_repository.dart';
import '../../design_system/theme.dart';
import '../../design_system/widgets.dart';

final receiptSettingsProvider = FutureProvider.autoDispose<ReceiptSettings>((ref) => ref.watch(receiptSettingsStoreProvider).settings());

/// Settings: which Bluetooth printer, paper width, what the receipt header
/// and footer say, and whether to print automatically after each payment.
class ReceiptPrinterCard extends ConsumerWidget {
  const ReceiptPrinterCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(receiptSettingsProvider);
    return DnCard(
      child: settings.when(
        loading: () => const SizedBox(height: 48, child: Center(child: CircularProgressIndicator())),
        error: (e, _) => Text('Could not load receipt settings: $e'),
        data: (s) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Receipt printer', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text(
              s.printerAddress == null
                  ? 'No printer chosen. Pair the printer in Android Bluetooth settings first (PIN is usually 0000 or 1234), then choose it here.'
                  : '${s.printerName} · ${s.paperWidthMm} mm paper${s.autoPrint ? ' · prints automatically after payment' : ''}',
              style: const TextStyle(color: DnColors.muted, fontSize: 12),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => _choosePrinter(context, ref, s),
                  icon: const Icon(Icons.print_outlined, size: 16),
                  label: Text(s.printerAddress == null ? 'Choose printer' : 'Change printer'),
                ),
                OutlinedButton(onPressed: () => _showReceiptOptions(context, ref, s), child: const Text('Receipt options')),
                if (s.printerAddress != null) TextButton(onPressed: () => _testPrint(context, ref, s), child: const Text('Test print')),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _choosePrinter(BuildContext context, WidgetRef ref, ReceiptSettings s) async {
    final messenger = ScaffoldMessenger.of(context);
    final printer = ref.read(receiptPrinterProvider);
    final repo = ref.read(receiptSettingsStoreProvider);
    final container = ProviderScope.containerOf(context, listen: false);
    List<PairedPrinter> paired;
    try {
      paired = await printer.pairedPrinters();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$e')));
      return;
    }
    if (!context.mounted) return;
    if (paired.isEmpty) {
      messenger.showSnackBar(const SnackBar(content: Text('No paired Bluetooth devices. Pair the printer in Android Settings → Bluetooth first.')));
      return;
    }
    final chosen = await showDialog<PairedPrinter>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Choose receipt printer'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final p in paired)
                ListTile(
                  leading: Icon(
                    p.address == s.printerAddress ? Icons.check_circle : Icons.print_outlined,
                    color: p.address == s.printerAddress ? DnColors.green : null,
                  ),
                  title: Text(p.name.isEmpty ? p.address : p.name),
                  subtitle: Text(p.address),
                  onTap: () => Navigator.pop(ctx, p),
                ),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
      ),
    );
    if (chosen == null) return;
    await repo.saveSettings(s.copyWith(printerAddress: chosen.address, printerName: chosen.name.isEmpty ? chosen.address : chosen.name));
    container.invalidate(receiptSettingsProvider);
  }

  Future<void> _testPrint(BuildContext context, WidgetRef ref, ReceiptSettings s) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(receiptPrinterProvider).testPrint(s);
      messenger.showSnackBar(const SnackBar(content: Text('Test receipt sent to the printer.')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  void _showReceiptOptions(BuildContext context, WidgetRef ref, ReceiptSettings s) {
    final repo = ref.read(receiptSettingsStoreProvider);
    final container = ProviderScope.containerOf(context, listen: false);
    final nameController = TextEditingController(text: s.businessName);
    final headerController = TextEditingController(text: s.headerLines);
    final footerController = TextEditingController(text: s.footer);
    int paper = s.paperWidthMm;
    bool autoPrint = s.autoPrint;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          scrollable: true,
          title: const Text('Receipt options'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameController,
                  decoration: const InputDecoration(labelText: 'Business name (top of receipt)'),
                ),
                TextField(
                  controller: headerController,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(labelText: 'Address / phone (one per line)'),
                ),
                TextField(
                  controller: footerController,
                  decoration: const InputDecoration(labelText: 'Footer message'),
                ),
                const SizedBox(height: 16),
                const Text('Paper width', style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                SegmentedButton<int>(
                  segments: const [
                    ButtonSegment(value: 58, label: Text('58 mm')),
                    ButtonSegment(value: 80, label: Text('80 mm')),
                  ],
                  selected: {paper},
                  onSelectionChanged: (v) => setDialogState(() => paper = v.first),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Print automatically after each payment'),
                  value: autoPrint,
                  onChanged: (v) => setDialogState(() => autoPrint = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                await repo.saveSettings(
                  s.copyWith(
                    businessName: nameController.text.trim().isEmpty ? s.businessName : nameController.text.trim(),
                    headerLines: headerController.text,
                    footer: footerController.text,
                    paperWidthMm: paper,
                    autoPrint: autoPrint,
                  ),
                );
                container.invalidate(receiptSettingsProvider);
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }
}
