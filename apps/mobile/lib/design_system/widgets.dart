import 'package:flutter/material.dart';

import 'theme.dart';

class DnStatusPill extends StatelessWidget {
  final String status;
  const DnStatusPill({super.key, required this.status});

  @override
  Widget build(BuildContext context) {
    final s = DnStatus.forWashStatus(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(color: s.background, borderRadius: BorderRadius.circular(999)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: s.color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            s.label,
            style: TextStyle(color: s.color, fontWeight: FontWeight.w600, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

/// The five-car-badge monthly loyalty meter, matching the reference UI.
class DnLoyaltyMeter extends StatelessWidget {
  final int count;
  final double size;
  const DnLoyaltyMeter({super.key, required this.count, this.size = 28});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(5, (i) {
        final filled = i < count;
        return Padding(
          padding: const EdgeInsets.only(right: 4),
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: filled ? DnColors.blue : Colors.white,
              border: Border.all(color: filled ? DnColors.blue : const Color(0xFFD7DEE8), width: 1.5),
            ),
            child: Icon(Icons.directions_car, size: size * 0.55, color: filled ? Colors.white : const Color(0xFFB9C4D2)),
          ),
        );
      }),
    );
  }
}

/// Always fills the width its parent offers rather than sizing to its own
/// content — a Card sizes to content by default, so two DnCards with
/// different amounts of text would otherwise end up different widths any
/// time they sit in a Column that doesn't force CrossAxisAlignment.stretch
/// (most of them don't). Sitting inside an Expanded/Flexible (a Row column,
/// a grid cell) still constrains it to that share of the space as normal.
class DnCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  const DnCard({super.key, required this.child, this.padding = const EdgeInsets.all(16)});

  @override
  Widget build(BuildContext context) {
    // Still a Card (themed in buildDnTheme), with a soft shadow behind it.
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), boxShadow: dnShadow),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

class DnEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String hint;
  const DnEmptyState({super.key, required this.icon, required this.title, required this.hint});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 24),
      child: Column(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: const BoxDecoration(color: DnColors.blueSoft, shape: BoxShape.circle),
            child: Icon(icon, size: 28, color: DnColors.blue),
          ),
          const SizedBox(height: 14),
          Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 4),
          Text(
            hint,
            style: const TextStyle(color: DnColors.muted, fontSize: 13),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

/// A compact figure tile: tinted icon, big number, small label.
class DnKpi extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color tint;
  final Color iconColor;
  const DnKpi({super.key, required this.icon, required this.label, required this.value, required this.tint, required this.iconColor});

  @override
  Widget build(BuildContext context) {
    return DnCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: tint, borderRadius: BorderRadius.circular(12)),
            child: Icon(icon, color: iconColor, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    value,
                    style: const TextStyle(color: DnColors.ink, fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -0.5),
                  ),
                ),
                Text(
                  label,
                  style: const TextStyle(color: DnColors.muted, fontSize: 12),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Page title with an optional subtitle and trailing action.
class DnPageHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? action;
  const DnPageHeader({super.key, required this.title, this.subtitle, this.action});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: -0.6),
                overflow: TextOverflow.ellipsis,
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle!,
                  style: const TextStyle(color: DnColors.muted, fontSize: 13),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        ),
        if (action != null) ...[const SizedBox(width: 12), action!],
      ],
    );
  }
}
