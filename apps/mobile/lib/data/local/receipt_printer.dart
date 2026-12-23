import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';

import '../../core/escpos.dart';
import 'receipt_repository.dart';

class PairedPrinter {
  final String name;
  final String address;
  const PairedPrinter({required this.name, required this.address});
}

class PrinterException implements Exception {
  final String message;
  PrinterException(this.message);
  @override
  String toString() => message;
}

/// The Bluetooth side, behind an interface so tests can swap in a fake.
abstract class PrinterTransport {
  Future<bool> ensurePermission();
  Future<bool> bluetoothOn();
  Future<List<PairedPrinter>> paired();
  Future<bool> isConnected();
  Future<bool> connect(String address);
  Future<void> disconnect();
  Future<bool> write(List<int> bytes);
}

class BluetoothPrinterTransport implements PrinterTransport {
  /// Asks for Android 12+'s "Nearby devices" permission if not yet granted.
  @override
  Future<bool> ensurePermission() => PrintBluetoothThermal.isPermissionBluetoothGranted;
  @override
  Future<bool> bluetoothOn() => PrintBluetoothThermal.bluetoothEnabled;
  @override
  Future<List<PairedPrinter>> paired() async =>
      (await PrintBluetoothThermal.pairedBluetooths).map((b) => PairedPrinter(name: b.name, address: b.macAdress)).toList();
  @override
  Future<bool> isConnected() => PrintBluetoothThermal.connectionStatus;
  @override
  Future<bool> connect(String address) => PrintBluetoothThermal.connect(macPrinterAddress: address);
  @override
  Future<void> disconnect() async {
    await PrintBluetoothThermal.disconnect;
  }
  @override
  Future<bool> write(List<int> bytes) => PrintBluetoothThermal.writeBytes(bytes);
}

class ReceiptPrinter {
  final ReceiptRepository _receipts;
  final ReceiptSettingsStore _settings;
  final PrinterTransport _transport;
  String? _connectedAddress;

  ReceiptPrinter(this._receipts, this._settings, this._transport);

  Future<void> _checkReady() async {
    if (!await _transport.ensurePermission()) {
      throw PrinterException('Allow the "Nearby devices" permission for De Nest to use the printer');
    }
    if (!await _transport.bluetoothOn()) throw PrinterException('Bluetooth is off. Turn it on and try again.');
  }

  /// Printers already paired in Android's Bluetooth settings — pairing
  /// itself (PIN 0000 or 1234 on most models) happens there, not in the app.
  Future<List<PairedPrinter>> pairedPrinters() async {
    await _checkReady();
    return _transport.paired();
  }

  Future<void> _send(List<int> bytes, ReceiptSettings s) async {
    final address = s.printerAddress;
    if (address == null) throw PrinterException('No receipt printer chosen yet. Set one up in Settings.');
    await _checkReady();

    final connected = await _transport.isConnected();
    if (!connected || _connectedAddress != address) {
      if (connected) await _transport.disconnect();
      _connectedAddress = null;
      if (!await _transport.connect(address)) {
        throw PrinterException('Could not connect to ${s.printerName ?? address}. Check it is switched on and in range.');
      }
      _connectedAddress = address;
    }
    if (!await _transport.write(bytes)) {
      // The link may have dropped since the last receipt; one reconnect.
      _connectedAddress = null;
      await _transport.disconnect();
      if (!await _transport.connect(address) || !await _transport.write(bytes)) {
        throw PrinterException('The printer did not accept the receipt. Check it has paper and try again.');
      }
      _connectedAddress = address;
    }
  }

  Future<void> printWashReceipt(String washOrderId, {bool copy = false}) async {
    final s = await _settings.settings();
    final data = await _receipts.forWashOrder(washOrderId);
    await _send(buildReceiptBytes(data, s, copy: copy), s);
  }

  Future<void> printPaymentReceipt(String paymentId, {bool copy = false}) async {
    final s = await _settings.settings();
    final data = await _receipts.forPayment(paymentId);
    await _send(buildReceiptBytes(data, s, copy: copy), s);
  }

  /// A short sample, to check the printer and paper width from Settings.
  Future<void> testPrint(ReceiptSettings s) async {
    final p = EscPos(columns: s.columns);
    p.text(s.businessName, center: true, bold: true, large: true);
    p.text('Printer test', center: true);
    p.divider();
    p.row('Paper width', '${s.paperWidthMm} mm');
    p.row('This line', 'fits');
    p.divider();
    p.text('If both rows above end at the right edge, the paper width setting is correct.');
    p.cut();
    await _send(p.bytes, s);
  }
}

final printerTransportProvider = Provider<PrinterTransport>((ref) => BluetoothPrinterTransport());

final receiptPrinterProvider = Provider<ReceiptPrinter>(
  (ref) => ReceiptPrinter(ref.watch(receiptRepositoryProvider), ref.watch(receiptSettingsStoreProvider), ref.watch(printerTransportProvider)),
);
