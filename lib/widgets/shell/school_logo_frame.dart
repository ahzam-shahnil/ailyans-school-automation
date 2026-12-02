import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/theme/app_semantic_colors.dart';

/// Neutral-matted, clipped container for displaying school crests across Light
/// and Dark themes without pillarbox bars or corner bleed.
class SchoolLogoFrame extends StatelessWidget {
  final Uint8List? logoBytes;
  final File? logoFile;
  final double size;
  final double borderRadius;
  final double padding;
  final Key? frameKey;
  final Key? imageKey;
  final WidgetBuilder fallbackBuilder;

  const SchoolLogoFrame({
    super.key,
    this.logoBytes,
    this.logoFile,
    required this.size,
    required this.borderRadius,
    required this.padding,
    this.frameKey,
    this.imageKey,
    required this.fallbackBuilder,
  });

  @override
  Widget build(BuildContext context) {
    final sem = context.sem;
    final innerRadius = (borderRadius - 2.0).clamp(2.0, borderRadius);
    return Container(
      key: frameKey,
      width: size,
      height: size,
      padding: EdgeInsets.all(padding),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: const Color(0xFFFFFFFF),
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: sem.borderSubtle, width: 1.0),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(innerRadius),
        child: logoFile != null
            ? Image.file(
                logoFile!,
                key: imageKey,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.medium,
                errorBuilder: (ctx, _, __) => fallbackBuilder(ctx),
              )
            : Image.memory(
                logoBytes!,
                key: imageKey,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.medium,
                errorBuilder: (ctx, _, __) => fallbackBuilder(ctx),
              ),
      ),
    );
  }
}
