import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/config/build_config.dart';
import 'package:school_automation/core/utils/tenant_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    TenantStorage.resetCacheForTesting();
    BuildConfig.isAilyansEditionOverride = null;
  });

  tearDown(() {
    TenantStorage.resetCacheForTesting();
    BuildConfig.isAilyansEditionOverride = null;
  });

  group('TenantStorage.resolveActiveTenantId', () {
    test('ignores stale plain-string "default" tenant on Ailyans edition and returns "ailyans"', () async {
      BuildConfig.isAilyansEditionOverride = true;
      SharedPreferences.setMockInitialValues({
        TenantStorage.tenantKey: 'default',
      });

      final resolved = await TenantStorage.resolveActiveTenantId();
      expect(resolved, 'ailyans');
      expect(TenantStorage.resolveActiveTenantIdSync(), 'ailyans');
    });

    test('ignores stale JSON {"id":"default"} tenant on Ailyans edition and returns "ailyans"', () async {
      BuildConfig.isAilyansEditionOverride = true;
      SharedPreferences.setMockInitialValues({
        TenantStorage.tenantKey: '{"id":"default","name":"Default School"}',
      });

      final resolved = await TenantStorage.resolveActiveTenantId();
      expect(resolved, 'ailyans');
      expect(TenantStorage.resolveActiveTenantIdSync(), 'ailyans');
    });

    test('ignores stored generated/non-default tenant IDs on Ailyans edition and returns "ailyans"', () async {
      BuildConfig.isAilyansEditionOverride = true;
      SharedPreferences.setMockInitialValues({
        TenantStorage.tenantKey: 'school_mianwali_1700000000',
      });

      final resolved = await TenantStorage.resolveActiveTenantId();
      expect(resolved, 'ailyans');
      expect(TenantStorage.resolveActiveTenantIdSync(), 'ailyans');
    });

    test('ignores stored generated/non-default JSON tenant IDs on Ailyans edition and returns "ailyans"', () async {
      BuildConfig.isAilyansEditionOverride = true;
      SharedPreferences.setMockInitialValues({
        TenantStorage.tenantKey:
            '{"id":"school_lahore_1700000000","name":"Lahore Branch"}',
      });

      final resolved = await TenantStorage.resolveActiveTenantId();
      expect(resolved, 'ailyans');
      expect(TenantStorage.resolveActiveTenantIdSync(), 'ailyans');
    });

    test('resolves "default" normally on clean SaaS edition (isAilyansEdition = false)', () async {
      BuildConfig.isAilyansEditionOverride = false;
      SharedPreferences.setMockInitialValues({
        TenantStorage.tenantKey: 'default',
      });

      final resolved = await TenantStorage.resolveActiveTenantId();
      expect(resolved, 'default');
      expect(TenantStorage.resolveActiveTenantIdSync(), 'default');
    });

    test(
      'resolves JSON {"id":"default"} normally on clean SaaS edition',
      () async {
        BuildConfig.isAilyansEditionOverride = false;
        SharedPreferences.setMockInitialValues({
          TenantStorage.tenantKey: '{"id":"default"}',
        });

        final resolved = await TenantStorage.resolveActiveTenantId();
        expect(resolved, 'default');
        expect(TenantStorage.resolveActiveTenantIdSync(), 'default');
      },
    );

    test('falls back to edition default when preferences are empty', () async {
      SharedPreferences.setMockInitialValues({});

      BuildConfig.isAilyansEditionOverride = true;
      expect(await TenantStorage.resolveActiveTenantId(), 'ailyans');
      expect(TenantStorage.resolveActiveTenantIdSync(), 'ailyans');

      TenantStorage.resetCacheForTesting();
      BuildConfig.isAilyansEditionOverride = false;
      expect(await TenantStorage.resolveActiveTenantId(), 'default');
      expect(TenantStorage.resolveActiveTenantIdSync(), 'default');
    });
  });

  group('TenantStorage.setCachedTenantId & resolveActiveTenantIdSync', () {
    test('does not cache "default" on Ailyans edition and sync resolver returns "ailyans"', () {
      BuildConfig.isAilyansEditionOverride = true;
      TenantStorage.setCachedTenantId('default');
      expect(TenantStorage.resolveActiveTenantIdSync(), 'ailyans');
    });

    test('always caches "ailyans" on Ailyans edition even when given a non-ailyans ID', () {
      BuildConfig.isAilyansEditionOverride = true;
      TenantStorage.setCachedTenantId('school_rawalpindi_1700000000');
      expect(TenantStorage.resolveActiveTenantIdSync(), 'ailyans');
    });

    test('caches "default" normally on clean SaaS edition', () {
      BuildConfig.isAilyansEditionOverride = false;
      TenantStorage.setCachedTenantId('default');
      expect(TenantStorage.resolveActiveTenantIdSync(), 'default');
    });
  });
}
