import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/money.dart';
import '../../data/local/reports_repository.dart';
import '../../data/local/wash_orders_repository.dart';
import '../../data/models/models.dart';
import '../../design_system/theme.dart';
import '../../design_system/widgets.dart';

final queueProvider = FutureProvider.autoDispose<List<WashOrder>>((ref) => ref.watch(washOrdersRepositoryProvider).queue());

final dashboardSummaryProvider = FutureProvider.autoDispose<ReportsSummary>((ref) {
  final now = DateTime.now();
  final startOfDay = DateTime(now.year, now.month, now.day);
  return ref.watch(reportsRepositoryProvider).summary(from: startOfDay, to: now);
});

String _greeting(DateTime now) => now.hour < 12 ? 'Good morning' : (now.hour < 17 ? 'Good afternoon' : 'Good evening');

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queue = ref.watch(queueProvider);
    final summary = ref.watch(dashboardSummaryProvider);
    final now = DateTime.now();
    final carsOnSite = queue.valueOrNull?.length ?? 0;
    final takenToday = summary.valueOrNull?.totalSales;

    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(queueProvider);
        ref.invalidate(dashboardSummaryProvider);
      },
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DnPageHeader(
              title: 'Dashboard',
              subtitle: '${_greeting(now)} · ${DateFormat('EEE d MMM').format(now)}',
              action: ElevatedButton.icon(onPressed: () => context.go('/new-wash'), icon: const Icon(Icons.add, size: 18), label: const Text('New wash')),
            ),
            const SizedBox(height: 20),
            _TakenTodayHero(value: takenToday != null ? 'M${formatMoney(takenToday)}' : '—', completed: summary.valueOrNull?.totalCompletedWashes),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: DnKpi(icon: Icons.directions_car, label: 'Cars on site', value: '$carsOnSite', tint: DnColors.blueSoft, iconColor: DnColors.blue),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: DnKpi(
                    icon: Icons.card_giftcard,
                    label: 'Free washes',
                    value: '${summary.valueOrNull?.totalFreeWashes ?? '—'}',
                    tint: DnColors.purpleSoft,
                    iconColor: const Color(0xFF7C4DEB),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                const Text('On the floor', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 17)),
                const SizedBox(width: 8),
                if (carsOnSite > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(color: DnColors.blueSoft, borderRadius: BorderRadius.circular(999)),
                    child: Text(
                      '$carsOnSite',
                      style: const TextStyle(color: DnColors.blue, fontWeight: FontWeight.w700, fontSize: 12),
                    ),
                  ),
                const Spacer(),
                if (carsOnSite > 0) TextButton(onPressed: () => context.go('/queue'), child: const Text('View queue')),
              ],
            ),
            const SizedBox(height: 8),
            DnCard(
              padding: EdgeInsets.zero,
              child: queue.when(
                data: (orders) {
                  if (orders.isEmpty) {
                    return const DnEmptyState(icon: Icons.directions_car, title: 'The bay is clear', hint: 'Start a wash to put a car in the queue.');
                  }
                  return Column(
                    children: [
                      for (var i = 0; i < orders.length; i++) ...[
                        if (i > 0) const Divider(indent: 72),
                        ListTile(
                          onTap: () => context.go('/queue'),
                          leading: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(color: DnColors.blueSoft, borderRadius: BorderRadius.circular(12)),
                            child: const Icon(Icons.directions_car, color: DnColors.blue, size: 20),
                          ),
                          title: Text(orders[i].vehicle?.regNumberDisplay ?? '—', style: const TextStyle(fontWeight: FontWeight.w700)),
                          subtitle: Text('M${formatMoney(orders[i].totalAmount)}', style: const TextStyle(color: DnColors.muted)),
                          trailing: DnStatusPill(status: orders[i].status),
                        ),
                      ],
                    ],
                  );
                },
                loading: () => const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (e, _) => Padding(padding: const EdgeInsets.all(20), child: Text('Could not load the queue: $e')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Today's takings as the headline figure, on the brand gradient.
class _TakenTodayHero extends StatelessWidget {
  final String value;
  final int? completed;
  const _TakenTodayHero({required this.value, required this.completed});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(gradient: dnHeroGradient, borderRadius: BorderRadius.circular(20), boxShadow: dnShadow),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Taken today',
                  style: TextStyle(color: Color(0xFFB4C6DE), fontSize: 13, fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 6),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    value,
                    style: const TextStyle(color: Colors.white, fontSize: 34, fontWeight: FontWeight.w800, letterSpacing: -1),
                  ),
                ),
                if (completed != null) ...[
                  const SizedBox(height: 4),
                  Text('$completed ${completed == 1 ? 'wash' : 'washes'} completed', style: const TextStyle(color: Color(0xFFB4C6DE), fontSize: 12)),
                ],
              ],
            ),
          ),
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(16)),
            child: const Icon(Icons.payments_outlined, color: Colors.white, size: 26),
          ),
        ],
      ),
    );
  }
}
