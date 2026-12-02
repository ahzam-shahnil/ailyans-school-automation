import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/system_settings_provider.dart';
import 'package:school_automation/core/utils/logo_processor.dart';
import 'package:school_automation/repositories/logo_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  Uint8List makeLargeNoisyImage({
    required int width,
    required int height,
    required bool withAlpha,
  }) {
    final rng = Random(42);
    final image = img.Image(
      width: width,
      height: height,
      numChannels: withAlpha ? 4 : 3,
    );
    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        // Transparent outer frame when alpha enabled; dense textured center.
        final isBorder =
            x < width ~/ 6 ||
            x > width - width ~/ 6 ||
            y < height ~/ 6 ||
            y > height - height ~/ 6;
        if (withAlpha && isBorder) {
          image.setPixelRgba(x, y, 0, 0, 0, 0);
        } else {
          final r = (x * 7 + y * 3 + rng.nextInt(90)) & 0xFF;
          final g = (x * 5 + y * 11 + rng.nextInt(90)) & 0xFF;
          final b = (x * 13 + y * 2 + rng.nextInt(90)) & 0xFF;
          if (withAlpha) {
            image.setPixelRgba(x, y, r, g, b, 255);
          } else {
            image.setPixelRgb(x, y, r, g, b);
          }
        }
      }
    }
    return Uint8List.fromList(img.encodePng(image, level: 1));
  }

  group('LogoProcessor', () {
    test('downscales large (>500 KB / >1000 px) opaque image to <=256px and <=80 KB', () {
      final rawPng = makeLargeNoisyImage(
        width: 1200,
        height: 1200,
        withAlpha: false,
      );
      expect(rawPng.length, greaterThan(500 * 1024));

      final processed = LogoProcessor.processLogoBytes(rawPng);

      expect(processed.width, lessThanOrEqualTo(LogoProcessor.maxDimension));
      expect(processed.height, lessThanOrEqualTo(LogoProcessor.maxDimension));
      expect(processed.bytes.length, lessThanOrEqualTo(LogoProcessor.maxBytes));

      final decodedOut = img.decodeImage(processed.bytes);
      expect(decodedOut, isNotNull);
      expect(decodedOut!.width, equals(processed.width));
      expect(decodedOut.height, equals(processed.height));
    });

    test('downscales large (>500 KB / >1000 px) transparent PNG while preserving alpha & PNG format', () {
      final rawPng = makeLargeNoisyImage(
        width: 1100,
        height: 1100,
        withAlpha: true,
      );
      expect(rawPng.length, greaterThan(500 * 1024));

      final processed = LogoProcessor.processLogoBytes(rawPng);

      expect(processed.extension, equals('.png'));
      expect(processed.hasAlpha, isTrue);
      expect(processed.width, lessThanOrEqualTo(LogoProcessor.maxDimension));
      expect(processed.height, lessThanOrEqualTo(LogoProcessor.maxDimension));
      expect(processed.bytes.length, lessThanOrEqualTo(LogoProcessor.maxBytes));

      final decodedOut = img.decodePng(processed.bytes);
      expect(decodedOut, isNotNull);
      expect(decodedOut!.hasAlpha, isTrue);
      // Corner pixel remains transparent (not flattened to opaque black/white)
      expect(decodedOut.getPixel(0, 0).a, equals(0));
    });

    test('preserves aspect ratio and keeps dark outer pixels intact (no black auto-crop)', () {
      final image = img.Image(width: 1200, height: 600, numChannels: 3);
      // Fill entirely dark crest pixels except a thin gold band inside
      img.fill(image, color: img.ColorRgb8(5, 5, 5));
      img.fillRect(
        image,
        x1: 300,
        y1: 150,
        x2: 900,
        y2: 450,
        color: img.ColorRgb8(212, 175, 55),
      );
      final raw = Uint8List.fromList(img.encodePng(image));

      final processed = LogoProcessor.processLogoBytes(raw);

      expect(processed.width, equals(256));
      expect(processed.height, equals(128));
      final out = img.decodeImage(processed.bytes)!;
      final corner = out.getPixel(0, 0);
      expect(corner.r, lessThan(20));
      expect(corner.g, lessThan(20));
      expect(corner.b, lessThan(20));
    });

    test('never upscales logos already within 256x256', () {
      final small = img.Image(width: 96, height: 48, numChannels: 4);
      img.fill(small, color: img.ColorRgba8(39, 72, 214, 255));
      final raw = Uint8List.fromList(img.encodePng(small));

      final processed = LogoProcessor.processLogoBytes(raw);

      expect(processed.width, equals(96));
      expect(processed.height, equals(48));
      expect(processed.extension, equals('.png'));
    });

    test('rejects empty and corrupt image bytes with FormatException', () {
      expect(
        () => LogoProcessor.processLogoBytes(Uint8List(0)),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => LogoProcessor.processLogoBytes(
          Uint8List.fromList(utf8.encode('not-an-image-at-all')),
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        LogoProcessor.tryProcessLogoBytes(Uint8List.fromList([1, 2, 3, 4])),
        isNull,
      );
    });
  });

  group('SystemSettingsNotifier.uploadLogoFromPath', () {
    late Database db;
    late Directory tempDir;

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          onConfigure: (db) async {
            await db.execute('PRAGMA foreign_keys = ON');
          },
        ),
      );
      await SchemaMigrations.migrate(db);
      await DatabaseSeeder.seedIfEmpty(db);
      DatabaseService.instance.setDatabase(db);
      tempDir = await Directory.systemTemp.createTemp('logo_proc_upload_');
    });

    tearDown(() async {
      DatabaseService.instance.setDatabase(null);
      if (db.isOpen) await db.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('persists optimized bytes to disk and school_logo_base64 and rejects corrupt file cleanly', () async {
      final brandingDir = Directory(p.join(tempDir.path, 'branding'));
      final repo = LogoRepository(overrideDirectory: brandingDir);
      final notifier = SystemSettingsNotifier();
      await notifier.loadInitialData();

      // 1. Corrupt upload surfaces clean errorMessage and leaves DB empty
      final corruptFile = File(p.join(tempDir.path, 'corrupt.png'));
      await corruptFile.writeAsString('corrupt-bytes');
      await notifier.uploadLogoFromPath(corruptFile.path, logoRepository: repo);
      expect(notifier.state.errorMessage, isNotNull);
      expect(notifier.state.logoPath, isNull);
      final emptyRows = await db.query(
        'app_config',
        where: "config_key IN ('school_logo_path', 'school_logo_base64')",
      );
      expect(emptyRows, isEmpty);

      // 2. Large valid image succeeds, clears errorMessage, stores <=80KB base64
      await db.delete('_sync_outbox');
      final largeSrc = File(p.join(tempDir.path, 'large_crest.png'));
      await largeSrc.writeAsBytes(
        makeLargeNoisyImage(width: 1100, height: 1100, withAlpha: true),
      );

      await notifier.uploadLogoFromPath(largeSrc.path, logoRepository: repo);

      expect(notifier.state.errorMessage, isNull);
      expect(notifier.state.logoPath, isNotNull);
      final savedBytes = await File(notifier.state.logoPath!).readAsBytes();
      expect(savedBytes.length, lessThanOrEqualTo(LogoProcessor.maxBytes));

      final cfgRows = await db.query(
        'app_config',
        where: "config_key IN ('school_logo_path', 'school_logo_base64')",
      );
      final cfgMap = {
        for (final r in cfgRows)
          r['config_key'] as String: r['config_value'] as String,
      };
      expect(cfgMap['school_logo_path'], equals(notifier.state.logoPath));
      expect(base64Decode(cfgMap['school_logo_base64']!), equals(savedBytes));

      final outbox = await db.query(
        '_sync_outbox',
        where: "table_name = 'app_config'",
      );
      final pks = outbox.map((r) => r['record_pk'] as String).toList();
      expect(pks, contains('school_logo_base64'));
      expect(pks, isNot(contains('school_logo_path')));
    });
  });
}
