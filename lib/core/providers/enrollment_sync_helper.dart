import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../sync/sync_provider.dart';
import 'dashboard_metrics_provider.dart';
import 'fee_collection_provider.dart';
import 'fee_ledger_provider.dart';
import 'global_search_provider.dart';
import 'shell_metadata_provider.dart';
import 'student_list_provider.dart';
import 'student_profile_provider.dart';
import 'voucher_generation_provider.dart';

void _invalidateShared({
  required void Function(ProviderOrFamily) invalidate,
  required void Function() bumpDbDataVersion,
}) {
  bumpDbDataVersion();
  void safeInvalidate(ProviderOrFamily provider) {
    try {
      invalidate(provider);
    } catch (_) {
      // Provider not in scope — ignore.
    }
  }

  safeInvalidate(studentProfileProvider);
  safeInvalidate(studentListProvider);
  safeInvalidate(voucherGenPreviewProvider);
  safeInvalidate(voucherCohortStudentsProvider);
  safeInvalidate(unenrolledActiveStudentsCountProvider);
  safeInvalidate(globalSearchProvider);
  safeInvalidate(shellMetadataProvider);
  safeInvalidate(dashboardMetricsProvider);
  safeInvalidate(feeLedgerProvider);
  safeInvalidate(feeCollectionProvider);
}

/// Bumps [dbDataVersionProvider] and invalidates every directory, profile,
/// search, voucher, and dashboard provider derived from `Student_Class` or
/// `SchLeaving`. Safe to call from any [StateNotifier] / provider with [Ref].
void invalidateEnrollmentAndVoucherDependents(Ref ref) {
  _invalidateShared(
    invalidate: ref.invalidate,
    bumpDbDataVersion: () => ref.read(dbDataVersionProvider.notifier).state++,
  );
}

/// Widget-layer counterpart of [invalidateEnrollmentAndVoucherDependents].
void invalidateEnrollmentAndVoucherDependentsFromWidget(WidgetRef ref) {
  _invalidateShared(
    invalidate: ref.invalidate,
    bumpDbDataVersion: () => ref.read(dbDataVersionProvider.notifier).state++,
  );
}
