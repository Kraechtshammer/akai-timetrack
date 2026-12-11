// Tip estimate (experimental): the line on the "Paid out" card, the
// breakdown by day, and the dialog for the user's share. Rules in
// domain/tip_estimate.dart and docs/02-design.md §4.7.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../material.dart';

import '../../app/providers.dart';
import '../../core/format.dart';
import '../../core/time.dart';
import '../../data/app_settings.dart';
import '../../data/database.dart' show ShiftType;
import '../../domain/tip_estimate.dart';
import '../../l10n/labels.dart';
import '../common.dart';

/// The share as shown: "12,5 %" / "12.5%".
String formatTipShare(BuildContext context, double percent) => context.l10n
    .tipSharePercent(NumberFormat('0.##', context.locale).format(percent));

/// An estimate is rough, so it is shown in whole euros.
String _roughEuros(int cents, String locale) =>
    formatEuros((cents / 100).round() * 100, locale);

/// Asks for the user's share in percent and saves it.
Future<void> editTipShare(BuildContext context, WidgetRef ref) async {
  final current =
      (ref.read(settingsProvider).value ?? const AppSettings()).tipSharePercent;
  final percent = await showDialog<double>(
    context: context,
    builder: (_) => _ShareDialog(current: current),
  );
  if (percent != null) {
    await ref.services.settings.update(
      (s) => s.copyWith(tipSharePercent: percent),
    );
  }
}

class _ShareDialog extends StatefulWidget {
  const _ShareDialog({required this.current});

  final double current;

  @override
  State<_ShareDialog> createState() => _ShareDialogState();
}

class _ShareDialogState extends State<_ShareDialog> {
  final _controller = TextEditingController();
  var _invalid = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.current > 0 && _controller.text.isEmpty) {
      _controller.text = NumberFormat(
        '0.##',
        context.locale,
      ).format(widget.current);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final percent = parsePercent(_controller.text);
    if (percent == null) {
      setState(() => _invalid = true);
    } else {
      Navigator.pop(context, percent);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.tipShare),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _save(),
        onChanged: (_) {
          if (_invalid) setState(() => _invalid = false);
        },
        decoration: InputDecoration(
          suffixText: '%',
          hintText: '0',
          helperText: l10n.tipShareHint,
          helperMaxLines: 3,
          errorText: _invalid ? l10n.tipShareInvalid : null,
          errorMaxLines: 2,
        ),
      ),
      actions: [
        M3EButton(
          style: M3EButtonStyle.text,
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        M3EButton(onPressed: _save, child: Text(l10n.save)),
      ],
    );
  }
}

/// The estimate's line under "Paid out": the week's estimate, or what is
/// missing for one. Tapping it opens the breakdown (or asks for the share).
class TipEstimateLine extends ConsumerWidget {
  const TipEstimateLine({required this.week, required this.paidOut, super.key});

  final DateTime week;

  /// Whether the week has a payout, so the estimate is in the past tense.
  final bool paidOut;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final colors = context.colors;
    final percent = ref.settings.tipSharePercent;
    final estimate = percent > 0 ? ref.watch(_estimateProvider(week)) : null;

    final String text;
    final VoidCallback onTap;
    if (percent <= 0) {
      text = l10n.tipEstimateSetShare;
      onTap = () => editTipShare(context, ref);
    } else if (estimate == null || !estimate.hasShare) {
      text = l10n.tipEstimateNoData;
      onTap = () => _showBreakdown(context, week);
    } else {
      final amount = _roughEuros(estimate.totalCents, context.locale);
      text = paidOut
          ? l10n.tipEstimateWas(amount)
          : l10n.tipEstimateLine(amount);
      onTap = () => _showBreakdown(context, week);
    }

    return InkWell(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: colors.outlineVariant)),
        ),
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
        child: Row(
          spacing: 12,
          children: [
            Icon(Icons.insights_outlined, size: 20, color: colors.outline),
            Expanded(
              child: Text(
                text,
                style: context.text.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontFeatures: tabularFigures,
                ),
              ),
            ),
            Icon(Icons.chevron_right, size: 20, color: colors.outline),
          ],
        ),
      ),
    );
  }
}

