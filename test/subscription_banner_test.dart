import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/config/build_config.dart';
import 'package:school_automation/core/providers/billing_config_provider.dart';
import 'package:school_automation/core/providers/subscription_provider.dart';
import 'package:school_automation/core/services/billing_config_service.dart';
import 'package:school_automation/core/services/subscription_service.dart';
import 'package:school_automation/widgets/subscription_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({'active_tenant_id': 'test_school'});
    SubscriptionService.resetForTesting();
    BillingConfigService.resetForTesting();
    BuildConfig.resetForTesting();
  });

  tearDown(() {
    SubscriptionService.resetForTesting();
    BillingConfigService.resetForTesting();
    BuildConfig.resetForTesting();
  });

  Widget buildTestBanner({
    SubscriptionState? stateOverride,
    BillingConfig? billingOverride,
  }) {
    return ProviderScope(
      overrides: [
        if (stateOverride != null)
          subscriptionProvider.overrideWith(
            (ref) => SubscriptionNotifier(initialState: stateOverride),
          ),
        if (billingOverride != null)
          billingConfigProvider.overrideWith(
            (ref) => BillingConfigNotifier(initialState: billingOverride),
          ),
      ],
      child: const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              SubscriptionBanner(),
              Expanded(child: SizedBox()),
            ],
          ),
        ),
      ),
    );
  }

  group('SubscriptionBanner visibility', () {
    testWidgets('Hidden when subscription status is active', (tester) async {
      BuildConfig.isAilyansEditionOverride = false;
      const state = SubscriptionState(
        status: SubscriptionStatus.active,
        daysRemaining: 25,
      );

      await tester.pumpWidget(buildTestBanner(stateOverride: state));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Subscription Grace Period'), findsNothing);
      expect(find.text('Subscription Expired'), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
    });

    testWidgets(
      'Visible when BuildConfig.isAilyansEdition is true and status is expired',
      (tester) async {
        BuildConfig.isAilyansEditionOverride = true;
        const expiredState = SubscriptionState(
          status: SubscriptionStatus.expired,
          daysRemaining: 0,
        );

        await tester.pumpWidget(buildTestBanner(stateOverride: expiredState));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Subscription Expired'), findsOneWidget);
        expect(find.widgetWithText(FilledButton, 'Renew Now'), findsOneWidget);
      },
    );

    testWidgets(
      'Visible when BuildConfig.isAilyansEdition is true and status is grace',
      (tester) async {
        BuildConfig.isAilyansEditionOverride = true;
        const graceState = SubscriptionState(
          status: SubscriptionStatus.grace,
          graceDaysRemaining: 7,
          daysRemaining: -7,
        );

        await tester.pumpWidget(buildTestBanner(stateOverride: graceState));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Subscription Grace Period'), findsOneWidget);
        expect(
          find.textContaining('7 days remaining'),
          findsOneWidget,
        );
        expect(find.widgetWithText(FilledButton, 'Payment Details'), findsOneWidget);
      },
    );
  });

  group('Dynamic BillingConfig in Subscription Renewal Dialog', () {
    testWidgets('Renders all dynamic rails when populated in BillingConfig', (
      tester,
    ) async {
      BuildConfig.isAilyansEditionOverride = false;
      const fullConfig = BillingConfig(
        id: 'default',
        raastId: '03001234567 (ByteWave)',
        bankName: 'Meezan Bank Ltd',
        accountTitle: 'ByteWave Systems',
        accountNumber: '01020304050607',
        iban: 'PK99MEZN01020304050607',
        easypaisa: '03001234567',
        jazzcash: '03001234567',
        whatsapp: '+92 300 1234567',
        instructions: 'Custom operator instructions for payment.',
      );

      const state = SubscriptionState(
        status: SubscriptionStatus.expired,
        graceDaysRemaining: 0,
      );

      await tester.pumpWidget(
        buildTestBanner(stateOverride: state, billingOverride: fullConfig),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'Renew Now'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('ByteWave Subscription Renewal'), findsOneWidget);
      expect(find.text('Custom operator instructions for payment.'), findsOneWidget);

      // Verify dynamic values
      expect(find.text('Raast ID / IBFT'), findsOneWidget);
      expect(find.text('03001234567 (ByteWave)'), findsOneWidget);

      expect(find.text('Bank Name'), findsOneWidget);
      expect(find.text('Meezan Bank Ltd'), findsOneWidget);

      expect(find.text('Account Title'), findsOneWidget);
      expect(find.text('ByteWave Systems'), findsOneWidget);

      expect(find.text('Account Number'), findsOneWidget);
      expect(find.text('01020304050607'), findsOneWidget);

      expect(find.text('IBAN'), findsOneWidget);
      expect(find.text('PK99MEZN01020304050607'), findsOneWidget);

      expect(find.text('Easypaisa / JazzCash'), findsOneWidget);
      expect(find.text('WhatsApp Support'), findsOneWidget);
      expect(find.text('+92 300 1234567'), findsOneWidget);
    });

    testWidgets('Hides empty/null payment rails cleanly (sparse BillingConfig)', (
      tester,
    ) async {
      BuildConfig.isAilyansEditionOverride = false;
      const sparseConfig = BillingConfig(
        id: 'default',
        raastId: '03350877890 (Ahzam Shahnil)',
        bankName: null,
        accountTitle: null,
        accountNumber: null,
        iban: null,
        easypaisa: null,
        jazzcash: null,
        whatsapp: '+92 335 0877890',
        instructions: null,
      );

      const state = SubscriptionState(
        status: SubscriptionStatus.grace,
        graceDaysRemaining: 10,
      );

      await tester.pumpWidget(
        buildTestBanner(stateOverride: state, billingOverride: sparseConfig),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'Payment Details'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('ByteWave Subscription Renewal'), findsOneWidget);

      // Populated rails are rendered
      expect(find.text('Raast ID / IBFT'), findsOneWidget);
      expect(find.text('03350877890 (Ahzam Shahnil)'), findsOneWidget);
      expect(find.text('WhatsApp Support'), findsOneWidget);
      expect(find.text('+92 335 0877890'), findsOneWidget);

      // Null/empty rails are completely hidden
      expect(find.text('Bank Name'), findsNothing);
      expect(find.text('Bank Transfer'), findsNothing);
      expect(find.text('Account Title'), findsNothing);
      expect(find.text('Account Number'), findsNothing);
      expect(find.text('IBAN'), findsNothing);
      expect(find.text('Easypaisa'), findsNothing);
      expect(find.text('JazzCash'), findsNothing);
      expect(find.text('Easypaisa / JazzCash'), findsNothing);
    });
  });

  group('SubscriptionBanner Layout & Viewport Containment (Rule 13/14)', () {
    const viewports = <Size>[
      Size(360, 800), // Compact Android
      Size(390, 844), // iPhone 12/13/14
      Size(414, 896), // iPhone XR / Max
      Size(1366, 768), // Laptop / Desktop
    ];

    const testBilling = BillingConfig(
      id: 'default',
      raastId: '03350877890',
      bankName: 'Sadapay',
      accountTitle: 'Ahzam Shahnil',
      accountNumber: '03350877890',
      iban: 'PK12SADA00000003350877890',
      easypaisa: '03334449993',
      jazzcash: '03334449993',
      whatsapp: '+92 335 0877890',
    );

    for (final size in viewports) {
      testWidgets(
        'Grace period banner renders within $size bounds with zero overflow',
        (tester) async {
          BuildConfig.isAilyansEditionOverride = false;
          tester.view.devicePixelRatio = 1.0;
          tester.view.physicalSize = size;

          const state = SubscriptionState(
            status: SubscriptionStatus.grace,
            graceDaysRemaining: 7,
          );

          await tester.pumpWidget(
            buildTestBanner(stateOverride: state, billingOverride: testBilling),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.text('Subscription Grace Period'), findsOneWidget);
          expect(
            find.widgetWithText(FilledButton, 'Payment Details'),
            findsOneWidget,
          );

          // Rect containment check
          final rect = tester.getRect(find.byType(SubscriptionBanner));
          expect(rect.left, greaterThanOrEqualTo(0.0));
          expect(rect.right, lessThanOrEqualTo(size.width));
          expect(rect.width, lessThanOrEqualTo(size.width));
          expect(rect.height, greaterThan(0.0));

          // Tap action opens renewal dialog cleanly without overflow
          await tester.tap(
            find.widgetWithText(FilledButton, 'Payment Details'),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.text('ByteWave Subscription Renewal'), findsOneWidget);
          expect(find.text('Raast ID / IBFT'), findsOneWidget);

          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });
        },
      );

      testWidgets(
        'Expired banner renders within $size bounds with zero overflow',
        (tester) async {
          BuildConfig.isAilyansEditionOverride = false;
          tester.view.devicePixelRatio = 1.0;
          tester.view.physicalSize = size;

          const state = SubscriptionState(
            status: SubscriptionStatus.expired,
            graceDaysRemaining: 0,
          );

          await tester.pumpWidget(
            buildTestBanner(stateOverride: state, billingOverride: testBilling),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.text('Subscription Expired'), findsOneWidget);
          expect(
            find.widgetWithText(FilledButton, 'Renew Now'),
            findsOneWidget,
          );

          // Rect containment check
          final rect = tester.getRect(find.byType(SubscriptionBanner));
          expect(rect.left, greaterThanOrEqualTo(0.0));
          expect(rect.right, lessThanOrEqualTo(size.width));
          expect(rect.width, lessThanOrEqualTo(size.width));
          expect(rect.height, greaterThan(0.0));

          // Tap action opens renewal dialog cleanly without overflow
          await tester.tap(find.widgetWithText(FilledButton, 'Renew Now'));
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.text('ByteWave Subscription Renewal'), findsOneWidget);
          expect(find.text('Raast ID / IBFT'), findsOneWidget);

          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });
        },
      );
    }
  });
}
