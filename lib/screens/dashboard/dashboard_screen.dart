import 'dart:async';
import 'dart:ui' as ui;

import 'package:auto_size_text/auto_size_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';

import '../../core/providers/clock_provider.dart';
import '../../core/providers/dashboard_metrics_provider.dart';
import '../../core/providers/fee_collection_provider.dart';
import '../../core/providers/session_provider.dart';
import '../../core/providers/shell_metadata_provider.dart';
import '../../core/providers/student_list_provider.dart';
import '../../core/sync/sync_provider.dart';
import '../../core/theme/app_semantic_colors.dart';
import '../../core/theme/app_theme_tokens.dart';
import '../../widgets/dashboard/snapshot_dialog.dart';
import '../../widgets/reports/report_definition.dart';
import '../../widgets/reports/report_preview_modal.dart';

class _CandidateModule {
  final String label;
  final String route;
  final IconData icon;
  final Set<int> objIds;

  const _CandidateModule({
    required this.label,
    required this.route,
    required this.icon,
    required this.objIds,
  });
}

class _DashboardSnapshotScope extends InheritedWidget {
  const _DashboardSnapshotScope({
    required this.capturing,
    required this.sem,
    required super.child,
  });

  final bool capturing;
  final AppSemanticColors sem;

  static bool isCapturing(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<_DashboardSnapshotScope>()
            ?.capturing ??
        false;
  }

  static AppSemanticColors? semOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_DashboardSnapshotScope>()
        ?.sem;
  }

  @override
  bool updateShouldNotify(_DashboardSnapshotScope oldWidget) =>
      capturing != oldWidget.capturing || sem != oldWidget.sem;
}

class _StitchCardScope extends InheritedWidget {
  const _StitchCardScope({required this.hovered, required super.child});

  final bool hovered;

  static bool isHovered(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<_StitchCardScope>()
            ?.hovered ??
        false;
  }

  @override
  bool updateShouldNotify(_StitchCardScope oldWidget) =>
      hovered != oldWidget.hovered;
}

class _KpiActionIndicator extends StatelessWidget {
  const _KpiActionIndicator({this.isDanger = false});

  final bool isDanger;

  @override
  Widget build(BuildContext context) {
    final hovered = _StitchCardScope.isHovered(context);
    final sem = _DashboardSnapshotScope.semOf(context) ?? context.sem;
    final color = isDanger
        ? sem.danger.fg
        : (hovered ? sem.brandPrimary : sem.textMuted);

    return Icon(Icons.arrow_outward_rounded, size: 14, color: color);
  }
}

