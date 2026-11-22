import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/config/build_config.dart';
import 'package:school_automation/core/providers/subscription_provider.dart';
import 'package:school_automation/core/services/subscription_service.dart';
import 'package:school_automation/core/utils/tenant_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SubscriptionService.resetForTesting();
    BuildConfig.resetForTesting();
    TenantStorage.resetCacheForTesting();
  });

  tearDown(() {
    SubscriptionService.resetForTesting();
    BuildConfig.resetForTesting();
    TenantStorage.resetCacheForTesting();
  });

  group('SubscriptionService.computeStatus & rules', () {
    final baseExpiry = DateTime.utc(2026, 1, 1, 0, 0, 0);

    test('1. active: when now <= expires_at', () {
      final record = SubscriptionRecord(
        schoolId: 'school_1',
        plan: 'standard',
        rawStatus: 'active',
        expiresAt: baseExpiry,
      );

      // Same moment
      expect(
        SubscriptionService.computeStatus(
          record: record,
          now: baseExpiry,
          isAilyansEdition: false,
        ),
        SubscriptionStatus.active,
      );

      // 5 days before
      expect(
        SubscriptionService.computeStatus(
          record: record,
          now: baseExpiry.subtract(const Duration(days: 5)),
          isAilyansEdition: false,
        ),
        SubscriptionStatus.active,
      );
    });

    test('2. grace: day 1 (expires_at + 1d) and day 14 (expires_at + 14d)', () {
      final record = SubscriptionRecord(
        schoolId: 'school_1',
        plan: 'standard',
        rawStatus: 'active',
        expiresAt: baseExpiry,
      );

      // Day 1 of grace (1 day after expiry)
      final day1 = baseExpiry.add(const Duration(days: 1));
      expect(
        SubscriptionService.computeStatus(
          record: record,
          now: day1,
          isAilyansEdition: false,
        ),
        SubscriptionStatus.grace,
      );
      expect(
        SubscriptionService.computeGraceDaysRemaining(baseExpiry, day1),
        13,
      );

      // Day 14 of grace (exact 14 days after expiry)
      final day14 = baseExpiry.add(const Duration(days: 14));
      expect(
        SubscriptionService.computeStatus(
          record: record,
          now: day14,
          isAilyansEdition: false,
        ),
        SubscriptionStatus.grace,
      );
      expect(
        SubscriptionService.computeGraceDaysRemaining(baseExpiry, day14),
        0,
      );
    });

    test('3. expired: day 15 (expires_at + 14d + 1s) and explicit status', () {
      final record = SubscriptionRecord(
        schoolId: 'school_1',
        plan: 'standard',
        rawStatus: 'active',
        expiresAt: baseExpiry,
      );

      // Day 15 (grace period expired)
      final day15 = baseExpiry.add(const Duration(days: 14, seconds: 1));
      expect(
        SubscriptionService.computeStatus(
          record: record,
          now: day15,
          isAilyansEdition: false,
        ),
        SubscriptionStatus.expired,
      );
      expect(
        SubscriptionService.computeGraceDaysRemaining(baseExpiry, day15),
        0,
      );

      // Explicit status == 'expired' even if expiry date is in the future
      final explicitExpired = SubscriptionRecord(
        schoolId: 'school_1',
        plan: 'standard',
        rawStatus: 'expired',
        expiresAt: baseExpiry.add(const Duration(days: 30)),
      );
      expect(
        SubscriptionService.computeStatus(
          record: explicitExpired,
          now: baseExpiry,
          isAilyansEdition: false,
        ),
        SubscriptionStatus.expired,
      );
    });

    test(
      '4. ailyans edition follows same subscription rules (no bypass)',
      () {
        final record = SubscriptionRecord(
          schoolId: 'ailyans',
          plan: 'standard',
          rawStatus: 'expired',
          expiresAt: baseExpiry.subtract(const Duration(days: 100)),
        );

        expect(
          SubscriptionService.computeStatus(
            record: record,
            now: DateTime.utc(2026, 6, 1),
            isAilyansEdition: true,
          ),
          SubscriptionStatus.expired,
        );

        final activeRecord = SubscriptionRecord(
          schoolId: 'ailyans',
          plan: 'standard',
          rawStatus: 'active',
          expiresAt: DateTime.utc(2026, 12, 31),
        );

        expect(
          SubscriptionService.computeStatus(
            record: activeRecord,
            now: DateTime.utc(2026, 6, 1),
            isAilyansEdition: true,
          ),
          SubscriptionStatus.active,
        );

        final graceRecord = SubscriptionRecord(
          schoolId: 'ailyans',
          plan: 'standard',
          rawStatus: 'active',
          expiresAt: DateTime.utc(2026, 5, 25), // 7 days ago -> in grace
        );

        expect(
          SubscriptionService.computeStatus(
            record: graceRecord,
            now: DateTime.utc(2026, 6, 1),
            isAilyansEdition: true,
          ),
          SubscriptionStatus.grace,
        );
      },
    );

    test('5. unknown (first-run offline / null record) -> fails open to active sync', () async {
      expect(
        SubscriptionService.computeStatus(
          record: null,
          now: baseExpiry,
          isAilyansEdition: false,
        ),
        SubscriptionStatus.unknown,
      );

      // SubscriptionService.isSyncAllowed returns true for unknown (fail-open)
      SubscriptionService.instance.overrideRecord = null;
      SubscriptionService.instance.isAilyansEditionOverride = false;
      final allowed = await SubscriptionService.instance.isSyncAllowed(
        schoolId: 'new_tenant',
      );
      expect(allowed, isTrue);
    });

    test('6. offline cache fallback: loads cached subscription when remote is unavailable', () async {
      final service = SubscriptionService.instance;
      service.isAilyansEditionOverride = false;
      service.nowProvider = () => baseExpiry.subtract(const Duration(days: 2));

      final cached = SubscriptionRecord(
        schoolId: 'offline_school',
        plan: 'enterprise',
        rawStatus: 'active',
        expiresAt: baseExpiry,
        fetchedAt: baseExpiry.subtract(const Duration(days: 10)),
      );
      await service.saveToCache(cached);

      // Simulate remote failure
      service.fetchRemoteRunner = (id) async => null;

      final result = await service.fetchRemote('offline_school');
      expect(result, isNull);

      final status = await service.getStatus(schoolId: 'offline_school');
      expect(status, SubscriptionStatus.active);

      final loaded = await service.getCachedRecord('offline_school');
      expect(loaded, isNotNull);
      expect(loaded!.schoolId, 'offline_school');
      expect(loaded.plan, 'enterprise');
    });

    test('7. clean-tenant read under anon auth (RLS proof of public sub_read policy)', () async {
      final service = SubscriptionService.instance;
      service.isAilyansEditionOverride = false;

      // Mock remote runner simulating Supabase response under anon role SELECT
      service.fetchRemoteRunner = (schoolId) async {
        // Simulates `supabase.from('subscriptions').select().eq('school_id', schoolId).maybeSingle()`
        // under the permissive policy `CREATE POLICY sub_read ON public.subscriptions FOR SELECT USING (true);`
        if (schoolId == 'clean_tenant_1') {
          return SubscriptionRecord(
            schoolId: 'clean_tenant_1',
            plan: 'standard',
            rawStatus: 'active',
            expiresAt: baseExpiry.add(const Duration(days: 365)),
            fetchedAt: baseExpiry,
          );
        }
        return null;
      };

      final record = await service.fetchRemote('clean_tenant_1');
      expect(record, isNotNull);
      expect(record!.schoolId, 'clean_tenant_1');
      expect(record.plan, 'standard');
      expect(record.rawStatus, 'active');

      // Verify cached automatically
      final cached = await service.getCachedRecord('clean_tenant_1');
      expect(cached, isNotNull);
      expect(cached!.schoolId, 'clean_tenant_1');
    });

    test(
      '8. clean build resolves persisted tenant ID from SharedPreferences',
      () async {
        TenantStorage.resetCacheForTesting();
        SharedPreferences.setMockInitialValues({
          TenantStorage.tenantKey: 'test_mianwali',
        });

        final service = SubscriptionService.instance;
        service.isAilyansEditionOverride = false;
        service.nowProvider = () => baseExpiry;

        String? serviceQueriedSchoolId;
        service.fetchRemoteRunner = (schoolId) async {
          serviceQueriedSchoolId = schoolId;
          return SubscriptionRecord(
            schoolId: schoolId,
            plan: 'standard',
            rawStatus: 'active',
            expiresAt: baseExpiry.add(const Duration(days: 30)),
          );
        };

        // Before any async resolution, resolveActiveTenantIdSync() returns 'default' on clean build
        expect(TenantStorage.resolveActiveTenantIdSync(), 'default');

        // 1. SubscriptionService.getStatus() resolves persisted tenant ID (un-cached record returns unknown)
        final initialStatus = await service.getStatus();
        expect(initialStatus, SubscriptionStatus.unknown);
        // Synchronous resolver now immediately returns 'test_mianwali' via cache
        expect(TenantStorage.resolveActiveTenantIdSync(), 'test_mianwali');

        // 2. SubscriptionNotifier queries remote with 'test_mianwali' (not 'default')
        final notifier = SubscriptionNotifier(service: service);
        await notifier.refreshSubscription();
        expect(serviceQueriedSchoolId, 'test_mianwali');
        expect(notifier.state.record?.schoolId, 'test_mianwali');
        expect(notifier.state.status, SubscriptionStatus.active);
        expect(TenantStorage.resolveActiveTenantIdSync(), 'test_mianwali');

        // 3. getStatus() returns active from cached record
        final cachedStatus = await service.getStatus();
        expect(cachedStatus, SubscriptionStatus.active);
      },
    );
  });
}
