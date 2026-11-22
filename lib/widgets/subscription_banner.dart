import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/providers/billing_config_provider.dart';
import '../core/providers/subscription_provider.dart';
import '../core/services/billing_config_service.dart';
import '../core/services/subscription_service.dart';
import '../core/theme/app_semantic_colors.dart';
import '../core/theme/app_theme_tokens.dart';
import '../core/utils/tenant_storage.dart';

/// Modal dialog detailing manual Pakistan payment methods and WhatsApp contact.
Future<void> showSubscriptionRenewalDialog(
  BuildContext context, {
  BillingConfig? config,
}) {
  final billingConfig = config ?? BillingConfigService.instance.currentConfig;
  final tenantId = TenantStorage.resolveActiveTenantIdSync();
  final message = Uri.encodeComponent(
    'Assalam-o-Alaikum, I want to renew subscription for School Tenant ID: $tenantId',
  );
  final whatsAppUrl =
      'https://wa.me/${billingConfig.whatsappDigits}?text=$message';
  final sem = context.sem;

  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: sem.surfaceCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: sem.borderSubtle),
      ),
      title: Row(
        children: [
          Icon(Icons.verified_outlined, color: sem.brandPrimary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              'ByteWave Subscription Renewal',
              style: AppTypography.h3.copyWith(color: sem.textPrimary),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Manual Pakistan Payment Instructions',
                style: AppTypography.bodySmall.copyWith(
                  fontWeight: FontWeight.w700,
                  color: sem.textPrimary,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                billingConfig.instructions != null &&
                        billingConfig.instructions!.trim().isNotEmpty
                    ? billingConfig.instructions!.trim()
                    : 'ByteWave operates on a Pakistan-first manual payment model (no credit card or recurring auto-debit required). Renewals are processed same-day by the operator.',
                style: AppTypography.bodySmall.copyWith(
                  color: sem.textSecondary,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Container(
                padding: const EdgeInsets.all(AppSpacing.sm),
                decoration: BoxDecoration(
                  color: sem.surfaceSunken,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(color: sem.borderSubtle),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildRenewalRow(sem, 'School Tenant ID', tenantId),
                    if (billingConfig.raastId != null &&
                        billingConfig.raastId!.trim().isNotEmpty) ...[
                      const SizedBox(height: 4.0),
                      _buildRenewalRow(
                        sem,
                        'Raast ID / IBFT',
                        billingConfig.raastId!.trim(),
                      ),
                    ],
                    if (billingConfig.bankName != null &&
                        billingConfig.bankName!.trim().isNotEmpty) ...[
                      const SizedBox(height: 4.0),
                      _buildRenewalRow(
                        sem,
                        (billingConfig.accountNumber != null &&
                                billingConfig.accountNumber!.trim().isNotEmpty)
                            ? 'Bank Name'
                            : 'Bank Transfer',
                        billingConfig.bankName!.trim(),
                      ),
                    ],
                    if (billingConfig.accountTitle != null &&
                        billingConfig.accountTitle!.trim().isNotEmpty) ...[
                      const SizedBox(height: 4.0),
                      _buildRenewalRow(
                        sem,
                        'Account Title',
                        billingConfig.accountTitle!.trim(),
                      ),
                    ],
                    if (billingConfig.accountNumber != null &&
                        billingConfig.accountNumber!.trim().isNotEmpty) ...[
                      const SizedBox(height: 4.0),
                      _buildRenewalRow(
                        sem,
                        'Account Number',
                        billingConfig.accountNumber!.trim(),
                      ),
                    ],
                    if (billingConfig.iban != null &&
                        billingConfig.iban!.trim().isNotEmpty) ...[
                      const SizedBox(height: 4.0),
                      _buildRenewalRow(sem, 'IBAN', billingConfig.iban!.trim()),
                    ],
                    if (billingConfig.easypaisa != null &&
                        billingConfig.easypaisa!.trim().isNotEmpty &&
                        billingConfig.easypaisa == billingConfig.jazzcash) ...[
                      const SizedBox(height: 4.0),
                      _buildRenewalRow(
                        sem,
                        'Easypaisa / JazzCash',
                        billingConfig.easypaisa!.trim(),
                      ),
                    ] else ...[
                      if (billingConfig.easypaisa != null &&
                          billingConfig.easypaisa!.trim().isNotEmpty) ...[
                        const SizedBox(height: 4.0),
                        _buildRenewalRow(
                          sem,
                          'Easypaisa',
                          billingConfig.easypaisa!.trim(),
                        ),
                      ],
                      if (billingConfig.jazzcash != null &&
                          billingConfig.jazzcash!.trim().isNotEmpty) ...[
                        const SizedBox(height: 4.0),
                        _buildRenewalRow(
                          sem,
                          'JazzCash',
                          billingConfig.jazzcash!.trim(),
                        ),
                      ],
                    ],
                    if (billingConfig.whatsapp.trim().isNotEmpty) ...[
                      const SizedBox(height: 4.0),
                      _buildRenewalRow(
                        sem,
                        'WhatsApp Support',
                        billingConfig.whatsapp.trim(),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Text(
                'Verification Step:',
                style: AppTypography.bodySmall.copyWith(
                  fontWeight: FontWeight.w700,
                  color: sem.brandPrimary,
                ),
              ),
              const SizedBox(height: 2.0),
              Text(
                'After transferring the renewal fee, share a screenshot of the payment receipt along with your School Tenant ID ($tenantId) on WhatsApp to activate cloud sync immediately.',
                style: AppTypography.bodySmall.copyWith(
                  fontSize: 11.0,
                  color: sem.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(foregroundColor: sem.textSecondary),
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Close'),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: sem.brandPrimary,
            foregroundColor: sem.onBrand,
          ),
          onPressed: () async {
            final uri = Uri.parse(whatsAppUrl);
            if (await canLaunchUrl(uri)) {
              await launchUrl(uri, mode: LaunchMode.externalApplication);
            }
          },
          icon: const Icon(Icons.chat, size: 16),
          label: const Text('Contact on WhatsApp'),
        ),
      ],
    ),
  );
}

Widget _buildRenewalRow(AppSemanticColors sem, String label, String value) {
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: 140.0,
        child: Text(
          label,
          style: AppTypography.label.copyWith(
            fontWeight: FontWeight.w600,
            color: sem.textSecondary,
          ),
        ),
      ),
      Expanded(
        child: Text(
          value,
          style: AppTypography.monospace.copyWith(
            fontSize: 11.5,
            color: sem.textPrimary,
          ),
        ),
      ),
    ],
  );
}

/// Responsive subscription warning & expiry banner mounted in AppShell.
class SubscriptionBanner extends ConsumerWidget {
  const SubscriptionBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final subState = ref.watch(subscriptionProvider);
    final billingConfig = ref.watch(billingConfigProvider);
    if (!subState.isBannerVisible) {
      return const SizedBox.shrink();
    }

    final isGrace = subState.status == SubscriptionStatus.grace;
    final sem = context.sem;
    final tone = isGrace ? sem.warning : sem.danger;
    final bgColor = tone.bg;
    final borderColor = tone.border;
    final textColor = tone.fg;
    final buttonBg = tone.solid;
    final iconData = isGrace
        ? Icons.warning_amber_rounded
        : Icons.error_outline_rounded;
    final title = isGrace
        ? 'Subscription Grace Period'
        : 'Subscription Expired';
    final message = isGrace
        ? 'Subscription grace period: ${subState.graceDaysRemaining} day${subState.graceDaysRemaining == 1 ? '' : 's'} remaining. Renew to prevent cloud sync pause.'
        : 'Subscription expired. Cloud sync paused (local data safe). Renew to resume sync.';
    final buttonText = isGrace ? 'Payment Details' : 'Renew Now';

    return Container(
      decoration: BoxDecoration(
        color: bgColor,
        border: Border(bottom: BorderSide(color: borderColor, width: 1.0)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isNarrow = constraints.maxWidth < 640;

          if (isNarrow) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(iconData, size: 20.0, color: textColor),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: AppTypography.bodySmall.copyWith(
                              color: textColor,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2.0),
                          Text(
                            message,
                            style: AppTypography.bodySmall.copyWith(
                              fontSize: 11.5,
                              color: textColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6.0),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: buttonBg,
                      foregroundColor: Colors.white,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    onPressed: () => showSubscriptionRenewalDialog(
                      context,
                      config: billingConfig,
                    ),
                    icon: const Icon(Icons.payment, size: 15),
                    label: Text(buttonText),
                  ),
                ),
              ],
            );
          }

          return Row(
            children: [
              Icon(iconData, size: 20.0, color: textColor),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Row(
                  children: [
                    Text(
                      title,
                      style: AppTypography.bodySmall.copyWith(
                        color: textColor,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 6.0),
                    Expanded(
                      child: Text(
                        message,
                        style: AppTypography.bodySmall.copyWith(
                          color: textColor,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: buttonBg,
                  foregroundColor: Colors.white,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: () => showSubscriptionRenewalDialog(
                  context,
                  config: billingConfig,
                ),
                icon: const Icon(Icons.payment, size: 15),
                label: Text(buttonText),
              ),
            ],
          );
        },
      ),
    );
  }
}