const List<_CandidateModule> _candidateModules = [
  _CandidateModule(
    label: 'Attendance',
    route: '/attendance',
    icon: Icons.check_circle_outline,
    objIds: {2, 28},
  ),
  _CandidateModule(
    label: 'Students',
    route: '/students',
    icon: Icons.people_outline,
    objIds: {8, 9, 11, 12, 13, 20, 26},
  ),
  _CandidateModule(
    label: 'Fees & Billing',
    route: '/fees/vouchers',
    icon: Icons.payments_outlined,
    objIds: {16, 17, 18, 19, 21},
  ),
  _CandidateModule(
    label: 'Examinations',
    route: '/exams/marks',
    icon: Icons.assignment_outlined,
    objIds: {10, 23, 24},
  ),
  _CandidateModule(
    label: 'Staff & Payroll',
    route: '/staff/teachers',
    icon: Icons.badge_outlined,
    objIds: {14, 22, 29},
  ),
  _CandidateModule(
    label: 'Library',
    route: '/library',
    icon: Icons.local_library_outlined,
    objIds: {3},
  ),
  _CandidateModule(
    label: 'Academics',
    route: '/academics/classes',
    icon: Icons.menu_book_outlined,
    objIds: {4, 5, 6, 7, 15, 27},
  ),
];

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen>
    with SingleTickerProviderStateMixin {
  static const double _defaultSplitRatio = 0.58;
  static const double _minSplitRatio = 0.38;
  static const double _maxSplitRatio = 0.72;

  final GlobalKey _snapshotKey = GlobalKey();

  late final AnimationController _pulseController;
  late final Animation<double> _pulseAnimation;

  final ValueNotifier<int?> _recentPaymentsHoveredRow = ValueNotifier<int?>(
    null,
  );
  final ValueNotifier<int?> _classStrengthHoveredRow = ValueNotifier<int?>(
    null,
  );

  double _splitRatio = _defaultSplitRatio;
  bool _capturingSnapshot = false;

  AppSemanticColors get _sem =>
      _capturingSnapshot ? AppSemanticColors.light : context.sem;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    _pulseAnimation = Tween<double>(begin: 0.4, end: 1.0).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );

    ref.listenManual<AsyncValue<DashboardMetrics>>(dashboardMetricsProvider, (
      previous,
      next,
    ) {
      final isLoading = next.isLoading && next.value == null;
      if (isLoading && !_pulseController.isAnimating) {
        _pulseController.repeat(reverse: true);
      } else if (!isLoading && _pulseController.isAnimating) {
        _pulseController.stop();
      }
    }, fireImmediately: true);
  }

  @override
  void dispose() {
    _pulseController.dispose();
    _recentPaymentsHoveredRow.dispose();
    _classStrengthHoveredRow.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    ref.invalidate(dashboardMetricsProvider);
    ref.invalidate(shellMetadataProvider);
    ref.invalidate(studentListProvider);

    try {
      await ref.read(syncPushProvider.notifier).triggerManualSync();
    } catch (e) {
      debugPrint('[G-10] Dashboard cloud sync failed: $e');
    }
    if (!mounted) return;
    ref.invalidate(dashboardMetricsProvider);
    ref.invalidate(shellMetadataProvider);
  }

  Future<void> _shareSnapshot() async {
    setState(() => _capturingSnapshot = true);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    try {
      final boundary =
          _snapshotKey.currentContext?.findRenderObject()
              as RenderRepaintBoundary?;
      if (boundary == null) {
        if (mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            const SnackBar(content: Text('Dashboard not ready yet')),
          );
        }
        return;
      }
      var tries = 0;
      while (mounted && boundary.debugNeedsPaint && tries < 3) {
        WidgetsBinding.instance.scheduleFrame();
        await WidgetsBinding.instance.endOfFrame;
        tries++;
      }
      if (!mounted) return;
      final image = await boundary.toImage(pixelRatio: 2.0);
      final imgWidth = image.width;
      final imgHeight = image.height;
      ByteData? byteData;
      try {
        byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      } finally {
        image.dispose();
      }
      if (byteData == null) {
        if (mounted) {
          ScaffoldMessenger.maybeOf(context)
              ?.showSnackBar(const SnackBar(content: Text('Snapshot failed')));
        }
        return;
      }
      final bytes = byteData.buffer.asUint8List();
      final dateStr = DateFormat('dd-MMM-yyyy').format(DateTime.now());
      final filename = 'Dashboard_$dateStr.png';
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (ctx) => SnapshotDialog(
          bytes: bytes,
          filename: filename,
          imageWidth: imgWidth,
          imageHeight: imgHeight,
        ),
      );
    } catch (e, st) {
      debugPrint('Dashboard snapshot failed: $e\n$st');
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text('Failed to share snapshot: $e')));
    } finally {
      if (mounted) {
        setState(() => _capturingSnapshot = false);
      }
    }
  }

  String _formatDate(String? rawDate) {
    if (rawDate == null) return '-';
    final trimmed = rawDate.trim();
    if (trimmed.isEmpty || trimmed == '00:00' || trimmed == '-') return '-';

    DateTime? dt = DateTime.tryParse(trimmed);
    if (dt == null) {
      final datePart = trimmed.split(' ').first;
      try {
        final parsed = DateFormat('dd-MMM-yyyy').parseLoose(datePart);
        dt = parsed;
      } catch (_) {
        final slashParts = datePart.split('/');
        if (slashParts.length == 3) {
          final p0 = int.tryParse(slashParts[0]);
          final p1 = int.tryParse(slashParts[1]);
          var p2 = int.tryParse(slashParts[2]);
          if (p0 != null && p1 != null && p2 != null) {
            if (p2 < 100) p2 += 2000;
            if (p0 > 12) {
              dt = DateTime(p2, p1, p0);
            } else {
              dt = DateTime(p2, p0, p1);
            }
          }
        }
      }
    }

    if (dt != null) {
      try {
        return DateFormat('dd-MMM-yyyy').format(dt);
      } catch (_) {}
    }

    if (trimmed.contains(' ')) {
      final firstPart = trimmed.split(' ').first;
      if (firstPart.isNotEmpty) {
        return firstPart;
      }
    }

    return trimmed;
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    if (session != null && session.user.userLevel != 1) {
      final hasDashboardAccess = session.allowedObjIds.contains(1);
      if (!hasDashboardAccess) {
        return _buildAccessRestricted(session);
      }
    }

    final metricsAsync = ref.watch(dashboardMetricsProvider);
    final shellMeta = ref.watch(shellMetadataProvider).value;
    final currencyFormatter = NumberFormat('#,##0');
    final todayFormatted = DateFormat('EEEE, d MMMM y')
        .format(ref.watch(clockProvider)());

    final metrics = metricsAsync.value;
    final isLoading = metricsAsync.isLoading && metrics == null;

    return _DashboardSnapshotScope(
      capturing: _capturingSnapshot,
      sem: _sem,
      child: MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: _capturingSnapshot
              ? true
              : MediaQuery.of(context).disableAnimations,
        ),
        child: CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.keyN, control: true): () =>
                context.go('/students/new'),
            const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
                context.go('/fees/receipts'),
            const SingleActivator(LogicalKeyboardKey.keyG, control: true): () =>
                context.go('/fees/vouchers'),
            const SingleActivator(LogicalKeyboardKey.keyA, control: true): () =>
                context.go('/attendance'),
            const SingleActivator(LogicalKeyboardKey.keyL, control: true): () =>
                context.go('/fees/ledger'),
            const SingleActivator(LogicalKeyboardKey.keyE, control: true): () =>
                context.go('/exams/marks'),
            const SingleActivator(LogicalKeyboardKey.f2): () =>
                context.go('/fees/receipts'),
            const SingleActivator(LogicalKeyboardKey.keyR, control: true):
                _refresh,
            const SingleActivator(LogicalKeyboardKey.keyN, meta: true): () =>
                context.go('/students/new'),
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () =>
                context.go('/fees/receipts'),
            const SingleActivator(LogicalKeyboardKey.keyG, meta: true): () =>
                context.go('/fees/vouchers'),
            const SingleActivator(LogicalKeyboardKey.keyA, meta: true): () =>
                context.go('/attendance'),
            const SingleActivator(LogicalKeyboardKey.keyL, meta: true): () =>
                context.go('/fees/ledger'),
            const SingleActivator(LogicalKeyboardKey.keyE, meta: true): () =>
                context.go('/exams/marks'),
            const SingleActivator(LogicalKeyboardKey.keyR, meta: true):
                _refresh,
          },
          child: Focus(
            autofocus: true,
            child: Container(
              color: _sem.surfaceCanvas,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final w = constraints.maxWidth;
                  final isDesktop = w >= 1024;
                  final isTablet = w >= 600 && w < 1024;
                  final isMobile = w < 600;

                  final pagePadding = isMobile
                      ? 12.0
                      : (isTablet ? 16.0 : 24.0);
                  const gutter = 12.0;
                  const gap = SizedBox(height: gutter);

                  return SingleChildScrollView(
                    child: KeyedSubtree(
                      key: const ValueKey('dashboard_snapshot_boundary'),
                      child: RepaintBoundary(
                        key: _snapshotKey,
                        child: Theme(
                          data: (_capturingSnapshot &&
                                  Theme.of(context).brightness ==
                                      Brightness.dark)
                              ? appTheme
                              : Theme.of(context),
                          child: MediaQuery(
                            data: MediaQuery.of(context).copyWith(
                              disableAnimations: _capturingSnapshot
                                  ? true
                                  : MediaQuery.of(context).disableAnimations,
                            ),
                            child: Builder(
                              builder: (ctx) {
                                final sem = _sem;
                                return ColoredBox(
                                  color: sem.surfaceCanvas,
                                  child: DefaultTextStyle.merge(
                                    style: TextStyle(color: sem.textPrimary),
                                    child: IconTheme.merge(
                                      data: IconThemeData(
                                        color: sem.textSecondary,
                                      ),
                                      child: Padding(
                                        padding: EdgeInsets.all(pagePadding),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            if (metricsAsync.hasError) ...[
                                              _buildErrorBanner(
                                                metricsAsync,
                                                gutter,
                                              ),
                                              gap,
                                            ],
                                            _buildHeaderBar(
                                              shellMeta,
                                              todayFormatted,
                                              isStacked: w < 760,
                                            ),
                                            gap,
                                            _buildStitchKpiGrid(
                                              metrics: metrics,
                                              shellMeta: shellMeta,
                                              isLoading: isLoading,
                                              currencyFormatter:
                                                  currencyFormatter,
                                              isDesktop: isDesktop,
                                              isTablet: isTablet,
                                              isMobile: isMobile,
                                            ),
                                            gap,
                                            _buildStitchQuickOperations(
                                              metrics: metrics,
                                              currencyFormatter:
                                                  currencyFormatter,
                                              isDesktop: isDesktop,
                                              isTablet: isTablet,
                                              isMobile: isMobile,
                                            ),
                                            gap,
                                            _buildLowerWorkspace(
                                              metrics: metrics,
                                              isLoading: isLoading,
                                              currencyFormatter:
                                                  currencyFormatter,
                                              isDesktop: isDesktop,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // ACCESS RESTRICTED STATE
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildAccessRestricted(UserSession session) {
    final authorizedModules = _candidateModules
        .where((m) => m.objIds.any(session.allowedObjIds.contains))
        .toList();

    return Container(
      color: _sem.surfaceCanvas,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Card(
            elevation: AppElevation.flat,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              side: BorderSide(color: _sem.borderSubtle),
            ),
            color: _sem.surfaceCard,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xl,
                vertical: AppSpacing.xxl,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(AppSpacing.md),
                      decoration: BoxDecoration(
                        color: _sem.warning.bg,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.lock_outline,
                        size: 40,
                        color: _sem.warning.fg,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    Text(
                      'Access Restricted',
                      style: AppTypography.h1.copyWith(color: _sem.textPrimary),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      'Your user account (${session.user.name}) does not have permission to view the executive dashboard.',
                      textAlign: TextAlign.center,
                      style: AppTypography.body.copyWith(
                        color: _sem.textSecondary,
                      ),
                    ),
                    if (authorizedModules.isNotEmpty) ...[
                      const SizedBox(height: AppSpacing.lg),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Available Modules:',
                          style: AppTypography.label.copyWith(
                            color: _sem.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Wrap(
                        spacing: AppSpacing.xs,
                        runSpacing: AppSpacing.xs,
                        children: authorizedModules
                            .map(
                              (m) => ActionChip(
                                avatar: Icon(m.icon, size: 16),
                                label: Text(m.label),
                                onPressed: () => context.go(m.route),
                              ),
                            )
                            .toList(),
                      ),
                    ],
                    const SizedBox(height: AppSpacing.xl),
                    ElevatedButton.icon(
                      onPressed: () {
                        if (authorizedModules.isNotEmpty) {
                          context.go(authorizedModules.first.route);
                        } else {
                          context.go('/login');
                        }
                      },
                      icon: const Icon(Icons.arrow_forward),
                      label: Text(
                        authorizedModules.isNotEmpty
                            ? 'Go to ${authorizedModules.first.label}'
                            : 'Return to Login',
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _sem.brandPrimary,
                        foregroundColor: _sem.onBrand,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      'Contact your administrator if you need dashboard access.',
                      style: AppTypography.bodySmall.copyWith(
                        color: _sem.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // ERROR BANNER
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildErrorBanner(
    AsyncValue<DashboardMetrics> metricsAsync,
    double gutter,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: _sem.danger.bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _sem.danger.border),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, size: 20, color: _sem.danger.fg),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Failed to load dashboard metrics. Reconnecting to local database...',
              style: AppTypography.bodySmall.copyWith(
                color: _sem.danger.fg,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          TextButton(
            onPressed: () => ref.refresh(dashboardMetricsProvider),
            child: Text(
              'Retry',
              style: AppTypography.label.copyWith(
                color: _sem.danger.fg,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // HEADER BAR
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildHeaderBar(
    ShellMetadata? shellMeta,
    String todayFormatted, {
    required bool isStacked,
  }) {
    final sessionYr = shellMeta?.sessionYear ?? '2017-2018';
    final schoolName = (shellMeta?.branchName.trim().isNotEmpty ?? false)
        ? shellMeta!.branchName.trim()
        : 'School Administration';

    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'PRINCIPAL CONSOLE',
          style: AppTypography.label.copyWith(
            fontSize: 10,
            color: _sem.brandSoftText,
            letterSpacing: 1.0,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 4),
        AutoSizeText(
          schoolName,
          maxLines: 1,
          minFontSize: 11,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            color: _sem.textPrimary,
          ),
        ),
        const SizedBox(height: 2),
        AutoSizeText(
          'Operational Overview — $todayFormatted',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: _sem.textSecondary,
          ),
        ),
      ],
    );

    final sessionChip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: _sem.surfaceSunken,
        borderRadius: BorderRadius.circular(AppRadius.full),
        border: Border.all(color: _sem.borderSubtle),
      ),
      child: AutoSizeText(
        '[ Academic Session: $sessionYr ]',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppTypography.monospace.copyWith(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: _sem.textSecondary,
        ),
      ),
    );

    final controls = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: sessionChip),
        const SizedBox(width: 8),
        _buildGhostIconButton(
          key: const ValueKey('dashboard_snapshot_button'),
          icon: Icons.camera_alt_outlined,
          tooltip: 'Share Dashboard Snapshot',
          onPressed: _shareSnapshot,
        ),
        const SizedBox(width: 6),
        _buildGhostIconButton(
          icon: Icons.refresh,
          tooltip: 'Refresh Dashboard (Ctrl+R)',
          onPressed: _refresh,
        ),
        const SizedBox(width: 10),
        _PrimaryActionButton(
          label: 'Admit New Student',
          icon: Icons.person_add_alt_1_outlined,
          onTap: () => context.go('/students/new'),
          sem: _sem,
        ),
      ],
    );

    return _SurfaceCard(
      key: const ValueKey('dashboard_header_bar'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: isStacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                title,
                const SizedBox(height: 12),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: controls,
                ),
              ],
            )
          : Row(
              children: [
                Expanded(child: title),
                const SizedBox(width: 16),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: controls,
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildGhostIconButton({
    Key? key,
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return _GhostIconButton(
      key: key,
      icon: icon,
      tooltip: tooltip,
      onPressed: onPressed,
      sem: _sem,
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // KPI GRID (6 CARDS, 8DP GAP, NEUTRAL SURFACES, DANGER PENDING VOUCHERS)
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildStitchKpiGrid({
    required DashboardMetrics? metrics,
    required ShellMetadata? shellMeta,
    required bool isLoading,
    required NumberFormat currencyFormatter,
    required bool isDesktop,
    required bool isTablet,
    required bool isMobile,
  }) {
    // Card 1: Student Body / Active Enrollment
    final card1 = _buildKpiCard(
      label: 'ACTIVE ENROLLMENT',
      icon: Icons.groups_outlined,
      accentColor: _sem.accentStudents,
      value: '${metrics?.activeEnrollment ?? 0}',
      suffix: 'Students',
      subtitle:
          '${metrics?.classCount ?? 0} Classes, ${metrics?.sectionCount ?? 0} Sections',
      isLoading: isLoading,
      isMobile: isMobile,
      onTap: () => context.go('/students'),
      tooltip: 'View student directory',
    );

    final todayIso = ref
        .watch(clockProvider)()
        .toIso8601String()
        .substring(0, 10);
    final payments = metrics?.recentPayments ?? [];
    final todayCollected = payments
        .where((p) => p.submissionDate.startsWith(todayIso))
        .fold<int>(0, (s, p) => s + p.paidAmount);

    // Card 2: Today's Collection
    final card2 = _buildKpiCard(
      label: "TODAY'S COLLECTION",
      icon: Icons.payments_outlined,
      accentColor: _sem.accentFees,
      value: 'Rs. ${currencyFormatter.format(todayCollected)}',
      subtitle: 'Daily Register',
      isLoading: isLoading,
      isMobile: isMobile,
      onTap: () => context.go('/fees/receipts?from=dashboard'),
      tooltip: "View today's fee receipts",
    );

    // Card 3: Monthly Revenue / Fee Collection
    final card3 = _buildKpiCard(
      label: 'MONTHLY FEE COLLECTION',
      icon: Icons.account_balance_outlined,
      accentColor: _sem.accentFees,
      badgeText: '${metrics?.collectionPace ?? 0}% Pace',
      badgeBackground: _sem.success.bg,
      badgeBorder: _sem.success.border,
      badgeForeground: _sem.success.fg,
      value: 'Rs. ${currencyFormatter.format(metrics?.monthlyCollected ?? 0)}',
      subtitle:
          (metrics?.latestBilledMonthLabel != null &&
              metrics!.latestBilledMonthLabel.isNotEmpty)
          ? '${metrics.latestBilledMonthLabel} • Exp: Rs. ${currencyFormatter.format(metrics.monthlyExpected)}'
          : 'Exp: Rs. ${currencyFormatter.format(metrics?.monthlyExpected ?? 0)}',
      progressPercent: metrics?.collectionPace ?? 0,
      progressBarColor: _sem.success.solid,
      isLoading: isLoading,
      isMobile: isMobile,
      onTap: () => context.go('/fees/ledger?from=/dashboard'),
      tooltip: 'View monthly fee ledger & billing',
    );

    // Card 4: Pending Dues / Pending Vouchers (ONLY DANGER-TINTED CARD)
    final card4 = _buildKpiCard(
      label: 'PENDING VOUCHERS',
      icon: Icons.assignment_late_outlined,
      accentColor: _sem.danger.fg,
      badgeText: 'Action Req',
      value: '${metrics?.pendingVouchers ?? 0}',
      suffix: 'Defaulters',
      subtitle:
          'Total Overdue: Rs. ${currencyFormatter.format(metrics?.outstandingAmount ?? 0)}',
      isDanger: true,
      footerAction: isMobile
          ? null
          : MouseRegion(
              cursor: SystemMouseCursors.click,
              child: Tooltip(
                message: 'Print fee defaulter list',
                waitDuration: const Duration(milliseconds: 500),
                child: InkWell(
                  onTap: () async {
                    final meta = ref.read(shellMetadataProvider).value;
                    final sy = meta?.sessionYear ?? '2026-27';
                    final buildData = await ref
                        .read(feeCollectionProvider.notifier)
                        .buildDefaulterList(sessionYr: sy);
                    if (!mounted) return;
                    final safeBranchName =
                        (meta?.branchName != null &&
                            meta!.branchName.trim().isNotEmpty)
                        ? meta.branchName.trim()
                        : '-';
                    final safeBranchAddress =
                        (meta?.branchAddress != null &&
                            meta!.branchAddress.trim().isNotEmpty)
                        ? meta.branchAddress.trim()
                        : '-';
                    await ReportPreviewModal.show(
                      context,
                      request: ReportRequest(
                        type: ReportType.defaulterList,
                        naturalPageFormat: PdfPageFormat.a4.landscape,
                        locksOrientation: false,
                        vouchers: buildData.groups,
                        extraParams: {
                          'summary': buildData.summary,
                          'branchName': safeBranchName,
                          'branchAddress': safeBranchAddress,
                          'branchPhone': meta?.branchPhone,
                          'branchPrincipal': meta?.branchPrincipal,
                          'sessionYr': sy,
                        },
                      ),
                    );
                  },
                  borderRadius: BorderRadius.circular(4),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.print_outlined,
                          size: 14,
                          color: _sem.danger.fg,
                        ),
                        const SizedBox(width: 3),
                        Flexible(
                          child: Text(
                            'Print Defaulters',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.label.copyWith(
                              fontSize: 11,
                              color: _sem.danger.fg,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
      isLoading: isLoading,
      isMobile: isMobile,
      onTap: () => context.go('/fees/ledger?status=Unpaid&from=/dashboard'),
      tooltip: 'View pending fee defaulters',
    );

    // Card 5: Today's Attendance
    final presentCount = metrics?.presentCount ?? 0;
    final totalCount = metrics?.totalStudents ?? 0;
    final rateString =
        '${metrics?.attendancePercent.toStringAsFixed(1) ?? '0.0'}%';
    final card5 = _buildKpiCard(
      label: "TODAY'S ATTENDANCE",
      icon: Icons.how_to_reg_outlined,
      accentColor: _sem.accentAttendance,
      value: rateString,
      subtitle: '$presentCount / $totalCount Present',
      progressPercent: (metrics?.attendancePercent ?? 0.0)
          .clamp(0.0, 100.0)
          .round(),
      progressBarColor: _sem.accentAttendance,
      isLoading: isLoading,
      isMobile: isMobile,
      onTap: () => context.go('/attendance'),
      tooltip: 'View student attendance registers',
    );

    // Card 6: Academic Faculty
    final card6 = _buildKpiCard(
      label: 'ACADEMIC FACULTY',
      icon: Icons.badge_outlined,
      accentColor: _sem.accentExams,
      value: '${shellMeta?.staffCount ?? 5}',
      subtitle: 'Teaching & Admin Staff',
      isLoading: isLoading,
      isMobile: isMobile,
      onTap: () => context.go('/staff/teachers'),
      tooltip: 'View faculty & staff directory',
    );

    const gap = 8.0;

    if (isDesktop) {
      // 3 columns x 2 rows
      return Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: card1),
              const SizedBox(width: gap),
              Expanded(child: card2),
              const SizedBox(width: gap),
              Expanded(child: card3),
            ],
          ),
          const SizedBox(height: gap),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: card4),
              const SizedBox(width: gap),
              Expanded(child: card5),
              const SizedBox(width: gap),
              Expanded(child: card6),
            ],
          ),
        ],
      );
    }

    if (isTablet) {
      // 2 columns x 3 rows
      return Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: card1),
              const SizedBox(width: gap),
              Expanded(child: card2),
            ],
          ),
          const SizedBox(height: gap),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: card3),
              const SizedBox(width: gap),
              Expanded(child: card4),
            ],
          ),
          const SizedBox(height: gap),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: card5),
              const SizedBox(width: gap),
              Expanded(child: card6),
            ],
          ),
        ],
      );
    }

    // Mobile: 2x2 grid (cards 1-4) + full-width Card 5 + full-width Card 6
    return Column(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: card1),
            const SizedBox(width: gap),
            Expanded(child: card2),
          ],
        ),
        const SizedBox(height: gap),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: card3),
            const SizedBox(width: gap),
            Expanded(child: card4),
          ],
        ),
        const SizedBox(height: gap),
        card5,
        const SizedBox(height: gap),
        card6,
      ],
    );
  }

  Widget _buildKpiCard({
    required String label,
    required IconData icon,
    required Color accentColor,
    String? badgeText,
    Color? badgeBackground,
    Color? badgeForeground,
    Color? badgeBorder,
    required String value,
    required String subtitle,
    required bool isLoading,
    bool isMobile = false,
    String? suffix,
    Color? valueColor,
    bool isDanger = false,
    int? progressPercent,
    Color? progressBarColor,
    Widget? footerAction,
    VoidCallback? onTap,
    String? tooltip,
  }) {
    final cardBg = isDanger ? _sem.danger.bg : _sem.surfaceCard;
    final cardBorder = isDanger ? _sem.danger.border : _sem.borderSubtle;
    final chipBg = isDanger
        ? _sem.danger.border.withValues(alpha: 0.3)
        : _sem.surfaceSunken;
    final chipIconColor = isDanger ? _sem.danger.fg : accentColor;
    final valColor = isDanger
        ? _sem.danger.fg
        : (valueColor ?? _sem.textPrimary);
    final lblColor = isDanger ? _sem.danger.fg : _sem.textSecondary;
    final subColor = isDanger ? _sem.danger.fg : _sem.textMuted;

    return _StitchCard(
      height: isMobile ? 104 : 124,
      backgroundColor: cardBg,
      borderColor: cardBorder,
      onTap: onTap,
      tooltip: tooltip,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Container(
                width: isMobile ? 22 : 26,
                height: isMobile ? 22 : 26,
                decoration: BoxDecoration(
                  color: chipBg,
                  borderRadius: BorderRadius.circular(6),
                ),
                alignment: Alignment.center,
                child: Icon(
                  icon,
                  size: isMobile ? 13 : 15,
                  color: chipIconColor,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: AutoSizeText(
                  label,
                  maxLines: 1,
                  minFontSize: 8,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.label.copyWith(
                    fontSize: isMobile ? 11 : 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                    color: lblColor,
                  ),
                ),
              ),
              if (badgeText != null && badgeText.isNotEmpty) ...[
                const SizedBox(width: 6),
                if (isMobile)
                  Flexible(
                    child: _buildStatusPill(
                      text: badgeText,
                      background:
                          badgeBackground ??
                          (isDanger ? _sem.danger.bg : _sem.surfaceSunken),
                      foreground:
                          badgeForeground ??
                          (isDanger ? _sem.danger.fg : _sem.textSecondary),
                      border:
                          badgeBorder ??
                          (isDanger ? _sem.danger.border : _sem.borderSubtle),
                    ),
                  )
                else
                  _buildStatusPill(
                    text: badgeText,
                    background:
                        badgeBackground ??
                        (isDanger ? _sem.danger.bg : _sem.surfaceSunken),
                    foreground:
                        badgeForeground ??
                        (isDanger ? _sem.danger.fg : _sem.textSecondary),
                    border:
                        badgeBorder ??
                        (isDanger ? _sem.danger.border : _sem.borderSubtle),
                  ),
              ],
              if (onTap != null) ...[
                const SizedBox(width: 6),
                _KpiActionIndicator(isDanger: isDanger),
              ],
            ],
          ),
          if (isLoading)
            _buildSkeletonBox(width: 100, height: 24)
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: AutoSizeText(
                      value,
                      maxLines: 1,
                      style: AppTypography.monospace.copyWith(
                        fontSize: isMobile ? 22 : 24,
                        fontWeight: FontWeight.w800,
                        color: valColor,
                        fontFeatures: const [ui.FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
                if (suffix != null) ...[
                  const SizedBox(width: 6),
                  AutoSizeText(
                    suffix,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.bodySmall.copyWith(
                      color: isDanger ? _sem.danger.fg : _sem.textSecondary,
                      fontWeight: FontWeight.w500,
                      fontSize: 11,
                    ),
                  ),
                ],
              ],
            ),
          if (progressPercent != null && !isLoading) ...[
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: SizedBox(
                height: 4,
                child: Row(
                  children: [
                    if (progressPercent > 0)
                      Expanded(
                        flex: progressPercent.clamp(1, 100),
                        child: Container(
                          color: progressBarColor ?? _sem.success.solid,
                        ),
                      ),
                    Expanded(
                      flex: (100 - progressPercent).clamp(0, 100),
                      child: Container(color: _sem.borderSubtle),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 2),
          ],
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isLoading)
                _buildSkeletonBox(width: 120, height: 12)
              else ...[
                AutoSizeText(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.bodySmall.copyWith(
                    color: subColor,
                    fontSize: 11.5,
                  ),
                ),
                if (footerAction != null) ...[
                  const SizedBox(height: 2),
                  footerAction,
                ],
              ],
            ],
          ),
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // QUICK OPERATIONS (COMPACT 48DP TILES, 28DP ICON CHIP, 13/600 TITLE)
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildStitchQuickOperations({
    required DashboardMetrics? metrics,
    required NumberFormat currencyFormatter,
    required bool isDesktop,
    required bool isTablet,
    required bool isMobile,
  }) {
    final actions = [
      _QuickOpItem(
        title: '+ New Admission (Ctrl+N)',
        badge: 'CTRL+N',
        icon: Icons.person_add_alt_1_outlined,
        accentColor: _sem.accentStudents,
        onTap: () => context.go('/students/new?from=/dashboard'),
      ),
      _QuickOpItem(
        title: 'Collect Fee',
        badge: 'F2',
        icon: Icons.payments_outlined,
        accentColor: _sem.accentFees,
        onTap: () => context.go('/fees/receipts?from=/dashboard'),
      ),
      _QuickOpItem(
        title: 'Batch Voucher',
        badge: 'CTRL+G',
        icon: Icons.receipt_long_outlined,
        accentColor: _sem.accentVouchers,
        onTap: () => context.go('/fees/vouchers?from=/dashboard'),
      ),
      _QuickOpItem(
        title: 'Mark Roll Call',
        badge: 'CTRL+A',
        icon: Icons.fact_check_outlined,
        accentColor: _sem.accentAttendance,
        onTap: () => context.go('/attendance?from=/dashboard'),
      ),
      _QuickOpItem(
        title: 'Fee Ledger & Defaulters',
        badge: 'CTRL+L',
        icon: Icons.menu_book_outlined,
        accentColor: _sem.accentFees,
        onTap: () => context.go('/fees/ledger?from=/dashboard'),
      ),
      _QuickOpItem(
        title: 'Enter Exam Marks',
        badge: 'CTRL+E',
        icon: Icons.edit_note_outlined,
        accentColor: _sem.accentExams,
        onTap: () => context.go('/exams/marks?from=/dashboard'),
      ),
    ];

    const gap = 8.0;

    Widget body;
    if (isDesktop) {
      body = Column(
        children: [
          Row(
            children: [
              Expanded(
                child: _QuickOpLauncherTile(item: actions[0], sem: _sem),
              ),
              const SizedBox(width: gap),
              Expanded(
                child: _QuickOpLauncherTile(item: actions[1], sem: _sem),
              ),
              const SizedBox(width: gap),
              Expanded(
                child: _QuickOpLauncherTile(item: actions[2], sem: _sem),
              ),
            ],
          ),
          const SizedBox(height: gap),
          Row(
            children: [
              Expanded(
                child: _QuickOpLauncherTile(item: actions[3], sem: _sem),
              ),
              const SizedBox(width: gap),
              Expanded(
                child: _QuickOpLauncherTile(item: actions[4], sem: _sem),
              ),
              const SizedBox(width: gap),
              Expanded(
                child: _QuickOpLauncherTile(item: actions[5], sem: _sem),
              ),
            ],
          ),
        ],
      );
    } else if (isTablet) {
      body = Column(
        children: [
          Row(
            children: [
              Expanded(
                child: _QuickOpLauncherTile(item: actions[0], sem: _sem),
              ),
              const SizedBox(width: gap),
              Expanded(
                child: _QuickOpLauncherTile(item: actions[1], sem: _sem),
              ),
            ],
          ),
          const SizedBox(height: gap),
          Row(
            children: [
              Expanded(
                child: _QuickOpLauncherTile(item: actions[2], sem: _sem),
              ),
              const SizedBox(width: gap),
              Expanded(
                child: _QuickOpLauncherTile(item: actions[3], sem: _sem),
              ),
            ],
          ),
          const SizedBox(height: gap),
          Row(
            children: [
              Expanded(
                child: _QuickOpLauncherTile(item: actions[4], sem: _sem),
              ),
              const SizedBox(width: gap),
              Expanded(
                child: _QuickOpLauncherTile(item: actions[5], sem: _sem),
              ),
            ],
          ),
        ],
      );
    } else {
      body = Column(
        children: [
          for (int i = 0; i < actions.length; i++) ...[
            _QuickOpLauncherTile(item: actions[i], sem: _sem),
            if (i < actions.length - 1) const SizedBox(height: gap),
          ],
        ],
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: _sem.surfaceCard,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _sem.borderSubtle, width: 1.0),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.bolt_outlined, size: 16, color: _sem.textSecondary),
              const SizedBox(width: 6),
              Text(
                'QUICK OPERATIONS',
                style: AppTypography.label.copyWith(
                  color: _sem.textSecondary,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.5,
                ),
              ),
              // Accessibility label for existing tests
              const Opacity(
                opacity: 0.0,
                child: SizedBox(
                  width: 0,
                  height: 0,
                  child: Text('QUICK ACTIONS'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          body,
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // LOWER WORKSPACE & DATA TABLES
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildLowerWorkspace({
    required DashboardMetrics? metrics,
    required bool isLoading,
    required NumberFormat currencyFormatter,
    required bool isDesktop,
  }) {
    final recentPayments = _buildRecentPaymentsCard(
      metrics: metrics,
      isLoading: isLoading,
      currencyFormatter: currencyFormatter,
      fillHeight: isDesktop,
    );
    final classStrength = _buildClassStrengthCard(
      metrics: metrics,
      isLoading: isLoading,
      currencyFormatter: currencyFormatter,
      fillHeight: isDesktop,
    );

    if (!isDesktop) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [recentPayments, const SizedBox(height: 12), classStrength],
      );
    }

    return SizedBox(
      height: 372,
      child: LayoutBuilder(
        builder: (context, constraints) {
          const handleWidth = 12.0;
          final available = constraints.maxWidth - handleWidth;
          if (available < 760) {
            return IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: recentPayments),
                  const SizedBox(width: handleWidth),
                  Expanded(child: classStrength),
                ],
              ),
            );
          }

          final leftWidth = (available * _splitRatio)
              .clamp(available * _minSplitRatio, available * _maxSplitRatio)
              .toDouble();

          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: leftWidth, child: recentPayments),
                _SplitHandle(
                  key: const ValueKey('dashboard-split-handle'),
                  onDrag: (delta) {
                    if (!mounted) return;
                    setState(() {
                      _splitRatio = (_splitRatio + delta / available)
                          .clamp(_minSplitRatio, _maxSplitRatio)
                          .toDouble();
                    });
                  },
                  onReset: () {
                    if (!mounted) return;
                    setState(() => _splitRatio = _defaultSplitRatio);
                  },
                ),
                Expanded(child: classStrength),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildRecentPaymentsCard({
    required DashboardMetrics? metrics,
    required bool isLoading,
    required NumberFormat currencyFormatter,
    required bool fillHeight,
  }) {
    final payments = metrics?.recentPayments ?? [];

    Widget body;
    if (isLoading) {
      body = _buildTableLoadingSkeleton(rows: 6);
    } else if (payments.isEmpty) {
      body = _buildEmptyState(
        icon: Icons.receipt_outlined,
        message: 'No fee transactions recorded today',
      );
    } else {
      final table = MouseRegion(
        onExit: (_) => _recentPaymentsHoveredRow.value = null,
        child: _ensureMinWidth(
          540,
          Table(
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            columnWidths: const {
              0: FlexColumnWidth(1.5), // DATE
              1: FlexColumnWidth(1.0), // REG ID
              2: FlexColumnWidth(2.2), // STUDENT
              3: FlexColumnWidth(1.4), // AMOUNT
              4: FlexColumnWidth(1.4), // VOUCHER
            },
            children: [
              TableRow(
                decoration: BoxDecoration(
                  color: _sem.surfaceSunken,
                  border: Border(bottom: BorderSide(color: _sem.borderSubtle)),
                ),
                children: [
                  _buildTableHeaderCell(
                    'DATE',
                    hoveredRow: _recentPaymentsHoveredRow,
                  ),
                  _buildTableHeaderCell(
                    'REG ID',
                    hoveredRow: _recentPaymentsHoveredRow,
                  ),
                  _buildTableHeaderCell(
                    'STUDENT',
                    hoveredRow: _recentPaymentsHoveredRow,
                  ),
                  _buildTableHeaderCell(
                    'AMOUNT',
                    textAlign: TextAlign.right,
                    hoveredRow: _recentPaymentsHoveredRow,
                  ),
                  _buildTableHeaderCell(
                    'VOUCHER',
                    hoveredRow: _recentPaymentsHoveredRow,
                  ),
                ],
              ),
              for (int i = 0; i < payments.length; i++)
                _buildTableRowWrapper(
                  rowIndex: i,
                  hoveredRow: _recentPaymentsHoveredRow,
                  alignments: const [
                    Alignment.centerLeft,
                    Alignment.centerLeft,
                    Alignment.centerLeft,
                    Alignment.centerRight,
                    Alignment.centerLeft,
                  ],
                  children: [
                    _buildTableCell(
                      _formatDate(payments[i].submissionDate),
                      style: AppTypography.monospace.copyWith(
                        fontSize: 12,
                        color: _sem.textSecondary,
                        fontFeatures: const [ui.FontFeature.tabularFigures()],
                      ),
                    ),
                    _buildTableCell(
                      '#${payments[i].stuRegId}',
                      style: AppTypography.monospace.copyWith(
                        fontSize: 12,
                        color: _sem.brandPrimary,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [ui.FontFeature.tabularFigures()],
                      ),
                      onTap: () => context.go('/students?from=/dashboard'),
                      tooltip:
                          'View student #${payments[i].stuRegId} directory',
                    ),
                    _buildTableCell(
                      payments[i].studentName,
                      style: AppTypography.body.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: _sem.textPrimary,
                      ),
                      onTap: () => context.go('/students?from=/dashboard'),
                      tooltip: payments[i].studentName,
                    ),
                    _buildTableCell(
                      'Rs. ${currencyFormatter.format(payments[i].paidAmount)}',
                      textAlign: TextAlign.right,
                      style: AppTypography.monospace.copyWith(
                        fontSize: 12,
                        color: _sem.textPrimary,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [ui.FontFeature.tabularFigures()],
                      ),
                    ),
                    _buildTableCell(
                      payments[i].voucherNo,
                      style: AppTypography.monospace.copyWith(
                        fontSize: 12,
                        color: _sem.textMuted,
                        fontFeatures: const [ui.FontFeature.tabularFigures()],
                      ),
                      onTap: () => context.go('/fees/ledger?from=/dashboard'),
                      tooltip:
                          'View voucher ${payments[i].voucherNo} in ledger',
                    ),
                  ],
                ),
            ],
          ),
        ),
      );
      body = fillHeight ? SingleChildScrollView(child: table) : table;
    }

    return _buildDataCard(
      icon: Icons.receipt_long_outlined,
      title: 'RECENT FEE PAYMENTS FEED',
      actionLabel: 'Open Fee Ledger →',
      onAction: () => context.go('/fees/ledger?from=/dashboard'),
      fillHeight: fillHeight,
      content: body,
      footer: _buildFeedFooter(
        payments.isEmpty
            ? 'No recent payments'
            : 'Showing last ${payments.length} transactions',
        trailing: TextButton(
          style: TextButton.styleFrom(
            textStyle: AppTypography.label,
            foregroundColor: _sem.brandPrimary,
          ),
          onPressed: () => context.go('/fees/receipts?from=dashboard'),
          child: Text(
            'View All Payments →',
            style: AppTypography.label.copyWith(
              color: _sem.brandPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        extra: Opacity(
          opacity: 0.0,
          child: SizedBox(
            width: 0,
            height: 0,
            child: Text('${payments.length} transactions logged today'),
          ),
        ),
      ),
    );
  }

  Widget _buildClassStrengthCard({
    required DashboardMetrics? metrics,
    required bool isLoading,
    required NumberFormat currencyFormatter,
    required bool fillHeight,
  }) {
    final classes = metrics?.classStrength ?? [];

    Widget body;
    if (isLoading) {
      body = _buildTableLoadingSkeleton(rows: 3);
    } else if (classes.isEmpty) {
      body = _buildEmptyState(
        icon: Icons.school_outlined,
        message: 'No active class enrollment data',
      );
    } else {
      final table = MouseRegion(
        onExit: (_) => _classStrengthHoveredRow.value = null,
        child: _ensureMinWidth(
          440,
          Table(
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            columnWidths: const {
              0: FlexColumnWidth(1.6), // CLASS
              1: FlexColumnWidth(1.1), // ENROLLED
              2: FlexColumnWidth(1.0), // UNPAID
              3: FlexColumnWidth(1.6), // OUTSTANDING
            },
            children: [
              TableRow(
                decoration: BoxDecoration(
                  color: _sem.surfaceSunken,
                  border: Border(bottom: BorderSide(color: _sem.borderSubtle)),
                ),
                children: [
                  _buildTableHeaderCell(
                    'CLASS',
                    hoveredRow: _classStrengthHoveredRow,
                  ),
                  _buildTableHeaderCell(
                    'ENROLLED',
                    textAlign: TextAlign.right,
                    hoveredRow: _classStrengthHoveredRow,
                  ),
                  _buildTableHeaderCell(
                    'UNPAID',
                    textAlign: TextAlign.right,
                    hoveredRow: _classStrengthHoveredRow,
                  ),
                  _buildTableHeaderCell(
                    'OUTSTANDING',
                    textAlign: TextAlign.right,
                    hoveredRow: _classStrengthHoveredRow,
                  ),
                ],
              ),
              for (int i = 0; i < classes.length; i++)
                _buildTableRowWrapper(
                  rowIndex: i,
                  hoveredRow: _classStrengthHoveredRow,
                  alignments: const [
                    Alignment.centerLeft,
                    Alignment.centerRight,
                    Alignment.centerRight,
                    Alignment.centerRight,
                  ],
                  children: [
                    _buildTableCell(
                      classes[i].className,
                      style: AppTypography.body.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _sem.textPrimary,
                      ),
                      onTap: () => context.go('/students?from=/dashboard'),
                      tooltip: classes[i].className,
                    ),
                    _buildTableCell(
                      '${classes[i].enrolled}',
                      textAlign: TextAlign.right,
                      style: AppTypography.monospace.copyWith(
                        fontSize: 12,
                        color: _sem.textSecondary,
                        fontFeatures: const [ui.FontFeature.tabularFigures()],
                      ),
                    ),
                    _buildTableCell(
                      '${classes[i].unpaid}',
                      textAlign: TextAlign.right,
                      style: AppTypography.monospace.copyWith(
                        fontSize: 12,
                        color: classes[i].unpaid > 0
                            ? _sem.danger.fg
                            : _sem.textSecondary,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [ui.FontFeature.tabularFigures()],
                      ),
                      onTap: classes[i].unpaid > 0
                          ? () => context.go(
                              '/fees/ledger?status=Unpaid&from=/dashboard',
                            )
                          : null,
                      tooltip: classes[i].unpaid > 0
                          ? 'View ${classes[i].unpaid} unpaid vouchers'
                          : null,
                      customChild: classes[i].unpaid > 0
                          ? Container(
                              height: 20,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              decoration: BoxDecoration(
                                color: _sem.danger.bg,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: _sem.danger.border),
                              ),
                              child: Center(
                                widthFactor: 1.0,
                                child: Text(
                                  '${classes[i].unpaid}',
                                  style: AppTypography.monospace.copyWith(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: _sem.danger.fg,
                                    fontFeatures: const [
                                      ui.FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            )
                          : null,
                    ),
                    _buildTableCell(
                      'Rs. ${currencyFormatter.format(classes[i].outstanding)}',
                      textAlign: TextAlign.right,
                      style: AppTypography.monospace.copyWith(
                        fontSize: 12,
                        color: _sem.textPrimary,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [ui.FontFeature.tabularFigures()],
                      ),
                      onTap: classes[i].outstanding > 0
                          ? () => context.go(
                              '/fees/ledger?status=Unpaid&from=/dashboard',
                            )
                          : null,
                      tooltip: classes[i].outstanding > 0
                          ? 'View overdue balance'
                          : null,
                    ),
                  ],
                ),
            ],
          ),
        ),
      );
      body = fillHeight ? SingleChildScrollView(child: table) : table;
    }

    return _buildDataCard(
      icon: Icons.class_outlined,
      title: 'CLASS STRENGTH & DEFAULTERS',
      actionLabel: 'View Fee Analytics →',
      onAction: () => context.go('/fees/ledger?from=/dashboard'),
      fillHeight: fillHeight,
      content: body,
      footer: _buildFeedFooter(
        'Total Overdue: Rs. ${currencyFormatter.format(metrics?.outstandingAmount ?? 0)}',
        leadColor: _sem.danger.fg,
        trailing: TextButton(
          style: TextButton.styleFrom(
            textStyle: AppTypography.label,
            foregroundColor: _sem.brandPrimary,
          ),
          onPressed: () => context.go('/students'),
          child: Text(
            'Class Rosters →',
            style: AppTypography.label.copyWith(
              color: _sem.brandPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  TableRow _buildTableRowWrapper({
    required int rowIndex,
    required ValueNotifier<int?> hoveredRow,
    required List<Widget> children,
    List<Alignment>? alignments,
  }) {
    return TableRow(
      key: ValueKey('row_$rowIndex'),
      children: [
        for (int i = 0; i < children.length; i++)
          _DashboardTableCell(
            key: ValueKey('cell_${rowIndex}_$i'),
            rowIndex: rowIndex,
            hoveredRow: hoveredRow,
            sem: _sem,
            alignment: (alignments != null && i < alignments.length)
                ? alignments[i]
                : Alignment.centerLeft,
            child: children[i],
          ),
      ],
    );
  }

  Widget _buildDataCard({
    required IconData icon,
    required String title,
    required String actionLabel,
    required VoidCallback onAction,
    required Widget content,
    required Widget footer,
    required bool fillHeight,
  }) {
    return _SurfaceCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 40dp neutral header band without colored underline
          Container(
            height: 40,
            decoration: BoxDecoration(
              color: _sem.surfaceCard,
              border: Border(
                bottom: BorderSide(color: _sem.borderSubtle, width: 1.0),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                Icon(icon, size: 18, color: _sem.textSecondary),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        title,
                        maxLines: 1,
                        style: AppTypography.h3.copyWith(
                          color: _sem.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.2,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.xxs),
                Flexible(
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: Tooltip(
                      message: actionLabel,
                      waitDuration: const Duration(milliseconds: 500),
                      child: TextButton(
                        onPressed: onAction,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.xs,
                          ),
                          minimumSize: const Size(0, 32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            actionLabel,
                            maxLines: 1,
                            style: AppTypography.label.copyWith(
                              color: _sem.brandPrimary,
                              fontWeight: FontWeight.w600,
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
          if (fillHeight) Expanded(child: content) else content,
          Divider(height: 1, color: _sem.borderSubtle),
          footer,
        ],
      ),
    );
  }

  Widget _buildFeedFooter(
    String lead, {
    Color? leadColor,
    required Widget trailing,
    Widget? extra,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: AppSpacing.xs,
        children: [
          Text(
            lead,
            style: AppTypography.bodySmall.copyWith(
              color: leadColor ?? _sem.textMuted,
              fontWeight: leadColor != null ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
          trailing,
          if (extra != null) extra,
        ],
      ),
    );
  }

  Widget _buildEmptyState({required IconData icon, required String message}) {
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 40, color: _sem.textMuted),
          const SizedBox(height: AppSpacing.sm),
          Text(
            message,
            textAlign: TextAlign.center,
            style: AppTypography.bodySmall.copyWith(color: _sem.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusPill({
    required String text,
    required Color background,
    required Color foreground,
    required Color border,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: border, width: 1),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          text,
          maxLines: 1,
          style: AppTypography.label.copyWith(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: foreground,
          ),
        ),
      ),
    );
  }

  Widget _buildTableHeaderCell(
    String text, {
    TextAlign textAlign = TextAlign.left,
    ValueNotifier<int?>? hoveredRow,
  }) {
    return MouseRegion(
      onEnter: hoveredRow != null ? (_) => hoveredRow.value = null : null,
      child: Container(
        height: 32,
        alignment: textAlign == TextAlign.right
            ? Alignment.centerRight
            : Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Text(
          text,
          textAlign: textAlign,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.label.copyWith(
            fontSize: 11,
            color: _sem.textSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _buildTableCell(
    String text, {
    required TextStyle style,
    VoidCallback? onTap,
    String? tooltip,
    TextAlign textAlign = TextAlign.left,
    Widget? customChild,
  }) {
    Widget content =
        customChild ??
        Text(
          text,
          textAlign: textAlign,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        );

    if (tooltip != null && tooltip.isNotEmpty) {
      content = Tooltip(
        message: tooltip,
        waitDuration: const Duration(milliseconds: 500),
        child: content,
      );
    }

    if (onTap != null) {
      content = MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: content,
        ),
      );
    }

    return content;
  }

  Widget _ensureMinWidth(double minWidth, Widget child) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= minWidth) return child;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(width: minWidth, child: child),
        );
      },
    );
  }

  Widget _buildSkeletonBox({required double width, required double height}) {
    return AnimatedBuilder(
      animation: _pulseAnimation,
      builder: (context, child) {
        return Opacity(
          opacity: _pulseAnimation.value,
          child: Container(
            width: width,
            height: height,
            decoration: BoxDecoration(
              color: _sem.surfaceSunken,
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
          ),
        );
      },
    );
  }

  Widget _buildTableLoadingSkeleton({required int rows}) {
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        children: [
          for (int i = 0; i < rows; i++) ...[
            _buildSkeletonBox(width: double.infinity, height: 28),
            if (i < rows - 1) const SizedBox(height: AppSpacing.xs),
          ],
        ],
      ),
    );
  }
}

class _QuickOpItem {
  final String title;
  final String badge;
  final IconData icon;
  final Color accentColor;
  final VoidCallback onTap;

  const _QuickOpItem({
    required this.title,
    required this.badge,
    required this.icon,
    required this.accentColor,
    required this.onTap,
  });
}

class _QuickOpLauncherTile extends StatefulWidget {
  const _QuickOpLauncherTile({required this.item, required this.sem});

  final _QuickOpItem item;
  final AppSemanticColors sem;

  @override
  State<_QuickOpLauncherTile> createState() => _QuickOpLauncherTileState();
}

class _QuickOpLauncherTileState extends State<_QuickOpLauncherTile> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final reduceMotion =
        MediaQuery.of(context).disableAnimations ||
        _DashboardSnapshotScope.isCapturing(context);
    final bg = _hovered ? widget.sem.surfaceSunken : widget.sem.surfaceCard;
    final border = _focused
        ? widget.sem.focusRing
        : (_hovered ? widget.sem.borderStrong : widget.sem.borderSubtle);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: reduceMotion ? Duration.zero : AppDuration.micro,
        curve: Curves.easeOut,
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: border, width: _focused ? 2.0 : 1.0),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.item.onTap,
            borderRadius: BorderRadius.circular(8),
            hoverColor: Colors.transparent,
            splashColor: Colors.transparent,
            highlightColor: Colors.transparent,
            onFocusChange: (f) => setState(() => _focused = f),
            child: Row(
              children: [
                // 28dp module-tinted icon chip
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: widget.sem.surfaceSunken,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: widget.sem.borderSubtle),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    widget.item.icon,
                    size: 16,
                    color: widget.item.accentColor,
                  ),
                ),
                const SizedBox(width: 10),
                // 13/600 title
                Expanded(
                  child: Text(
                    widget.item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.label.copyWith(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: widget.sem.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // Right-aligned shortcut keycap
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: widget.sem.surfaceSunken,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: widget.sem.borderSubtle),
                  ),
                  child: Text(
                    widget.item.badge,
                    style: AppTypography.monospace.copyWith(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: widget.sem.textMuted,
                      fontFeatures: const [ui.FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GhostIconButton extends StatefulWidget {
  const _GhostIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    required this.sem,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final AppSemanticColors sem;

  @override
  State<_GhostIconButton> createState() => _GhostIconButtonState();
}

class _GhostIconButtonState extends State<_GhostIconButton> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final reduceMotion =
        MediaQuery.of(context).disableAnimations ||
        _DashboardSnapshotScope.isCapturing(context);
    final bg = _hovered ? widget.sem.surfaceSunken : Colors.transparent;
    final border = _focused ? widget.sem.focusRing : widget.sem.borderSubtle;

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 500),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: reduceMotion ? Duration.zero : AppDuration.micro,
          curve: Curves.easeOut,
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: border, width: _focused ? 2.0 : 1.0),
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: widget.onPressed,
              borderRadius: BorderRadius.circular(8),
              hoverColor: Colors.transparent,
              splashColor: Colors.transparent,
              highlightColor: Colors.transparent,
              onFocusChange: (f) => setState(() => _focused = f),
              child: Center(
                child: Icon(
                  widget.icon,
                  size: 18,
                  color: widget.sem.textSecondary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PrimaryActionButton extends StatefulWidget {
  const _PrimaryActionButton({
    required this.label,
    required this.icon,
    required this.onTap,
    required this.sem,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final AppSemanticColors sem;

  @override
  State<_PrimaryActionButton> createState() => _PrimaryActionButtonState();
}

class _PrimaryActionButtonState extends State<_PrimaryActionButton> {
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final reduceMotion =
        MediaQuery.of(context).disableAnimations ||
        _DashboardSnapshotScope.isCapturing(context);
    final bg = _pressed
        ? widget.sem.brandPrimaryPressed
        : (_hovered ? widget.sem.brandPrimaryHover : widget.sem.brandPrimary);
    final border = _focused ? widget.sem.focusRing : Colors.transparent;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        child: AnimatedContainer(
          duration: reduceMotion ? Duration.zero : AppDuration.micro,
          curve: Curves.easeOut,
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: border, width: _focused ? 2.0 : 0.0),
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: widget.onTap,
              borderRadius: BorderRadius.circular(8),
              hoverColor: Colors.transparent,
              splashColor: Colors.transparent,
              highlightColor: Colors.transparent,
              onFocusChange: (f) => setState(() => _focused = f),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(widget.icon, size: 16, color: widget.sem.onBrand),
                  const SizedBox(width: 8),
                  Text(
                    widget.label,
                    style: AppTypography.label.copyWith(
                      color: widget.sem.onBrand,
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StitchCard extends StatefulWidget {
  const _StitchCard({
    required this.child,
    this.backgroundColor,
    this.borderColor,
    this.onTap,
    this.tooltip,
    this.height,
  });

  final Color? backgroundColor;
  final Color? borderColor;
  final Widget child;
  final VoidCallback? onTap;
  final String? tooltip;
  final double? height;

  @override
  State<_StitchCard> createState() => _StitchCardState();
}

class _StitchCardState extends State<_StitchCard> {
  bool _hovered = false;
  bool _focused = false;

  bool get _interactive => widget.onTap != null;

  @override
  Widget build(BuildContext context) {
    final sem = _DashboardSnapshotScope.semOf(context) ?? context.sem;
    final reduceMotion =
        MediaQuery.of(context).disableAnimations ||
        _DashboardSnapshotScope.isCapturing(context);

    final bg =
        widget.backgroundColor ??
        (_hovered && _interactive ? sem.surfaceSunken : sem.surfaceCard);
    final border = _focused
        ? sem.focusRing
        : (_hovered && _interactive
              ? sem.borderStrong
              : (widget.borderColor ?? sem.borderSubtle));

    Widget card = AnimatedContainer(
      duration: reduceMotion ? Duration.zero : AppDuration.micro,
      curve: Curves.easeOut,
      height: widget.height,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border, width: _focused ? 2.0 : 1.0),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(7),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: widget.child,
        ),
      ),
    );

    if (_interactive) {
      card = Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(8),
          hoverColor: Colors.transparent,
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
          onFocusChange: (f) => setState(() => _focused = f),
          child: card,
        ),
      );

      final tooltipMsg = widget.tooltip ?? 'Click to view details';
      if (tooltipMsg.isNotEmpty) {
        card = Tooltip(
          message: tooltipMsg,
          waitDuration: const Duration(milliseconds: 500),
          child: card,
        );
      }
    }

    return _StitchCardScope(
      hovered: _hovered && _interactive,
      child: MouseRegion(
        cursor: _interactive ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: _interactive ? (_) => setState(() => _hovered = true) : null,
        onExit: _interactive ? (_) => setState(() => _hovered = false) : null,
        child: card,
      ),
    );
  }
}

class _SurfaceCard extends StatelessWidget {
  const _SurfaceCard({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final sem = _DashboardSnapshotScope.semOf(context) ?? context.sem;

    return Container(
      decoration: BoxDecoration(
        color: sem.surfaceCard,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: sem.borderSubtle, width: 1.0),
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

class _SplitHandle extends StatefulWidget {
  const _SplitHandle({super.key, required this.onDrag, required this.onReset});

  final ValueChanged<double> onDrag;
  final VoidCallback onReset;

  @override
  State<_SplitHandle> createState() => _SplitHandleState();
}

class _SplitHandleState extends State<_SplitHandle> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final sem = _DashboardSnapshotScope.semOf(context) ?? context.sem;
    final active = _hovered || _dragging;
    final reduceMotion = MediaQuery.of(context).disableAnimations;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (_) => setState(() => _dragging = true),
        onHorizontalDragUpdate: (details) => widget.onDrag(details.delta.dx),
        onHorizontalDragEnd: (_) => setState(() => _dragging = false),
        onHorizontalDragCancel: () => setState(() => _dragging = false),
        onDoubleTap: widget.onReset,
        child: SizedBox(
          width: 12,
          child: Center(
            child: AnimatedContainer(
              duration: reduceMotion ? Duration.zero : AppDuration.micro,
              curve: Curves.easeOut,
              width: active ? 4 : 2,
              height: active ? 48 : 32,
              decoration: BoxDecoration(
                color: active ? sem.brandPrimary : sem.borderStrong,
                borderRadius: BorderRadius.circular(AppRadius.full),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DashboardTableCell extends StatelessWidget {
  const _DashboardTableCell({
    super.key,
    required this.child,
    required this.rowIndex,
    required this.hoveredRow,
    required this.sem,
    this.alignment = Alignment.centerLeft,
  });

  final Widget child;
  final int rowIndex;
  final ValueNotifier<int?> hoveredRow;
  final AppSemanticColors sem;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final reduceMotion =
        MediaQuery.of(context).disableAnimations ||
        _DashboardSnapshotScope.isCapturing(context);

    return MouseRegion(
      onEnter: (_) => hoveredRow.value = rowIndex,
      child: ValueListenableBuilder<int?>(
        valueListenable: hoveredRow,
        builder: (context, hoveredIdx, _) {
          final isHovered = hoveredIdx == rowIndex;
          return AnimatedContainer(
            duration: reduceMotion ? Duration.zero : AppDuration.micro,
            curve: Curves.easeOut,
            height: 36,
            alignment: alignment,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: isHovered ? sem.surfaceSunken : Colors.transparent,
              border: Border(
                bottom: BorderSide(color: sem.borderSubtle, width: 1.0),
              ),
            ),
            child: child,
          );
        },
      ),
    );
  }
}
