import 'package:flutter/material.dart';

import '../../core/theme/app_semantic_colors.dart';
import '../../core/theme/app_theme_tokens.dart';

class MobileDropdownField<T> extends StatelessWidget {
  const MobileDropdownField({
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
    this.hintText,
    super.key,
  });

  final String label;
  final T? value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;
  final String? hintText;

  @override
  Widget build(BuildContext context) {
    final sem = context.sem;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: AppTypography.label.copyWith(color: sem.textSecondary),
        ),
        const SizedBox(height: 6),
        Container(
          height: 44.0,
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: sem.surfaceCard,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: sem.borderSubtle),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<T>(
              value: value,
              items: items,
              onChanged: onChanged,
              isExpanded: true,
              isDense: true,
              dropdownColor: sem.surfaceCard,
              iconEnabledColor: sem.textPrimary,
              iconDisabledColor: sem.textMuted,
              style: AppTypography.body.copyWith(
                fontSize: 13,
                color: sem.textPrimary,
              ),
              hint: hintText != null
                  ? Text(
                      hintText!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.body.copyWith(
                        fontSize: 13,
                        color: sem.textSecondary,
                      ),
                    )
                  : null,
              selectedItemBuilder: (BuildContext context) {
                return items.map((DropdownMenuItem<T> item) {
                  final child = item.child;
                  final String text = child is Text
                      ? (child.data ?? '')
                      : (item.value?.toString() ?? '');
                  return Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.body.copyWith(
                        fontSize: 13,
                        color: sem.textPrimary,
                      ),
                    ),
                  );
                }).toList();
              },
            ),
          ),
        ),
      ],
    );
  }
}
