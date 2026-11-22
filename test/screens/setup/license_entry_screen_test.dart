import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/config/build_config.dart';
import 'package:school_automation/core/providers/billing_config_provider.dart';
import 'package:school_automation/core/services/billing_config_service.dart';
import 'package:school_automation/screens/setup/license_entry_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/url_launcher');
  final List<MethodCall> log = <MethodCall>[];
  bool launchResult = true;

  setUp(() async {
    log.clear();
    launchResult = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
          log.add(methodCall);
          if (methodCall.method == 'canLaunch') {
            return true;
          }
          if (methodCall.method == 'launch') {
            return launchResult;
          }
          return null;
        });

    SharedPreferences.setMockInitialValues({});
    BillingConfigService.resetForTesting();
    BuildConfig.resetForTesting();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    BillingConfigService.resetForTesting();
    BuildConfig.resetForTesting();
  });

  Widget buildTestScreen({BillingConfig? billingConfig}) {
    return ProviderScope(
      overrides: [
        if (billingConfig != null)
          billingConfigProvider.overrideWith(
            (ref) => BillingConfigNotifier(initialState: billingConfig),
          ),
      ],
      child: const MaterialApp(
        home: LicenseEntryScreen(),
      ),
    );
  }

  group('LicenseEntryScreen Contact ByteWave via WhatsApp', () {
    testWidgets('Shows offline prompt SnackBar when WhatsApp number is empty', (
      tester,
    ) async {
      BuildConfig.isAilyansEditionOverride = false;
      const emptyConfig = BillingConfig(
        id: 'default',
        whatsapp: '',
      );

      await tester.pumpWidget(buildTestScreen(billingConfig: emptyConfig));
      await tester.pumpAndSettle();

      final contactButton = find.text("Don't have a key? Contact ByteWave");
      expect(contactButton, findsOneWidget);

      await tester.tap(contactButton);
      await tester.pump();

      expect(
        find.text('Connect to the internet to load ByteWave support contact.'),
        findsOneWidget,
      );
      expect(log, isEmpty);
    });

    testWidgets('Tapping Contact button launches WhatsApp URL with pre-filled message', (
      tester,
    ) async {
      BuildConfig.isAilyansEditionOverride = false;
      launchResult = true;
      const liveConfig = BillingConfig(
        id: 'default',
        whatsapp: '+92 335 0877890',
      );

      await tester.pumpWidget(buildTestScreen(billingConfig: liveConfig));
      await tester.pumpAndSettle();

      final contactButton = find.text("Don't have a key? Contact ByteWave");
      expect(contactButton, findsOneWidget);

      await tester.tap(contactButton);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final launchCall = log.firstWhere((c) => c.method == 'launch');
      expect(
        launchCall.arguments['url'],
        'https://wa.me/923350877890?text=Hi%20ByteWave%2C%20I%20need%20a%20school%20license%20key.',
      );
    });

    testWidgets('Falls back to SnackBar if launchUrl returns false', (
      tester,
    ) async {
      BuildConfig.isAilyansEditionOverride = false;
      launchResult = false;
      const liveConfig = BillingConfig(
        id: 'default',
        whatsapp: '+92 335 0877890',
      );

      await tester.pumpWidget(buildTestScreen(billingConfig: liveConfig));
      await tester.pumpAndSettle();

      final contactButton = find.text("Don't have a key? Contact ByteWave");
      expect(contactButton, findsOneWidget);

      await tester.tap(contactButton);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.text('Contact ByteWave on WhatsApp: +92 335 0877890'),
        findsOneWidget,
      );
    });

    for (final size in const [
      Size(360, 800),
      Size(390, 844),
      Size(414, 896),
      Size(1366, 768),
    ]) {
      testWidgets('Renders with zero overflow at $size', (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = size;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const liveConfig = BillingConfig(
          id: 'default',
          whatsapp: '+92 335 0877890',
        );

        await tester.pumpWidget(buildTestScreen(billingConfig: liveConfig));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Activate Your License'), findsOneWidget);
        expect(find.text("Don't have a key? Contact ByteWave"), findsOneWidget);
      });
    }
  });
}
