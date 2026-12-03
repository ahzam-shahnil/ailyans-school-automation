import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/providers/global_search_provider.dart';
import '../../core/theme/app_semantic_colors.dart';
import '../../core/theme/app_theme_tokens.dart';
import '../../core/utils/responsive_breakpoints.dart';
import '../../core/utils/student_status_resolver.dart';
import '../../widgets/mobile/mobile_status_pill.dart';

/// Screen for Global Omni-Search across Students, Vouchers, Staff, and Books.
class GlobalSearchScreen extends ConsumerStatefulWidget {
  final String initialQuery;
  final String? fromOrigin;

  const GlobalSearchScreen({
    super.key,
    required this.initialQuery,
    this.fromOrigin,
  });

  @override
  ConsumerState<GlobalSearchScreen> createState() => _GlobalSearchScreenState();
}

class _GlobalSearchScreenState extends ConsumerState<GlobalSearchScreen> {
  AppSemanticColors get sem => context.sem;

  late final TextEditingController _searchCtrl;
  final ScrollController _scrollController = ScrollController();
  final NumberFormat _currencyFormat = NumberFormat('#,##0');

  Timer? _debounceTimer;
  late String _activeQuery;
  String _activeFilter =
      'all'; // 'all', 'students', 'vouchers', 'staff', 'books'

  @override
  void initState() {
    super.initState();
    _activeQuery = widget.initialQuery.trim();
    _searchCtrl = TextEditingController(text: widget.initialQuery);
  }

