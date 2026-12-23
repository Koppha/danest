import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'app/router.dart';
import 'data/local/auto_backup_service.dart';
import 'data/local/background_backup.dart';
import 'data/local/sync/cloud_sync.dart';
import 'data/local/sms_retry_timer.dart';
import 'design_system/theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Not awaited: scheduling must never hold up or break app start.
  unawaited(scheduleBackgroundBackups());
  runApp(const ProviderScope(child: DeNestApp()));
}

class DeNestApp extends ConsumerWidget {
  const DeNestApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(smsRetryTimerProvider); // keeps SMS retries moving while the app is open
    ref.watch(autoBackupTimerProvider); // hourly automatic backup + cloud upload while the app is open
    ref.watch(cloudSyncProvider); // keeps this device's data in step with the others
    final router = ref.watch(routerProvider);
    return MaterialApp.router(
      title: 'De Nest',
      debugShowCheckedModeBanner: false,
      theme: buildDnTheme(),
      routerConfig: router,
    );
  }
}
