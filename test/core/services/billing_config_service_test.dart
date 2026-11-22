import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/config/build_config.dart';
import 'package:school_automation/core/providers/subscription_provider.dart';
import 'package:school_automation/core/services/billing_config_service.dart';
import 'package:school_automation/core/services/subscription_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    BillingConfigService.resetForTesting();
    SubscriptionService.resetForTesting();
    BuildConfig.resetForTesting();
  });

  tearDown(() {
    BillingConfigService.resetForTesting();
    SubscriptionService.resetForTesting();
    BuildConfig.resetForTesting();
  });

  group('BillingConfig Model & WhatsApp Sanitizer', () {
    test('WhatsApp sanitizer strips +, spaces, and dashes cleanly for wa.me/<digits>', () {
      const config1 = BillingConfig(whatsapp: '+92 333 4449993');
      expect(config1.whatsappDigits, '923334449993');

      const config2 = BillingConfig(whatsapp: '+92-300-1234567');
      expect(config2.whatsappDigits, '923001234567');

      const config3 = BillingConfig(whatsapp: '0335 0877890');
      expect(config3.whatsappDigits, '03350877890');

      const config4 = BillingConfig(whatsapp: '+92 (335) 087-7890');
      expect(config4.whatsappDigits, '923350877890');
    });

    test('First-run offline (no cache) falls back to BuildConfig defaults', () async {
      BuildConfig.supportWhatsAppOverride = '+92 333 9998888';
      final fallback = BillingConfig.fallback();

      expect(fallback.id, 'default');
      expect(fallback.whatsapp, '+92 333 9998888');
      expect(fallback.whatsappDigits, '923339998888');
      expect(fallback.instructions, isNotEmpty);

      // Verify Service getConfig() with empty cache returns fallback
      final service = BillingConfigService.instance;
      final config = await service.getConfig();
      expect(config.whatsapp, '+92 333 9998888');
    });

    test('Serialization to/from JSON roundtrips all fields cleanly', () {
      final now = DateTime.now().toUtc();
      final config = BillingConfig(
        id: 'default',
        raastId: '03350877890',
        bankName: 'Sadapay',
        accountTitle: 'Ahzam Shahnil',
        accountNumber: '03350877890',
        iban: 'PK12SADA00000003350877890',
        easypaisa: '03334449993',
        jazzcash: '03334449993',
        whatsapp: '+92 335 0877890',
        instructions: 'Test instructions',
        updatedAt: now,
      );

      final json = config.toJson();
      final fromJson = BillingConfig.fromJson(json);

      expect(fromJson.id, 'default');
      expect(fromJson.raastId, '03350877890');
      expect(fromJson.bankName, 'Sadapay');
      expect(fromJson.accountTitle, 'Ahzam Shahnil');
      expect(fromJson.accountNumber, '03350877890');
      expect(fromJson.iban, 'PK12SADA00000003350877890');
      expect(fromJson.easypaisa, '03334449993');
      expect(fromJson.jazzcash, '03334449993');
      expect(fromJson.whatsapp, '+92 335 0877890');
      expect(fromJson.whatsappDigits, '923350877890');
      expect(fromJson.instructions, 'Test instructions');
      expect(fromJson.updatedAt, isNotNull);
    });
  });

  group('BillingConfigService Remote Fetch & SharedPreferences Caching', () {
    test('Remote fetch parses all fields and writes to SharedPreferences cache', () async {
      final service = BillingConfigService.instance;

      const remoteRecord = BillingConfig(
        id: 'default',
        raastId: '03001234567',
        bankName: 'Meezan Bank Ltd',
        accountTitle: 'ByteWave Systems',
        accountNumber: '01020304050607',
        iban: 'PK99MEZN0001020304050607',
        easypaisa: '03001234567',
        jazzcash: '03001234567',
        whatsapp: '+92 300 1234567',
        instructions: 'Transfer to Meezan Bank and send WhatsApp screenshot.',
      );

      service.fetchRemoteRunner = () async => remoteRecord;

      final result = await service.fetchRemote();
      expect(result, isNotNull);
      expect(result!.bankName, 'Meezan Bank Ltd');
      expect(result.accountNumber, '01020304050607');
      expect(result.whatsappDigits, '923001234567');

      // Verify saved in SharedPreferences cache under 'bytewave_billing_config'
      final prefs = await SharedPreferences.getInstance();
      final cachedJsonStr = prefs.getString(BillingConfigService.billingConfigPrefKey);
      expect(cachedJsonStr, isNotNull);
      final decoded = jsonDecode(cachedJsonStr!) as Map<String, dynamic>;
      expect(decoded['bank_name'], 'Meezan Bank Ltd');
      expect(decoded['account_number'], '01020304050607');
    });

    test('Offline/error falls back to cached SharedPreferences value', () async {
      final service = BillingConfigService.instance;

      // Prime cache in SharedPreferences
      const cachedRecord = BillingConfig(
        id: 'default',
        raastId: '03112223334',
        bankName: 'Habib Bank Ltd',
        accountTitle: 'Old Account',
        accountNumber: '111122223333',
        whatsapp: '+92 311 2223334',
      );
      await service.saveToCache(cachedRecord);

      // Simulate network failure on remote fetch
      service.fetchRemoteRunner = () async => null;

      final resolved = await service.refreshConfig();
      expect(resolved.bankName, 'Habib Bank Ltd');
      expect(resolved.raastId, '03112223334');
      expect(resolved.accountNumber, '111122223333');
    });

    test('Decoupled-from-expiry test: When subscription status is expired, billing_config refresh STILL executes and updates the cached config', () async {
      BuildConfig.isAilyansEditionOverride = false;
      final subService = SubscriptionService.instance;
      final billingService = BillingConfigService.instance;

      // Set subscription record to expired
      final now = DateTime.now().toUtc();
      subService.overrideRecord = SubscriptionRecord(
        schoolId: 'test_school',
        plan: 'standard',
        rawStatus: 'expired',
        expiresAt: now.subtract(const Duration(days: 30)),
      );

      expect(subService.currentStatus, SubscriptionStatus.expired);

      // Remote returns updated billing details
      const updatedBilling = BillingConfig(
        id: 'default',
        raastId: '03459998877',
        bankName: 'Nayapay',
        accountTitle: 'Updated Payee',
        accountNumber: '03459998877',
        whatsapp: '+92 345 9998877',
        instructions: 'New payment instructions for expired tenant renewal.',
      );

      bool billingFetchCalled = false;
      billingService.fetchRemoteRunner = () async {
        billingFetchCalled = true;
        return updatedBilling;
      };

      // SubscriptionNotifier triggers refresh
      final notifier = SubscriptionNotifier(
        service: subService,
        billingService: billingService,
      );

      await notifier.refreshSubscription(schoolId: 'test_school');

      // Verify billing config refresh executed despite subscription being expired
      expect(billingFetchCalled, isTrue);

      final cached = await billingService.getCachedConfig();
      expect(cached, isNotNull);
      expect(cached!.bankName, 'Nayapay');
      expect(cached.raastId, '03459998877');
      expect(cached.instructions, 'New payment instructions for expired tenant renewal.');
    });
  });
}