/// The estimate of the week starting on the given Monday.
final _estimateProvider = Provider.autoDispose.family<TipEstimate?, DateTime>((
  ref,
  week,
) {
  final settings = ref.watch(settingsProvider).value;
  final weekEnd = addDays(week, 7);
  final shifts = ref.watch(shiftsProvider((week, weekEnd))).value;
  final tipDays = ref.watch(tipDaysProvider((week, weekEnd))).value;
  final history = ref
      .watch(tipDaysProvider((addDays(week, -7 * tipAverageWeeks), week)))
      .value;
  if (settings == null ||
      shifts == null ||
      tipDays == null ||
      history == null) {
    return null;
  }
  return estimateTips(
    percent: settings.tipSharePercent,
    shifts: shifts,
    tipDays: tipDays,
    history: history,
    settings: settings,
  );
});

Future<void> _showBreakdown(BuildContext context, DateTime week) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _Breakdown(week: week),
    );

/// The estimate by day: hours, pool and share, and how it is worked out.
class _Breakdown extends ConsumerWidget {
  const _Breakdown({required this.week});

  final DateTime week;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final locale = context.locale;
    final colors = context.colors;
    final percent = ref.settings.tipSharePercent;
    final estimate = ref.watch(_estimateProvider(week));
    final figures = context.text.titleSmall?.copyWith(
      fontFeatures: tabularFigures,
    );
    final muted = context.text.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
      fontFeatures: tabularFigures,
    );

    Widget dayRow(TipEstimateDay d) {
      final pool = d.usedPoolCents;
      return DividedRow(
        minHeight: 56,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
        child: Row(
          spacing: 10,
          children: [
            SizedBox(
              width: textColumnWidth(context, context.text.titleSmall, [
                for (var i = 1; i <= 7; i++)
                  shortWeekday(DateTime(2024, 1, i), locale),
              ], min: 28),
              child: Text(
                shortWeekday(d.day, locale),
                style: context.text.titleSmall,
              ),
            ),
            // Room for two icons, so the hours line up on every row.
            SizedBox(
              width: 42,
              child: Wrap(
                spacing: 6,
                children: [
                  for (final type in ShiftType.values)
                    if (d.shiftTypes.contains(type))
                      Icon(
                        shiftTypeIcon(type),
                        size: 18,
                        color: colors.outline,
                      ),
                ],
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.tipEstimateHours(
                      formatHours(d.myMinutes, locale),
                      formatHours(d.openMinutes, locale),
                    ),
                    style: muted,
                  ),
                  Text(
                    pool == null
                        ? l10n.tipEstimateNoPool
                        : '${d.usesAverage ? '≈ ' : ''}${l10n.tipPool} '
                              '${_roughEuros(pool, locale)}',
                    style: muted,
                  ),
                ],
              ),
            ),
            Text(
              d.shareCents == null
                  ? '–'
                  : '${d.usesAverage ? '≈ ' : ''}'
                        '${formatEuros(d.shareCents!, locale)}',
              style: figures?.copyWith(
                color: d.shareCents == null ? colors.outline : null,
              ),
            ),
          ],
        ),
      );
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                Text(
                  l10n.tipEstimateTitle(isoWeekNumber(week)),
                  style: context.text.titleLarge,
                ),
                Text(
                  l10n.tipEstimateExplain(formatTipShare(context, percent)),
                  style: context.text.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (estimate == null || estimate.days.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
              child: Text(l10n.tipNoWorkdays, style: context.text.bodyMedium),
            )
          else ...[
            for (final d in estimate.days) dayRow(d),
            Container(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: colors.outlineVariant)),
              ),
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.tipPoolSum,
                      style: context.text.labelLarge,
                    ),
                  ),
                  Text(
                    '≈ ${_roughEuros(estimate.totalCents, locale)}',
                    style: context.text.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontFeatures: tabularFigures,
                    ),
                  ),
                ],
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
            child: Align(
              alignment: Alignment.centerRight,
              child: M3EButton(
                style: M3EButtonStyle.text,
                onPressed: () => editTipShare(context, ref),
                child: Text(
                  '${l10n.tipShareChange} · ${formatTipShare(context, percent)}',
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