  @override
  void didUpdateWidget(covariant GlobalSearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialQuery != oldWidget.initialQuery &&
        _searchCtrl.text != widget.initialQuery) {
      _searchCtrl.text = widget.initialQuery;
      _activeQuery = widget.initialQuery.trim();
    }
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _searchCtrl.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 200), () {
      if (mounted) {
        setState(() {
          _activeQuery = value.trim();
        });
      }
    });
  }

  void _onSearchSubmitted(String value) {
    _debounceTimer?.cancel();
    setState(() {
      _activeQuery = value.trim();
    });
  }

  void _clearSearch() {
    _debounceTimer?.cancel();
    _searchCtrl.clear();
    setState(() {
      _activeQuery = '';
    });
  }

  void _handleBack() {
    if (widget.fromOrigin != null && widget.fromOrigin!.isNotEmpty) {
      context.go(widget.fromOrigin!);
    } else {
      context.go('/dashboard');
    }
  }

  String _currentSearchReturnUrl() {
    final encoded = Uri.encodeComponent(_activeQuery);
    return '/search?q=$encoded';
  }

  @override
  Widget build(BuildContext context) {
    final searchAsync = ref.watch(globalSearchProvider(_activeQuery));
    final isMobile = ResponsiveBreakpoints.isMobile(context);

    if (isMobile) {
      return Scaffold(
        backgroundColor: sem.surfaceCanvas,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.sm,
              AppSpacing.xs,
              AppSpacing.sm,
              AppSpacing.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 1. Mobile Search Bar (44px)
                _buildMobileSearchBar(context),
                const SizedBox(height: AppSpacing.xs),

                // 2. Category Filter Chip Strip (44px)
                searchAsync.when(
                  data: (results) => _buildFilterChipStrip(results),
                  loading: () => _buildFilterChipStrip(
                    GlobalSearchResults.empty(_activeQuery),
                    isLoading: true,
                  ),
                  error: (_, _) => _buildFilterChipStrip(
                    GlobalSearchResults.empty(_activeQuery),
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),

                // 3. Results Body
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: sem.surfaceCard,
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(color: sem.borderSubtle),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      child: searchAsync.when(
                        data: (results) => _buildMobileResultsView(results),
                        loading: () =>
                            const Center(child: CircularProgressIndicator()),
                        error: (err, _) => Center(
                          child: Text(
                            'Error loading search results: $err',
                            style: AppTypography.body.copyWith(
                              color: sem.danger.fg,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: sem.surfaceCanvas,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 1. Header + Search Bar (56px)
              _buildSearchBarHeader(context),
              const SizedBox(height: AppSpacing.sm),

              // 2. Category Filter Chip Strip (44px)
              searchAsync.when(
                data: (results) => _buildFilterChipStrip(results),
                loading: () => _buildFilterChipStrip(
                  GlobalSearchResults.empty(_activeQuery),
                  isLoading: true,
                ),
                error: (_, _) => _buildFilterChipStrip(
                  GlobalSearchResults.empty(_activeQuery),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),

              // 3. Results Body
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    color: sem.surfaceCard,
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    border: Border.all(color: sem.borderSubtle),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    child: searchAsync.when(
                      data: (results) => _buildResultsView(results),
                      loading: () =>
                          const Center(child: CircularProgressIndicator()),
                      error: (err, _) => Center(
                        child: Text(
                          'Error loading search results: $err',
                          style: AppTypography.body.copyWith(
                            color: sem.danger.fg,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileSearchBar(BuildContext context) {
    return Container(
      height: 44.0,
      decoration: BoxDecoration(
        color: sem.surfaceCard,
        borderRadius: BorderRadius.circular(AppRadius.full),
        border: Border.all(color: sem.borderSubtle),
      ),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      child: Row(
        children: [
          Icon(Icons.search, size: 20.0, color: sem.textMuted),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: TextField(
              controller: _searchCtrl,
              autofocus: _activeQuery.isEmpty,
              style: AppTypography.bodySmall.copyWith(
                color: sem.textPrimary,
                fontSize: 14.0,
              ),
              textInputAction: TextInputAction.search,
              onChanged: _onSearchChanged,
              onSubmitted: _onSearchSubmitted,
              decoration: InputDecoration(
                hintText: 'Search students, vouchers, staff, books...',
                hintStyle: AppTypography.bodySmall.copyWith(
                  color: sem.textMuted,
                  fontSize: 13.0,
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 10.0),
                isDense: true,
                filled: false,
              ),
            ),
          ),
          if (_searchCtrl.text.isNotEmpty)
            IconButton(
              icon: Icon(Icons.clear, size: 18.0, color: sem.textMuted),
              splashRadius: 16.0,
              onPressed: _clearSearch,
            ),
        ],
      ),
    );
  }

  Widget _buildMobileResultsView(GlobalSearchResults results) {
    if (_activeQuery.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.manage_search, size: 48.0, color: sem.textMuted),
              const SizedBox(height: AppSpacing.sm),
              Text(
                'Search School Database',
                style: AppTypography.h3.copyWith(color: sem.textPrimary),
              ),
              const SizedBox(height: 4.0),
              Text(
                'Type a name, Registration ID, or Voucher ID (e.g. 2610-4808) to search across students, fee vouchers, staff, and library books.',
                style: AppTypography.bodySmall.copyWith(
                  color: sem.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    if (results.totalCount == 0) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.search_off_outlined, size: 48.0, color: sem.textMuted),
              const SizedBox(height: AppSpacing.sm),
              Text(
                'No Records Found',
                style: AppTypography.h3.copyWith(color: sem.textPrimary),
              ),
              const SizedBox(height: 4.0),
              Text(
                'No matching records found for "$_activeQuery". Try checking the spelling or searching by Reg ID.',
                style: AppTypography.bodySmall.copyWith(
                  color: sem.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    final showStudents =
        (_activeFilter == 'all' || _activeFilter == 'students') &&
        results.students.isNotEmpty;
    final showVouchers =
        (_activeFilter == 'all' || _activeFilter == 'vouchers') &&
        results.vouchers.isNotEmpty;
    final showStaff =
        (_activeFilter == 'all' || _activeFilter == 'staff') &&
        results.staff.isNotEmpty;
    final showBooks =
        (_activeFilter == 'all' || _activeFilter == 'books') &&
        results.books.isNotEmpty;

    return Scrollbar(
      controller: _scrollController,
      child: ListView(
        controller: _scrollController,
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        children: [
          if (showVouchers) ...[
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.xs,
              ),
              child: _buildSectionHeader(
                'Fee Vouchers (${results.vouchers.length})',
                Icons.payments_outlined,
              ),
            ),
            ..._buildSeparatedMobileRows(
              results.vouchers.map(_buildMobileVoucherRow).toList(),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          if (showStudents) ...[
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.xs,
              ),
              child: _buildSectionHeader(
                'Students (${results.students.length})',
                Icons.people_outline,
              ),
            ),
            ..._buildSeparatedMobileRows(
              results.students.map(_buildMobileStudentRow).toList(),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          if (showStaff) ...[
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.xs,
              ),
              child: _buildSectionHeader(
                'Staff & Faculty (${results.staff.length})',
                Icons.badge_outlined,
              ),
            ),
            ..._buildSeparatedMobileRows(
              results.staff.map(_buildMobileStaffRow).toList(),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          if (showBooks) ...[
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.xs,
              ),
              child: _buildSectionHeader(
                'Library Books (${results.books.length})',
                Icons.local_library_outlined,
              ),
            ),
            ..._buildSeparatedMobileRows(
              results.books.map(_buildMobileBookRow).toList(),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildSeparatedMobileRows(List<Widget> rows) {
    if (rows.isEmpty) return const [];
    final List<Widget> items = [];
    for (int i = 0; i < rows.length; i++) {
      items.add(rows[i]);
      if (i < rows.length - 1) {
        items.add(
          Divider(
            height: 1,
            thickness: 1,
            color: sem.borderSubtle,
            indent: AppSpacing.sm,
            endIndent: AppSpacing.sm,
          ),
        );
      }
    }
    return items;
  }

  Widget _buildMobileVoucherRow(VoucherSearchHit v) {
    final returnUrl = Uri.encodeComponent(_currentSearchReturnUrl());
    final statusVariant = v.isPaidStatus
        ? MobileStatusVariant.success
        : (v.isRolledOver
              ? MobileStatusVariant.warning
              : MobileStatusVariant.error);

    return InkWell(
      onTap: () {
        if (v.isUnpaid) {
          context.go(
            '/fees/receipts?voucherId=${Uri.encodeComponent(v.voucherId)}&studentId=${v.stuRegId}&from=$returnUrl',
          );
        } else {
          context.go(
            '/fees/ledger?search=${Uri.encodeComponent(v.voucherId)}&from=$returnUrl',
          );
        }
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56.0),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.xs,
          ),
          child: Row(
            children: [
              Container(
                width: 34.0,
                height: 34.0,
                decoration: BoxDecoration(
                  color: sem.brandPrimary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(
                    color: sem.brandPrimary.withValues(alpha: 0.25),
                  ),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.receipt_long_outlined,
                  size: 18.0,
                  color: sem.brandPrimary,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      v.studentName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall.copyWith(
                        fontWeight: FontWeight.w600,
                        color: sem.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2.0),
                    Text(
                      '#${v.voucherId} · ${v.forMonth}${v.className != null ? " · ${v.className}" : ""}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall.copyWith(
                        color: sem.textMuted,
                        fontSize: 11.0,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    v.isPaidStatus
                        ? 'Rs. ${_currencyFormat.format(v.paidAmt)}'
                        : 'Rs. ${_currencyFormat.format(v.netDue)}',
                    style: AppTypography.monospace.copyWith(
                      fontWeight: FontWeight.w700,
                      color: v.isPaidStatus ? sem.success.fg : sem.danger.fg,
                      fontSize: 12.0,
                    ),
                  ),
                  const SizedBox(height: 2.0),
                  MobileStatusPill(
                    label: v.statusLabel,
                    variant: statusVariant,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileStudentRow(StudentSearchHit s) {
    final returnUrl = Uri.encodeComponent(_currentSearchReturnUrl());

    return InkWell(
      onTap: () {
        context.go('/students/${s.stuRegId}?from=$returnUrl');
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56.0),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.xs,
          ),
          child: Row(
            children: [
              Container(
                width: 34.0,
                height: 34.0,
                decoration: BoxDecoration(
                  color: sem.brandPrimary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(
                    color: sem.brandPrimary.withValues(alpha: 0.25),
                  ),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.person_outline,
                  size: 18.0,
                  color: sem.brandPrimary,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      s.fullName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall.copyWith(
                        fontWeight: FontWeight.w600,
                        color: sem.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2.0),
                    Text(
                      '#${s.stuRegId} · ${s.classSectionDisplay}${s.fatherName != null ? " · S/O ${s.fatherName}" : ""}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall.copyWith(
                        color: sem.textSecondary,
                        fontSize: 11.0,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              MobileStatusPill(
                label: s.schoolStatus.label,
                variant: switch (s.schoolStatus) {
                  StudentSchoolStatus.active => MobileStatusVariant.success,
                  StudentSchoolStatus.unenrolled => MobileStatusVariant.warning,
                  StudentSchoolStatus.alumni => MobileStatusVariant.neutral,
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileStaffRow(StaffSearchHit t) {
    final returnUrl = Uri.encodeComponent(_currentSearchReturnUrl());

    return InkWell(
      onTap: () {
        context.go('/staff/teachers/${t.teacherId}?from=$returnUrl');
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56.0),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.xs,
          ),
          child: Row(
            children: [
              Container(
                width: 34.0,
                height: 34.0,
                decoration: BoxDecoration(
                  color: sem.brandPrimary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(
                    color: sem.brandPrimary.withValues(alpha: 0.25),
                  ),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.badge_outlined,
                  size: 18.0,
                  color: sem.brandPrimary,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      t.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall.copyWith(
                        fontWeight: FontWeight.w600,
                        color: sem.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2.0),
                    Text(
                      '#${t.teacherId} · ${t.category}${t.subject != null ? " · ${t.subject}" : ""}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall.copyWith(
                        color: sem.textSecondary,
                        fontSize: 11.0,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              MobileStatusPill(
                label: t.isPresent ? 'Active' : 'Inactive',
                variant: t.isPresent
                    ? MobileStatusVariant.success
                    : MobileStatusVariant.neutral,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileBookRow(BookSearchHit b) {
    final returnUrl = Uri.encodeComponent(_currentSearchReturnUrl());

    return InkWell(
      onTap: () {
        context.go('/library/${b.bookId}?from=$returnUrl');
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56.0),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.xs,
          ),
          child: Row(
            children: [
              Container(
                width: 34.0,
                height: 34.0,
                decoration: BoxDecoration(
                  color: sem.brandPrimary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(
                    color: sem.brandPrimary.withValues(alpha: 0.25),
                  ),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.local_library_outlined,
                  size: 18.0,
                  color: sem.brandPrimary,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      b.bookName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall.copyWith(
                        fontWeight: FontWeight.w600,
                        color: sem.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2.0),
                    Text(
                      '#${b.bookId}${b.author != null ? " · ${b.author}" : ""}${b.categoryName != null ? " · ${b.categoryName}" : ""}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall.copyWith(
                        color: sem.textSecondary,
                        fontSize: 11.0,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              if (b.price != null)
                Text(
                  'Rs. ${_currencyFormat.format(b.price)}',
                  style: AppTypography.monospace.copyWith(
                    fontSize: 11.0,
                    fontWeight: FontWeight.w600,
                    color: sem.textPrimary,
                  ),
                )
              else
                Icon(Icons.chevron_right, size: 18.0, color: sem.textMuted),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSearchBarHeader(BuildContext context) {
    return Container(
      height: 56.0,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      decoration: BoxDecoration(
        color: sem.surfaceCard,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: sem.borderSubtle),
      ),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back, size: 20),
            tooltip: 'Back',
            onPressed: _handleBack,
          ),
          const SizedBox(width: AppSpacing.xs),
          Text(
            'Global Omni-Search',
            style: AppTypography.h2.copyWith(
              color: sem.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Container(
              height: 38.0,
              decoration: BoxDecoration(
                color: sem.surfaceCanvas,
                borderRadius: BorderRadius.circular(AppRadius.full),
                border: Border.all(color: sem.borderSubtle),
              ),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              child: Row(
                children: [
                  Icon(Icons.search, size: 18.0, color: sem.textMuted),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      autofocus: true,
                      style: AppTypography.bodySmall.copyWith(
                        color: sem.textPrimary,
                      ),
                      textInputAction: TextInputAction.search,
                      onChanged: _onSearchChanged,
                      onSubmitted: _onSearchSubmitted,
                      decoration: InputDecoration(
                        hintText: 'Search by Student Name, Reg ID, Voucher ID (e.g. 2610-4808), Staff, or Book...',
                        hintStyle: AppTypography.bodySmall.copyWith(
                          color: sem.textMuted,
                        ),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 8.0,
                        ),
                        isDense: true,
                        filled: false,
                      ),
                    ),
                  ),
                  if (_searchCtrl.text.isNotEmpty)
                    IconButton(
                      icon: Icon(Icons.clear, size: 16.0, color: sem.textMuted),
                      splashRadius: 14.0,
                      onPressed: _clearSearch,
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterChipStrip(
    GlobalSearchResults results, {
    bool isLoading = false,
  }) {
    final chips = [
      (key: 'all', label: 'All Results', count: results.totalCount),
      (key: 'students', label: 'Students', count: results.students.length),
      (key: 'vouchers', label: 'Fee Vouchers', count: results.vouchers.length),
      (key: 'staff', label: 'Staff', count: results.staff.length),
      (key: 'books', label: 'Library Books', count: results.books.length),
    ];

    return SizedBox(
      height: 44.0,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: chips.length,
        separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.xs),
        itemBuilder: (context, index) {
          final c = chips[index];
          final isSelected = _activeFilter == c.key;

          return FilterChip(
            selected: isSelected,
            showCheckmark: false,
            label: Text(
              isLoading ? c.label : '${c.label} (${c.count})',
              style: AppTypography.label.copyWith(
                fontSize: 12.0,
                color: isSelected ? sem.surfaceCard : sem.textSecondary,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
            backgroundColor: sem.surfaceCard,
            selectedColor: sem.brandPrimary,
            side: BorderSide(
              color: isSelected ? sem.brandPrimary : sem.borderSubtle,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.full),
            ),
            onSelected: (_) {
              setState(() {
                _activeFilter = c.key;
              });
            },
          );
        },
      ),
    );
  }

  Widget _buildResultsView(GlobalSearchResults results) {
    if (_activeQuery.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.manage_search, size: 56.0, color: sem.textMuted),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'Search School Database',
              style: AppTypography.h3.copyWith(color: sem.textPrimary),
            ),
            const SizedBox(height: 4.0),
            Text(
              'Type a name, Registration ID, or Voucher ID (e.g. 2610-4808) to search across students, fee vouchers, staff, and library books.',
              style: AppTypography.bodySmall.copyWith(color: sem.textSecondary),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    if (results.totalCount == 0) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.search_off_outlined, size: 56.0, color: sem.textMuted),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'No Records Found',
              style: AppTypography.h3.copyWith(color: sem.textPrimary),
            ),
            const SizedBox(height: 4.0),
            Text(
              'No matching records found for "$_activeQuery". Try checking the spelling or searching by Reg ID.',
              style: AppTypography.bodySmall.copyWith(color: sem.textSecondary),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    final showStudents =
        (_activeFilter == 'all' || _activeFilter == 'students') &&
        results.students.isNotEmpty;
    final showVouchers =
        (_activeFilter == 'all' || _activeFilter == 'vouchers') &&
        results.vouchers.isNotEmpty;
    final showStaff =
        (_activeFilter == 'all' || _activeFilter == 'staff') &&
        results.staff.isNotEmpty;
    final showBooks =
        (_activeFilter == 'all' || _activeFilter == 'books') &&
        results.books.isNotEmpty;

    return Scrollbar(
      controller: _scrollController,
      thumbVisibility: true,
      child: ListView(
        controller: _scrollController,
        padding: const EdgeInsets.all(AppSpacing.md),
        children: [
          if (showVouchers) ...[
            _buildSectionHeader(
              'Fee Vouchers (${results.vouchers.length})',
              Icons.payments_outlined,
            ),
            const SizedBox(height: AppSpacing.xs),
            ...results.vouchers.map(_buildVoucherRow),
            const SizedBox(height: AppSpacing.md),
          ],
          if (showStudents) ...[
            _buildSectionHeader(
              'Students (${results.students.length})',
              Icons.people_outline,
            ),
            const SizedBox(height: AppSpacing.xs),
            ...results.students.map(_buildStudentRow),
            const SizedBox(height: AppSpacing.md),
          ],
          if (showStaff) ...[
            _buildSectionHeader(
              'Staff & Faculty (${results.staff.length})',
              Icons.badge_outlined,
            ),
            const SizedBox(height: AppSpacing.xs),
            ...results.staff.map(_buildStaffRow),
            const SizedBox(height: AppSpacing.md),
          ],
          if (showBooks) ...[
            _buildSectionHeader(
              'Library Books (${results.books.length})',
              Icons.local_library_outlined,
            ),
            const SizedBox(height: AppSpacing.xs),
            ...results.books.map(_buildBookRow),
          ],
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title, IconData icon) {
    return Row(
      children: [
        Icon(icon, size: 16.0, color: sem.brandPrimary),
        const SizedBox(width: AppSpacing.xs),
        Text(
          title,
          style: AppTypography.label.copyWith(
            fontWeight: FontWeight.w700,
            color: sem.textPrimary,
            fontSize: 13.0,
          ),
        ),
      ],
    );
  }

  Widget _buildVoucherRow(VoucherSearchHit v) {
    final returnUrl = Uri.encodeComponent(_currentSearchReturnUrl());
    final statusColor = v.isPaidStatus
        ? sem.success.fg
        : (v.isRolledOver ? sem.warning.fg : sem.danger.fg);
    final statusBg = v.isPaidStatus
        ? sem.success.bg
        : (v.isRolledOver ? sem.warning.bg : sem.danger.bg);

    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.xs),
      decoration: BoxDecoration(
        color: sem.surfaceCanvas,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: sem.borderSubtle),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: () {
          if (v.isUnpaid) {
            context.go(
              '/fees/receipts?voucherId=${Uri.encodeComponent(v.voucherId)}&studentId=${v.stuRegId}&from=$returnUrl',
            );
          } else {
            context.go(
              '/fees/ledger?search=${Uri.encodeComponent(v.voucherId)}&from=$returnUrl',
            );
          }
        },
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.sm),
          child: Row(
            children: [
              // Monospace Voucher ID Badge
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8.0,
                  vertical: 4.0,
                ),
                decoration: BoxDecoration(
                  color: sem.brandPrimary.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(
                    color: sem.brandPrimary.withValues(alpha: 0.25),
                  ),
                ),
                child: Text(
                  v.voucherId,
                  style: AppTypography.monospace.copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: 12.0,
                    color: sem.brandPrimary,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.md),

              // Student Info & Month
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          v.studentName,
                          style: AppTypography.body.copyWith(
                            fontWeight: FontWeight.w600,
                            color: sem.textPrimary,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Text(
                          '#${v.stuRegId}',
                          style: AppTypography.bodySmall.copyWith(
                            color: sem.textMuted,
                          ),
                        ),
                        if (v.className != null) ...[
                          const SizedBox(width: AppSpacing.xs),
                          Text(
                            '(${v.className})',
                            style: AppTypography.bodySmall.copyWith(
                              color: sem.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2.0),
                    Text(
                      'Billing Month: ${v.forMonth}${v.sessionYr != null ? " • Session ${v.sessionYr}" : ""}',
                      style: AppTypography.bodySmall.copyWith(
                        color: sem.textMuted,
                        fontSize: 11.0,
                      ),
                    ),
                  ],
                ),
              ),

              // Amounts & Status Pill
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6.0,
                          vertical: 2.0,
                        ),
                        decoration: BoxDecoration(
                          color: statusBg,
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                        ),
                        child: Text(
                          v.statusLabel,
                          style: AppTypography.bodySmall.copyWith(
                            fontSize: 10.0,
                            fontWeight: FontWeight.w700,
                            color: statusColor,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Text(
                        v.isPaidStatus
                            ? 'Rs. ${_currencyFormat.format(v.paidAmt)}'
                            : 'Rs. ${_currencyFormat.format(v.netDue)}',
                        style: AppTypography.label.copyWith(
                          fontWeight: FontWeight.w700,
                          color: v.isPaidStatus
                              ? sem.success.fg
                              : sem.danger.fg,
                          fontSize: 13.0,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2.0),
                  Text(
                    'Gross: ${_currencyFormat.format(v.subTotal)} • Disc: ${_currencyFormat.format(v.discount)}',
                    style: AppTypography.bodySmall.copyWith(
                      color: sem.textMuted,
                      fontSize: 11.0,
                    ),
                  ),
                ],
              ),
              const SizedBox(width: AppSpacing.md),

              // Quick Action Buttons
              OutlinedButton.icon(
                icon: const Icon(Icons.person_outline, size: 13.0),
                label: const Text(
                  'Student Profile',
                  style: TextStyle(fontSize: 11.0),
                ),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8.0),
                  minimumSize: const Size(0, 30),
                ),
                onPressed: () {
                  context.go('/students/${v.stuRegId}?from=$returnUrl');
                },
              ),
              const SizedBox(width: AppSpacing.xs),
              ElevatedButton.icon(
                icon: const Icon(Icons.receipt_long_outlined, size: 13.0),
                label: const Text(
                  'Open in Teller',
                  style: TextStyle(fontSize: 11.0),
                ),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8.0),
                  minimumSize: const Size(0, 30),
                ),
                onPressed: () {
                  context.go(
                    '/fees/receipts?voucherId=${Uri.encodeComponent(v.voucherId)}&studentId=${v.stuRegId}&from=$returnUrl',
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStudentRow(StudentSearchHit s) {
    final returnUrl = Uri.encodeComponent(_currentSearchReturnUrl());

    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.xs),
      decoration: BoxDecoration(
        color: sem.surfaceCanvas,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: sem.borderSubtle),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: () {
          context.go('/students/${s.stuRegId}?from=$returnUrl');
        },
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.sm),
          child: Row(
            children: [
              // Student Reg ID Badge
              Container(
                width: 48.0,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(vertical: 4.0),
                decoration: BoxDecoration(
                  color: sem.surfaceSunken,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(color: sem.borderSubtle),
                ),
                child: Text(
                  '#${s.stuRegId}',
                  style: AppTypography.monospace.copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: 11.0,
                    color: sem.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.md),

              // Name, Father, Class
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          s.fullName,
                          style: AppTypography.body.copyWith(
                            fontWeight: FontWeight.w600,
                            color: sem.textPrimary,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6.0,
                            vertical: 1.0,
                          ),
                          decoration: BoxDecoration(
                            color: switch (s.schoolStatus) {
                              StudentSchoolStatus.active => sem.success.bg,
                              StudentSchoolStatus.unenrolled => sem.warning.bg,
                              StudentSchoolStatus.alumni => sem.surfaceSunken,
                            },
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                          ),
                          child: Text(
                            s.schoolStatus.label,
                            style: AppTypography.bodySmall.copyWith(
                              fontSize: 10.0,
                              fontWeight: FontWeight.w600,
                              color: switch (s.schoolStatus) {
                                StudentSchoolStatus.active => sem.success.fg,
                                StudentSchoolStatus.unenrolled =>
                                  sem.warning.fg,
                                StudentSchoolStatus.alumni => sem.textMuted,
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2.0),
                    Text(
                      '${s.classSectionDisplay}${s.fatherName != null ? " • S/O ${s.fatherName}" : ""}${s.mobile != null ? " • Mob: ${s.mobile}" : ""}',
                      style: AppTypography.bodySmall.copyWith(
                        color: sem.textSecondary,
                        fontSize: 11.0,
                      ),
                    ),
                  ],
                ),
              ),

              // Action buttons
              OutlinedButton.icon(
                icon: const Icon(Icons.payments_outlined, size: 13.0),
                label: const Text(
                  'Collect Fee',
                  style: TextStyle(fontSize: 11.0),
                ),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8.0),
                  minimumSize: const Size(0, 30),
                ),
                onPressed: () {
                  context.go(
                    '/fees/receipts?studentId=${s.stuRegId}&from=$returnUrl',
                  );
                },
              ),
              const SizedBox(width: AppSpacing.xs),
              ElevatedButton.icon(
                icon: const Icon(Icons.arrow_forward, size: 13.0),
                label: const Text(
                  'View Profile',
                  style: TextStyle(fontSize: 11.0),
                ),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8.0),
                  minimumSize: const Size(0, 30),
                ),
                onPressed: () {
                  context.go('/students/${s.stuRegId}?from=$returnUrl');
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStaffRow(StaffSearchHit t) {
    final returnUrl = Uri.encodeComponent(_currentSearchReturnUrl());

    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.xs),
      decoration: BoxDecoration(
        color: sem.surfaceCanvas,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: sem.borderSubtle),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: () {
          context.go('/staff/teachers/${t.teacherId}?from=$returnUrl');
        },
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.sm),
          child: Row(
            children: [
              Container(
                width: 48.0,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(vertical: 4.0),
                decoration: BoxDecoration(
                  color: sem.surfaceSunken,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(color: sem.borderSubtle),
                ),
                child: Text(
                  '#${t.teacherId}',
                  style: AppTypography.monospace.copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: 11.0,
                    color: sem.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          t.name,
                          style: AppTypography.body.copyWith(
                            fontWeight: FontWeight.w600,
                            color: sem.textPrimary,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6.0,
                            vertical: 1.0,
                          ),
                          decoration: BoxDecoration(
                            color: sem.brandPrimary.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                          ),
                          child: Text(
                            t.category,
                            style: AppTypography.bodySmall.copyWith(
                              fontSize: 10.0,
                              fontWeight: FontWeight.w600,
                              color: sem.brandPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2.0),
                    Text(
                      '${t.subject != null ? "Subject: ${t.subject}" : ""}${t.fatherName != null ? " • S/O ${t.fatherName}" : ""}${t.phone != null ? " • Phone: ${t.phone}" : ""}',
                      style: AppTypography.bodySmall.copyWith(
                        color: sem.textSecondary,
                        fontSize: 11.0,
                      ),
                    ),
                  ],
                ),
              ),
              ElevatedButton.icon(
                icon: const Icon(Icons.arrow_forward, size: 13.0),
                label: const Text(
                  'Faculty Profile',
                  style: TextStyle(fontSize: 11.0),
                ),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8.0),
                  minimumSize: const Size(0, 30),
                ),
                onPressed: () {
                  context.go('/staff/teachers/${t.teacherId}?from=$returnUrl');
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBookRow(BookSearchHit b) {
    final returnUrl = Uri.encodeComponent(_currentSearchReturnUrl());

    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.xs),
      decoration: BoxDecoration(
        color: sem.surfaceCanvas,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: sem.borderSubtle),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: () {
          context.go('/library/${b.bookId}?from=$returnUrl');
        },
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.sm),
          child: Row(
            children: [
              Container(
                width: 48.0,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(vertical: 4.0),
                decoration: BoxDecoration(
                  color: sem.surfaceSunken,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(color: sem.borderSubtle),
                ),
                child: Text(
                  b.bookId,
                  style: AppTypography.monospace.copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: 11.0,
                    color: sem.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          b.bookName,
                          style: AppTypography.body.copyWith(
                            fontWeight: FontWeight.w600,
                            color: sem.textPrimary,
                          ),
                        ),
                        if (b.categoryName != null) ...[
                          const SizedBox(width: AppSpacing.xs),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6.0,
                              vertical: 1.0,
                            ),
                            decoration: BoxDecoration(
                              color: sem.surfaceSunken,
                              borderRadius: BorderRadius.circular(AppRadius.sm),
                            ),
                            child: Text(
                              b.categoryName!,
                              style: AppTypography.bodySmall.copyWith(
                                fontSize: 10.0,
                                color: sem.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2.0),
                    Text(
                      '${b.author != null ? "Author: ${b.author}" : ""}${b.publisher != null ? " • Publisher: ${b.publisher}" : ""}${b.price != null ? " • Price: Rs. ${_currencyFormat.format(b.price)}" : ""}',
                      style: AppTypography.bodySmall.copyWith(
                        color: sem.textSecondary,
                        fontSize: 11.0,
                      ),
                    ),
                  ],
                ),
              ),
              ElevatedButton.icon(
                icon: const Icon(Icons.arrow_forward, size: 13.0),
                label: const Text(
                  'Book Profile',
                  style: TextStyle(fontSize: 11.0),
                ),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8.0),
                  minimumSize: const Size(0, 30),
                ),
                onPressed: () {
                  context.go('/library/${b.bookId}?from=$returnUrl');
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
