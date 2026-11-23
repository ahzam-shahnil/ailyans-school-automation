import 'package:flutter/material.dart';

import '../../core/theme/app_semantic_colors.dart';
import '../../core/theme/app_theme_tokens.dart';
import 'voucher_impact_banner.dart';

/// Sticky action bar at the bottom of the voucher screen hosting the impact banner and Generate trigger.
class VoucherActionBar extends StatelessWidget {
  const VoucherActionBar({
    required this.impactState,
    required this.count,
    required this.errorText,
    required this.isGenerating,
    required this.onGenerate,
    super.key,
  });

  final VoucherImpactState impactState;
  final int count;
  final String? errorText;
  final bool isGenerating;
  final VoidCallback? onGenerate;

  @override
  Widget build(BuildContext context) {
    final sem = context.sem;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: sem.surfaceCard,
        border: Border(top: BorderSide(color: sem.borderSubtle)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 600;
          final isDisabled = onGenerate == null;

          final generateButton = SizedBox(
            height: 48,
            width: isWide ? null : double.infinity,
            child: ElevatedButton.icon(
              onPressed: isGenerating
                  ? null
                  : (isDisabled ? () {} : onGenerate),
              icon: isGenerating
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: sem.textMuted,
                      ),
                    )
                  : const Icon(Icons.play_arrow, size: 20),
              label: Text(
                isGenerating ? 'Generating...' : 'Generate',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: isDisabled
                    ? sem.surfaceSunken
                    : sem.brandPrimary,
                foregroundColor: isDisabled ? sem.textMuted : sem.onBrand,
                disabledBackgroundColor: sem.surfaceSunken,
                disabledForegroundColor: sem.textMuted,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
              ),
            ),
          );

          if (isWide) {
            return Row(
              children: [
                Expanded(
                  child: VoucherImpactBanner(
                    state: impactState,
                    count: count,
                    errorText: errorText,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                generateButton,
              ],
            );
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              VoucherImpactBanner(
                state: impactState,
                count: count,
                errorText: errorText,
              ),
              const SizedBox(height: AppSpacing.sm),
              generateButton,
            ],
          );
        },
      ),
    );
  }
}
