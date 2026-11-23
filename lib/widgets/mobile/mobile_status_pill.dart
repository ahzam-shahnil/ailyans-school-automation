import 'package:flutter/material.dart';

import '../../core/theme/app_semantic_colors.dart';
import '../../core/theme/app_theme_tokens.dart';

enum MobileStatusVariant { success, warning, error, info, neutral }

class MobileStatusPill extends StatelessWidget {
  const MobileStatusPill({
    required this.label,
    required this.variant,
    super.key,
  });

  final String label;
  final MobileStatusVariant variant;

  @override
  Widget build(BuildContext context) {
    final sem = context.sem;
    final Color bg;
    final Color border;
    final Color text;

    switch (variant) {
      case MobileStatusVariant.success:
        bg = sem.success.bg;
        border = sem.success.border;
        text = sem.success.fg;
      case MobileStatusVariant.warning:
        bg = sem.warning.bg;
        border = sem.warning.border;
        text = sem.warning.fg;
      case MobileStatusVariant.error:
        bg = sem.danger.bg;
        border = sem.danger.border;
        text = sem.danger.fg;
      case MobileStatusVariant.info:
        bg = sem.info.bg;
        border = sem.info.border;
        text = sem.info.fg;
      case MobileStatusVariant.neutral:
        bg = sem.surfaceSunken;
        border = sem.borderSubtle;
        text = sem.textMuted;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: border, width: 1.0),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppTypography.label.copyWith(fontSize: 11, color: text),
      ),
    );
  }
}
