import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/config/build_config.dart';
import 'package:school_automation/core/providers/subscription_provider.dart';
import 'package:school_automation/core/services/subscription_service.dart';
import 'package:school_automation/widgets/subscription_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({'active_tenant_id': 'test_school'});
    SubscriptionService.resetForTesting();
    BuildConfig.resetForTesting();
  });

  tearDown(() {
    SubscriptionService.resetForTesting();
    BuildConfig.resetForTesting();
  });

  Widget buildTestBanner({SubscriptionState? stateOverride}) {
    return ProviderScope(
      overrides: [
        if (stateOverride != null)
          subscriptionProvider.overrideWith(
            (ref) => SubscriptionNotifier(initialState: stateOverride),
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

    testWidgets('Hidden when BuildConfig.isAilyansEdition is true', (
      tester,
    ) async {
      BuildConfig.isAilyansEditionOverride = true;
      const state = SubscriptionState(
        status: SubscriptionStatus.expired,
        daysRemaining: 0,
      );

      await tester.pumpWidget(buildTestBanner(stateOverride: state));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Subscription Expired'), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
    });
  });

  group('SubscriptionBanner Layout & Viewport Containment (Rule 13/14)', () {
    const viewports = <Size>[
      Size(360, 800), // Compact Android
      Size(390, 844), // iPhone 12/13/14
      Size(414, 896), // iPhone XR / Max
      Size(1366, 768), // Laptop / Desktop
    ];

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

          await tester.pumpWidget(buildTestBanner(stateOverride: state));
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

          await tester.pumpWidget(buildTestBanner(stateOverride: state));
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
