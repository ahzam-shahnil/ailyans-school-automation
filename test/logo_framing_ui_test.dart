import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:school_automation/core/providers/session_provider.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/theme/app_semantic_colors.dart';
import 'package:school_automation/models/user.dart';
import 'package:school_automation/repositories/auth_repository.dart';
import 'package:school_automation/screens/login/login_screen.dart';
import 'package:school_automation/widgets/shell/app_shell.dart';
import 'package:school_automation/widgets/shell/school_logo_frame.dart';

class _StubAuthRepo implements AuthRepository {
  @override
  Future<User?> authenticate(String username, String password) async => null;

  @override
  Future<bool> changePassword(int userId, String newPassword) async => false;

  @override
  Future<List<String>> getAllUsernames() async => const ['Admin'];

  @override
  Future<String?> getRememberedUsername() async => null;

  @override
  Future<List<int>> getUserAllowedObjectIds(int userId) async => const [1];

  @override
  Future<void> setRememberedUsername(String? username) async {}
}

void main() {
  final Uint8List sampleLogo = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
  );

  ShellMetadata metadataWithLogo(Uint8List? logoBytes) => ShellMetadata(
    branchName: 'Test School',
    branchAddress: 'Campus Road',
    sessionYear: '2026-27',
    studentCount: 10,
    classCount: 5,
    staffCount: 4,
    pendingVouchers: 2,
    logoBytes: logoBytes,
  );

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets(
      'AppSidebar renders neutral SchoolLogoFrame <=36x36 with ClipRRect in $brightness mode',
      (tester) async {
        tester.view.physicalSize = const Size(1366, 768);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final router = GoRouter(
          initialLocation: '/dashboard',
          routes: [
            ShellRoute(
              builder: (context, state, child) => AppShell(child: child),
              routes: [
                GoRoute(
                  path: '/dashboard',
                  builder: (_, __) => const SizedBox.expand(),
                ),
              ],
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              shellMetadataProvider.overrideWith(
                (ref) => metadataWithLogo(sampleLogo),
              ),
              sessionProvider.overrideWith((ref) {
                final s = SessionNotifier();
                s.setSession(
                  const User(
                    id: 1,
                    name: 'Admin',
                    password: 'wr',
                    userLevel: 1,
                  ),
                  [1, 2, 3, 4],
                );
                return s;
              }),
            ],
            child: MaterialApp.router(
              theme: ThemeData(
                brightness: brightness,
                extensions: [
                  brightness == Brightness.dark
                      ? AppSemanticColors.dark
                      : AppSemanticColors.light,
                ],
              ),
              routerConfig: router,
            ),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);

        final frameFinder = find.byKey(const ValueKey('sidebar_logo_frame'));
        expect(frameFinder, findsOneWidget);
        final frameWidget = tester.widget<SchoolLogoFrame>(
          find.byType(SchoolLogoFrame),
        );
        expect(frameWidget.size, equals(36.0));
        expect(frameWidget.padding, greaterThanOrEqualTo(2.0));

        final container = tester.widget<Container>(frameFinder);
        final deco = container.decoration as BoxDecoration;
        expect(deco.color, equals(const Color(0xFFFFFFFF)));
        expect(container.clipBehavior, equals(Clip.antiAlias));

        final imageRect = tester.getRect(find.byType(Image));
        expect(imageRect.width, lessThanOrEqualTo(36.0));
        expect(imageRect.height, lessThanOrEqualTo(36.0));
        expect(
          find.descendant(of: frameFinder, matching: find.byType(ClipRRect)),
          findsOneWidget,
        );
      },
    );
  }

  testWidgets(
    'LoginScreen shows SchoolLogoFrame when logoBytes present and Icons.school_rounded fallback when absent',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Widget buildLogin(Uint8List? logoBytes) => ProviderScope(
        key: ValueKey(logoBytes == null ? 'absent' : 'present'),
        overrides: [
          authRepositoryProvider.overrideWithValue(_StubAuthRepo()),
          shellMetadataProvider.overrideWith(
            (ref) => metadataWithLogo(logoBytes),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: const [AppSemanticColors.light]),
          home: const LoginScreen(),
        ),
      );

      // 1. Present
      await tester.pumpWidget(buildLogin(sampleLogo));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('login_logo_frame')), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      expect(find.byIcon(Icons.school_rounded), findsNothing);

      // 2. Absent
      await tester.pumpWidget(buildLogin(null));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('login_logo_frame')), findsNothing);
      expect(find.byIcon(Icons.school_rounded), findsOneWidget);
    },
  );
}
