import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Processed school logo output ready for local file storage and sync.
class ProcessedLogo {
  final Uint8List bytes;
  final String extension;
  final int width;
  final int height;
  final bool hasAlpha;

  const ProcessedLogo({
    required this.bytes,
    required this.extension,
    required this.width,
    required this.height,
    required this.hasAlpha,
  });
}

/// Normalizes and compresses school logos without cropping dark crests or
/// stripping transparency on PNG crests.
class LogoProcessor {
  static const int maxDimension = 256;
  static const int maxBytes = 80 * 1024;
  static const List<int> _dimensionSteps = [256, 192, 128];
  static const List<int> _jpegQualities = [85, 72, 60];

  /// Validates, downscales (never upscales), and compresses [rawBytes] into an
  /// optimized PNG (or JPEG fallback if opaque PNG still exceeds [maxBytes]).
  ///
  /// Throws [FormatException] when [rawBytes] is empty or cannot be decoded.
  static ProcessedLogo processLogoBytes(
    Uint8List rawBytes, {
    int targetMaxBytes = maxBytes,
  }) {
    if (rawBytes.isEmpty) {
      throw const FormatException(
        'Selected logo file is empty. Please choose a valid PNG or JPEG image.',
      );
    }

    final img.Image? decoded;
    try {
      decoded = img.decodeImage(rawBytes);
    } catch (_) {
      throw const FormatException(
        'Invalid or corrupt image file. Please select a valid PNG or JPEG logo.',
      );
    }
    if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
      throw const FormatException(
        'Unsupported or corrupt image file. Please select a valid PNG or JPEG logo.',
      );
    }

    final preserveAlpha = decoded.hasAlpha;
    ProcessedLogo? bestCandidate;

    // 1. Try optimized PNG first at descending max dimensions (never upscale).
    for (final cap in _dimensionSteps) {
      final resized = _fitWithin(decoded, cap);
      final encoded = Uint8List.fromList(img.encodePng(resized, level: 9));
      final candidate = ProcessedLogo(
        bytes: encoded,
        extension: '.png',
        width: resized.width,
        height: resized.height,
        hasAlpha: preserveAlpha,
      );
      if (bestCandidate == null ||
          candidate.bytes.length < bestCandidate.bytes.length) {
        bestCandidate = candidate;
      }
      if (encoded.length <= targetMaxBytes) {
        return candidate;
      }
    }

    // 2. If opaque and PNG exceeded budget, fall back to JPEG quality steps.
    if (!preserveAlpha) {
      for (final cap in _dimensionSteps) {
        final resized = _fitWithin(decoded, cap);
        for (final quality in _jpegQualities) {
          final encoded = Uint8List.fromList(
            img.encodeJpg(resized, quality: quality),
          );
          final candidate = ProcessedLogo(
            bytes: encoded,
            extension: '.jpg',
            width: resized.width,
            height: resized.height,
            hasAlpha: false,
          );
          if (bestCandidate == null ||
              candidate.bytes.length < bestCandidate.bytes.length) {
            bestCandidate = candidate;
          }
          if (encoded.length <= targetMaxBytes) {
            return candidate;
          }
        }
      }
    } else {
      // Alpha-bearing crest that is still > budget at 128px: step down once
      // more in PNG so transparency stays intact without unbounded bloat.
      for (final cap in const [96, 64]) {
        final resized = _fitWithin(decoded, cap);
        final encoded = Uint8List.fromList(img.encodePng(resized, level: 9));
        final candidate = ProcessedLogo(
          bytes: encoded,
          extension: '.png',
          width: resized.width,
          height: resized.height,
          hasAlpha: true,
        );
        if (bestCandidate == null ||
            candidate.bytes.length < bestCandidate.bytes.length) {
          bestCandidate = candidate;
        }
        if (encoded.length <= targetMaxBytes) {
          return candidate;
        }
      }
    }

    return bestCandidate!;
  }

  /// Safe variant returning `null` if [rawBytes] cannot be decoded.
  static ProcessedLogo? tryProcessLogoBytes(
    Uint8List rawBytes, {
    int targetMaxBytes = maxBytes,
  }) {
    try {
      return processLogoBytes(rawBytes, targetMaxBytes: targetMaxBytes);
    } catch (_) {
      return null;
    }
  }

  /// Resizes [src] to fit within [maxDim] x [maxDim] preserving aspect ratio.
  /// Smaller images are returned untouched (never upscaled) and never cropped.
  static img.Image _fitWithin(img.Image src, int maxDim) {
    final w = src.width;
    final h = src.height;
    if (w <= maxDim && h <= maxDim) {
      return src;
    }
    if (w >= h) {
      final newH = (h * maxDim / w).round().clamp(1, maxDim);
      return img.copyResize(
        src,
        width: maxDim,
        height: newH,
        interpolation: img.Interpolation.average,
      );
    }
    final newW = (w * maxDim / h).round().clamp(1, maxDim);
    return img.copyResize(
      src,
      width: newW,
      height: maxDim,
      interpolation: img.Interpolation.average,
    );
  }
}
