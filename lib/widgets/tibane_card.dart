import 'package:flutter/material.dart';

import '../theme/tibane_theme.dart';
import '../utils/context_extensions.dart';

/// A card matching the tibane.net card style
class TibaneCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final VoidCallback? onTap;
  final bool glowOnHover;

  const TibaneCard({
    super.key,
    required this.child,
    this.padding,
    this.onTap,
    this.glowOnHover = false,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.tibaneColors.card,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        splashColor: context.tibaneColors.orange.withValues(alpha: 0.08),
        highlightColor: context.tibaneColors.orange.withValues(alpha: 0.04),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: context.tibaneColors.border),
          ),
          padding: padding ?? const EdgeInsets.all(20),
          child: child,
        ),
      ),
    );
  }
}

/// Feature card with icon, title, description, and optional badge
class FeatureCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String description;
  final String? badge;
  final Color? badgeColor;
  final VoidCallback? onTap;

  const FeatureCard({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    this.badge,
    this.badgeColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return TibaneCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: context.tibaneColors.orange.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: context.tibaneColors.orange, size: 24),
              ),
              if (badge != null) ...[
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: (badgeColor ?? context.tibaneColors.cyan).withValues(
                      alpha: 0.08,
                    ),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: (badgeColor ?? context.tibaneColors.cyan)
                          .withValues(alpha: 0.15),
                    ),
                  ),
                  child: Text(
                    badge!,
                    style: context.tibaneMono(
                      fontSize: 10,
                      color: badgeColor ?? context.tibaneColors.cyan,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 16),
          Text(
            title,
            style: context.textTheme.titleMedium?.copyWith(
              color: context.tibaneColors.text,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            description,
            style: context.textTheme.bodyMedium?.copyWith(
              color: context.tibaneColors.textMuted,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

/// Stat card for displaying a label and value
class StatCard extends StatelessWidget {
  final String label;
  final String value;
  final String? subtitle;
  final IconData? icon;
  final Color? valueColor;

  /// When non-null, an info icon appears next to the label. Tap to see
  /// this text in a Tooltip (works on touch — Tooltip's tap-trigger).
  final String? tooltip;

  const StatCard({
    super.key,
    required this.label,
    required this.value,
    this.subtitle,
    this.icon,
    this.valueColor,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    return TibaneCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 14, color: context.tibaneColors.textDim),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  label.toUpperCase(),
                  style: context.tibaneMono(
                    fontSize: 10,
                    color: context.tibaneColors.textDim,
                  ),
                ),
              ),
              if (tooltip != null) ...[
                const SizedBox(width: 4),
                InfoIcon(message: tooltip!),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            style: context.textTheme.titleLarge?.copyWith(
              color: valueColor ?? context.tibaneColors.text,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle!,
              style: context.textTheme.bodySmall?.copyWith(
                color: context.tibaneColors.textMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Small info-circle icon that shows [message] in a Tooltip when tapped.
/// Drop next to a label to attach a contextual explanation that doesn't
/// take screen real estate by default.
class InfoIcon extends StatelessWidget {
  final String message;
  final double size;

  const InfoIcon({super.key, required this.message, this.size = 14});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: message,
      triggerMode: TooltipTriggerMode.tap,
      preferBelow: false,
      showDuration: const Duration(seconds: 4),
      decoration: BoxDecoration(
        color: context.tibaneColors.inset,
        border: Border.all(color: context.tibaneColors.border),
        borderRadius: BorderRadius.circular(8),
      ),
      textStyle: TextStyle(
        color: context.tibaneColors.text,
        fontSize: 12,
        height: 1.4,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      margin: const EdgeInsets.symmetric(horizontal: 16),
      child: Icon(
        Icons.info_outline,
        size: size,
        color: context.tibaneColors.textDim,
      ),
    );
  }
}
