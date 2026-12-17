import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../models/ai_verdict.dart';
import '../models/product.dart';
import '../services/api_service.dart';
import '../utils/price_formatter.dart';

/// Displays product pricing metrics, a 10-day `fl_chart` price history line chart,
/// and an interactive Gemini AI Deal Verdict card calling `POST /ai-verdict`.
class ProductDetailScreen extends StatefulWidget {
  const ProductDetailScreen({
    super.key,
    required this.product,
    required this.apiService,
  });

  final TrackedProduct product;
  final ApiService apiService;

  @override
  State<ProductDetailScreen> createState() => _ProductDetailScreenState();
}

class _ProductDetailScreenState extends State<ProductDetailScreen> {
  late TrackedProduct _product;
  AiVerdict? _verdict;
  bool _isLoadingVerdict = false;
  bool _isRefreshingPrice = false;

  @override
  void initState() {
    super.initState();
    _product = widget.product;
  }

  Future<void> _refreshLivePrice() async {
    setState(() => _isRefreshingPrice = true);
    try {
      final updated = await widget.apiService.refreshProduct(_product.id);
      if (!mounted) return;
      setState(() {
        _product = updated;
        _isRefreshingPrice = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Updated price: ${PriceFormatter.format(updated.currentPrice, currency: updated.currency)}',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isRefreshingPrice = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    }
  }

  Future<void> _requestAiVerdict() async {
    setState(() => _isLoadingVerdict = true);
    final result = await widget.apiService.getAiVerdict(_product);
    if (!mounted) return;
    setState(() {
      _verdict = result;
      _isLoadingVerdict = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final product = _product;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(product.retailer),
        actions: [
          IconButton(
            tooltip: 'Check live price now',
            onPressed: _isRefreshingPrice ? null : _refreshLivePrice,
            icon: _isRefreshingPrice
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          _ProductHeaderCard(product: product),
          const SizedBox(height: 16),
          _TenDayStatsRow(product: product),
          const SizedBox(height: 16),
          Card(
            elevation: 0,
            color: colors.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(
                color: colors.outlineVariant.withAlpha(153),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 18, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.show_chart_rounded,
                        color: colors.primary,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '10-Day Price History',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: colors.tertiaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          'Target ${PriceFormatter.format(product.targetPrice, currency: product.currency)}',
                          maxLines: 1,
                          softWrap: false,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onTertiaryContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    height: 220,
                    child: _PriceHistoryChart(product: product),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          _AiVerdictCard(
            verdict: _verdict,
            isLoading: _isLoadingVerdict,
            onRequestVerdict: _requestAiVerdict,
          ),
        ],
      ),
    );
  }
}

class _ProductHeaderCard extends StatelessWidget {
  const _ProductHeaderCard({required this.product});

  final TrackedProduct product;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final targetMet = product.isTargetMet;

    return Card(
      elevation: 0,
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: colors.outlineVariant.withAlpha(153),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(14),
              ),
              clipBehavior: Clip.antiAlias,
              child: product.imageUrl.isEmpty
                  ? Icon(
                      Icons.shopping_bag_outlined,
                      size: 36,
                      color: colors.onSurfaceVariant,
                    )
                  : Image.network(
                      product.imageUrl,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Icon(
                        Icons.shopping_bag_outlined,
                        size: 36,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    product.title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        PriceFormatter.format(
                          product.currentPrice,
                          currency: product.currency,
                        ),
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: targetMet ? colors.primary : colors.onSurface,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'vs ${PriceFormatter.format(product.targetPrice, currency: product.currency)}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: targetMet
                          ? colors.primaryContainer
                          : colors.secondaryContainer,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      targetMet
                          ? 'Below target by ${PriceFormatter.format(product.priceDelta.abs(), currency: product.currency)}'
                          : '${PriceFormatter.format(product.priceDelta, currency: product.currency)} above target',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: targetMet
                            ? colors.onPrimaryContainer
                            : colors.onSecondaryContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TenDayStatsRow extends StatelessWidget {
  const _TenDayStatsRow({required this.product});

  final TrackedProduct product;

  @override
  Widget build(BuildContext context) {
    final c = product.currency;
    return Row(
      children: [
        Expanded(
          child: _StatTile(
            label: '10d Low',
            value: PriceFormatter.format(product.tenDayLow, currency: c),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _StatTile(
            label: '10d Avg',
            value: PriceFormatter.format(product.tenDayAverage, currency: c),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _StatTile(
            label: '10d High',
            value: PriceFormatter.format(product.tenDayHigh, currency: c),
          ),
        ),
      ],
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: colors.outlineVariant.withAlpha(128),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

class _PriceHistoryChart extends StatelessWidget {
  const _PriceHistoryChart({required this.product});

  final TrackedProduct product;

  ({double minY, double maxY, double interval}) _computeNiceYAxis(
    double rawMin,
    double rawMax, {
    int targetSteps = 4,
  }) {
    final spread = (rawMax - rawMin).abs();
    final buffer = spread < 1.0 ? math.max(rawMax * 0.08, 10.0) : spread * 0.16;
    final paddedMin = math.max(0.0, rawMin - buffer);
    final paddedMax = rawMax + buffer;
    final roughStep = math.max((paddedMax - paddedMin) / targetSteps, 1.0);

    // Snap step to a clean 1 / 2 / 2.5 / 5 * 10^n increment so ticks are even.
    final magnitude =
        math.pow(10, (math.log(roughStep) / math.ln10).floor()).toDouble();
    final residual = roughStep / magnitude;
    final double niceFactor;
    if (residual <= 1.0) {
      niceFactor = 1.0;
    } else if (residual <= 2.0) {
      niceFactor = 2.0;
    } else if (residual <= 2.5) {
      niceFactor = 2.5;
    } else if (residual <= 5.0) {
      niceFactor = 5.0;
    } else {
      niceFactor = 10.0;
    }
    final step = math.max(1.0, niceFactor * magnitude);

    // Snap minY down and maxY up to exact multiples of `step` to prevent
    // fl_chart from rendering colliding boundary ticks.
    final snappedMin = math.max(0.0, (paddedMin / step).floorToDouble() * step);
    var snappedMax = (paddedMax / step).ceilToDouble() * step;
    if (snappedMax <= snappedMin) {
      snappedMax = snappedMin + step * targetSteps;
    }
    return (minY: snappedMin, maxY: snappedMax, interval: step);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final history = product.priceHistory;

    if (history.isEmpty) {
      return Center(
        child: Text(
          'No historical price samples available yet.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      );
    }

    final spots = List.generate(
      history.length,
      (index) => FlSpot(index.toDouble(), history[index].price),
    );

    final allValues = [
      ...history.map((e) => e.price),
      product.targetPrice,
    ];
    final yAxis = _computeNiceYAxis(
      allValues.reduce(math.min),
      allValues.reduce(math.max),
    );
    final int xStep = history.length <= 1
        ? 1
        : math.max(1, ((history.length - 1) / 4).ceil());

    return LineChart(
      LineChartData(
        minX: history.length == 1 ? -0.5 : 0,
        maxX: history.length == 1 ? 0.5 : (history.length - 1).toDouble(),
        minY: yAxis.minY,
        maxY: yAxis.maxY,
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          horizontalInterval: yAxis.interval,
          getDrawingHorizontalLine: (_) => FlLine(
            color: colors.outlineVariant.withAlpha(102),
            strokeWidth: 1,
          ),
        ),
        borderData: FlBorderData(show: false),
        extraLinesData: ExtraLinesData(
          horizontalLines: [
            HorizontalLine(
              y: product.targetPrice,
              color: colors.tertiary,
              strokeWidth: 1.6,
              dashArray: [6, 4],
              label: HorizontalLineLabel(
                show: true,
                alignment: Alignment.topRight,
                padding: const EdgeInsets.only(right: 6, bottom: 4),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.tertiary,
                  fontWeight: FontWeight.w700,
                  backgroundColor: colors.surfaceContainerLow.withAlpha(235),
                ),
                labelResolver: (_) =>
                    'Target ${PriceFormatter.format(product.targetPrice, currency: product.currency)}',
              ),
            ),
          ],
        ),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: false),
          ),
          rightTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: false),
          ),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 64,
              interval: yAxis.interval,
              getTitlesWidget: (value, meta) {
                // Only render exact step multiples so boundary labels never collide.
                final stepsFromMin = (value - yAxis.minY) / yAxis.interval;
                if ((stepsFromMin - stepsFromMin.roundToDouble()).abs() > 0.02) {
                  return const SizedBox.shrink();
                }
                return SideTitleWidget(
                  axisSide: meta.axisSide,
                  space: 8,
                  child: Text(
                    PriceFormatter.formatCompactAxis(
                      value,
                      currency: product.currency,
                    ),
                    maxLines: 1,
                    softWrap: false,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                );
              },
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 30,
              interval: xStep.toDouble(),
              getTitlesWidget: (value, meta) {
                if (history.length == 1) {
                  if (value.abs() > 0.01) return const SizedBox.shrink();
                } else {
                  if ((value - value.roundToDouble()).abs() > 0.01) {
                    return const SizedBox.shrink();
                  }
                  final idx = value.round();
                  if (idx < 0 || idx >= history.length) {
                    return const SizedBox.shrink();
                  }
                  final lastIdx = history.length - 1;
                  final isRegularTick = idx % xStep == 0;
                  final isSafeFinalTick =
                      idx == lastIdx && (lastIdx % xStep) >= (xStep * 0.65);
                  if (!isRegularTick && !isSafeFinalTick) {
                    return const SizedBox.shrink();
                  }
                }
                final idx = value.round().clamp(0, history.length - 1);
                final date = history[idx].date;
                return SideTitleWidget(
                  axisSide: meta.axisSide,
                  space: 8,
                  child: Text(
                    '${date.month}/${date.day}',
                    maxLines: 1,
                    softWrap: false,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        lineTouchData: LineTouchData(
          touchTooltipData: LineTouchTooltipData(
            getTooltipColor: (_) => colors.inverseSurface,
            getTooltipItems: (touchedSpots) {
              return touchedSpots.map((spot) {
                final idx = spot.x.round().clamp(0, history.length - 1);
                final point = history[idx];
                return LineTooltipItem(
                  '${point.date.month}/${point.date.day}\n'
                  '${PriceFormatter.format(point.price, currency: product.currency)}',
                  TextStyle(
                    color: colors.onInverseSurface,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                );
              }).toList();
            },
          ),
        ),
        lineBarsData: [
          LineChartBarData(
            spots: spots,
            isCurved: true,
            curveSmoothness: 0.28,
            color: colors.primary,
            barWidth: 3,
            isStrokeCapRound: true,
            dotData: FlDotData(
              show: true,
              getDotPainter: (spot, _, __, ___) => FlDotCirclePainter(
                radius: 3.5,
                color: colors.primary,
                strokeWidth: 1.5,
                strokeColor: colors.surface,
              ),
            ),
            belowBarData: BarAreaData(
              show: true,
              gradient: LinearGradient(
                colors: [
                  colors.primary.withAlpha(72),
                  colors.primary.withAlpha(6),
                ],
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AiVerdictCard extends StatelessWidget {
  const _AiVerdictCard({
    required this.verdict,
    required this.isLoading,
    required this.onRequestVerdict,
  });

  final AiVerdict? verdict;
  final bool isLoading;
  final VoidCallback onRequestVerdict;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Card(
      elevation: 0,
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: colors.primary.withAlpha(90),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.auto_awesome_rounded,
                    size: 20,
                    color: colors.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Gemini AI Deal Verdict',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        'Analyzes 10-day price momentum vs. your target',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (isLoading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Column(
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 12),
                    Text('Asking Gemini for deal verdict...'),
                  ],
                ),
              )
            else if (verdict == null)
              FilledButton.icon(
                onPressed: onRequestVerdict,
                icon: const Icon(Icons.auto_awesome_rounded),
                label: const Text('Get AI Deal Verdict'),
              )
            else ...[
              _VerdictResultBody(verdict: verdict!),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: onRequestVerdict,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Refresh Verdict'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _VerdictResultBody extends StatelessWidget {
  const _VerdictResultBody({required this.verdict});

  final AiVerdict verdict;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final (Color bg, Color fg, IconData icon) = switch (verdict.action) {
      VerdictAction.buyNow => (
          colors.primaryContainer,
          colors.onPrimaryContainer,
          Icons.verified_rounded,
        ),
      VerdictAction.wait => (
          colors.errorContainer,
          colors.onErrorContainer,
          Icons.hourglass_top_rounded,
        ),
      VerdictAction.watch => (
          colors.tertiaryContainer,
          colors.onTertiaryContainer,
          Icons.visibility_rounded,
        ),
    };

    final confidencePct = (verdict.confidence * 100).round();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 16, color: fg),
                  const SizedBox(width: 6),
                  Text(
                    verdict.verdict,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: fg,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            Chip(
              visualDensity: VisualDensity.compact,
              label: Text('$confidencePct% confidence'),
            ),
            if (verdict.isFallback)
              Chip(
                visualDensity: VisualDensity.compact,
                label: const Text('Offline heuristic'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          verdict.summary,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w500,
            height: 1.4,
          ),
        ),
        if (verdict.reasoning.isNotEmpty) ...[
          const SizedBox(height: 12),
          ...verdict.reasoning.map(
            (reason) => Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Icon(
                      Icons.circle,
                      size: 6,
                      color: colors.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      reason,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHighest.withAlpha(166),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            'Recommendation: ${verdict.recommendedAction}',
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
        ),
      ],
    );
  }
}
