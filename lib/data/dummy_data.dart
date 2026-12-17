import 'dart:math';

import '../models/ai_verdict.dart';
import '../models/product.dart';

/// Provides offline-ready dummy products and heuristic AI verdicts
/// so the app runs immediately even when the local FastAPI server is offline.
class DummyData {
  DummyData._();

  static List<PricePoint> _tenDaySeries(List<double> prices) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final totalDays = prices.length;
    return List.generate(totalDays, (index) {
      final daysAgo = totalDays - 1 - index;
      return PricePoint(
        date: today.subtract(Duration(days: daysAgo)),
        price: prices[index],
      );
    });
  }

  static List<TrackedProduct> initialProducts() {
    final now = DateTime.now();
    return [
      TrackedProduct(
        id: 'demo-sony-xm5',
        title: 'Sony WH-1000XM5 Wireless Noise Canceling Headphones',
        url: 'https://www.amazon.com/dp/B09XS7JWHH',
        imageUrl:
            'https://m.media-amazon.com/images/I/51aXvjzcukL._AC_SL1500_.jpg',
        currentPrice: 298.00,
        targetPrice: 310.00,
        retailer: 'Amazon',
        lastUpdated: now.subtract(const Duration(minutes: 14)),
        priceHistory: _tenDaySeries([
          349.99,
          349.99,
          344.50,
          339.00,
          339.00,
          328.00,
          324.99,
          315.00,
          304.00,
          298.00,
        ]),
      ),
      TrackedProduct(
        id: 'demo-macbook-air',
        title: 'Apple MacBook Air 13" M3 (16GB RAM, 256GB SSD)',
        url: 'https://www.bestbuy.com/site/apple-macbook-air-13-m3/6565837.p',
        imageUrl:
            'https://pisces.bbystatic.com/image2/BestBuy_US/images/products/6565/6565837_sd.jpg',
        currentPrice: 949.00,
        targetPrice: 899.00,
        retailer: 'Best Buy',
        lastUpdated: now.subtract(const Duration(hours: 1, minutes: 5)),
        priceHistory: _tenDaySeries([
          1099.00,
          1099.00,
          1049.00,
          999.00,
          999.00,
          979.00,
          989.00,
          969.00,
          959.00,
          949.00,
        ]),
      ),
      TrackedProduct(
        id: 'demo-lg-oled',
        title: 'LG UltraGear 27" QHD 240Hz OLED Gaming Monitor',
        url: 'https://www.newegg.com/p/N82E16824026365',
        imageUrl:
            'https://c1.neweggimages.com/ProductImageCompressAll1280/24-026-365-01.jpg',
        currentPrice: 679.99,
        targetPrice: 620.00,
        retailer: 'Newegg',
        lastUpdated: now.subtract(const Duration(hours: 3)),
        priceHistory: _tenDaySeries([
          649.99,
          659.00,
          669.99,
          689.00,
          699.99,
          699.99,
          684.50,
          679.99,
          685.00,
          679.99,
        ]),
      ),
      TrackedProduct(
        id: 'demo-breville-espresso',
        title: 'Breville Barista Express Espresso Machine (Brushed Stainless)',
        url: 'https://www.amazon.com/dp/B00CH9QWOU',
        imageUrl:
            'https://m.media-amazon.com/images/I/71Bvz9iQ5dL._AC_SL1500_.jpg',
        currentPrice: 549.95,
        targetPrice: 560.00,
        retailer: 'Amazon',
        lastUpdated: now.subtract(const Duration(minutes: 42)),
        priceHistory: _tenDaySeries([
          699.95,
          699.95,
          649.95,
          649.95,
          629.00,
          599.95,
          599.95,
          579.00,
          559.95,
          549.95,
        ]),
      ),
    ];
  }

  /// Generates a realistic tracked product locally when adding a URL offline.
  static TrackedProduct buildProductFromUrl({
    required String url,
    double? targetPrice,
    String currencyCode = 'INR',
  }) {
    final uri = Uri.tryParse(url.trim());
    final host = uri?.host.replaceFirst('www.', '') ?? 'online-store.com';
    final retailer = _inferRetailer(host);
    final title = _inferTitleFromUri(uri, retailer);
    final currencySymbol = currencyCode.toUpperCase() == 'USD' ? '\$' : '₹';

    final baseSeed = (targetPrice != null && targetPrice > 0)
        ? targetPrice
        : (currencyCode.toUpperCase() == 'USD' ? 249.0 : 19999.0);

    // Seed deterministic variation around baseSeed when offline.
    final random = Random(url.hashCode ^ baseSeed.round());
    final isCurrentlyBelow = random.nextBool();
    final currentPrice = double.parse(
      (isCurrentlyBelow
              ? baseSeed * (0.93 + random.nextDouble() * 0.05)
              : baseSeed * (1.04 + random.nextDouble() * 0.12))
          .toStringAsFixed(2),
    );
    final resolvedTarget = (targetPrice != null && targetPrice > 0)
        ? targetPrice
        : (currentPrice * 0.9).roundToDouble();

    final history = List<double>.generate(10, (idx) {
      if (idx == 9) return currentPrice;
      final deltaPct = (random.nextBool() ? 1 : -1) *
          (0.02 + random.nextDouble() * 0.04);
      final value = currentPrice * (1.0 + deltaPct);
      return double.parse(value.toStringAsFixed(2));
    });

    return TrackedProduct(
      id: 'local-${DateTime.now().millisecondsSinceEpoch}',
      title: title,
      url: url.trim(),
      imageUrl: '',
      currentPrice: currentPrice,
      targetPrice: resolvedTarget,
      currency: currencySymbol,
      retailer: retailer,
      lastUpdated: DateTime.now(),
      priceHistory: _tenDaySeries(history),
    );
  }

  /// Generates an offline AI deal verdict based on the product's 10-day price trend.
  static AiVerdict buildOfflineVerdict(TrackedProduct product) {
    final current = product.currentPrice;
    final target = product.targetPrice;
    final low = product.tenDayLow;
    final avg = product.tenDayAverage;
    final high = product.tenDayHigh;
    final cur = product.currency;

    final pctBelowAvg = avg > 0 ? ((avg - current) / avg) * 100 : 0.0;
    final nearTenDayLow = current <= low * 1.02;

    if (product.isTargetMet && nearTenDayLow) {
      return AiVerdict(
        verdict: 'BUY NOW',
        action: VerdictAction.buyNow,
        confidence: 0.92,
        summary:
            'Strong buy signal: $cur${current.toStringAsFixed(2)} beats your '
            '$cur${target.toStringAsFixed(2)} target and matches the 10-day low.',
        reasoning: [
          'Current price is ${pctBelowAvg.abs().toStringAsFixed(1)}% '
              '${pctBelowAvg >= 0 ? 'below' : 'above'} the 10-day average ($cur${avg.toStringAsFixed(2)}).',
          'Down from a 10-day peak of $cur${high.toStringAsFixed(2)}, saving '
              '$cur${(high - current).toStringAsFixed(2)}.',
          'Your target threshold of $cur${target.toStringAsFixed(2)} has been met.',
        ],
        recommendedAction:
            'Lock in this price today before retailer inventory cycles push it back toward $cur${avg.toStringAsFixed(2)}.',
        generatedAt: DateTime.now(),
        isFallback: true,
      );
    }

    if (product.isTargetMet) {
      return AiVerdict(
        verdict: 'BUY NOW',
        action: VerdictAction.buyNow,
        confidence: 0.81,
        summary:
            'Good deal: price ($cur${current.toStringAsFixed(2)}) is within your '
            '$cur${target.toStringAsFixed(2)} budget.',
        reasoning: [
          'Current price is $cur${(target - current).toStringAsFixed(2)} under your target alert.',
          '10-day price range spans $cur${low.toStringAsFixed(2)} – $cur${high.toStringAsFixed(2)}.',
        ],
        recommendedAction:
            'Safe to purchase now, though slight dips toward $cur${low.toStringAsFixed(2)} occurred earlier in the window.',
        generatedAt: DateTime.now(),
        isFallback: true,
      );
    }

    final gap = current - target;
    final withinFivePercent = target > 0 && (gap / target) <= 0.06;

    if (withinFivePercent) {
      return AiVerdict(
        verdict: 'WATCH',
        action: VerdictAction.watch,
        confidence: 0.76,
        summary:
            'Close to target: only $cur${gap.toStringAsFixed(2)} above your '
            '$cur${target.toStringAsFixed(2)} alert.',
        reasoning: [
          'Current price ($cur${current.toStringAsFixed(2)}) sits near the 10-day average of $cur${avg.toStringAsFixed(2)}.',
          'Only a ${((gap / target) * 100).toStringAsFixed(1)}% drop is needed to hit your target.',
        ],
        recommendedAction:
            'Hold for 2–4 days; recent downward momentum suggests it could cross your target soon.',
        generatedAt: DateTime.now(),
        isFallback: true,
      );
    }

    return AiVerdict(
      verdict: 'WAIT',
      action: VerdictAction.wait,
      confidence: 0.84,
      summary:
          'Hold off: current price ($cur${current.toStringAsFixed(2)}) is '
          '$cur${gap.toStringAsFixed(2)} above your target.',
      reasoning: [
        'Trading ${((gap / target) * 100).toStringAsFixed(1)}% above your target of $cur${target.toStringAsFixed(2)}.',
        '10-day low was $cur${low.toStringAsFixed(2)} compared to today\'s $cur${current.toStringAsFixed(2)}.',
      ],
      recommendedAction:
          'Wait for a promotional drop or keep your alert active at $cur${target.toStringAsFixed(2)}.',
      generatedAt: DateTime.now(),
      isFallback: true,
    );
  }

  static String _inferRetailer(String host) {
    if (host.contains('amazon')) return 'Amazon';
    if (host.contains('bestbuy')) return 'Best Buy';
    if (host.contains('walmart')) return 'Walmart';
    if (host.contains('target')) return 'Target';
    if (host.contains('newegg')) return 'Newegg';
    if (host.contains('apple')) return 'Apple Store';
    final parts = host.split('.');
    if (parts.isNotEmpty && parts.first.isNotEmpty) {
      final first = parts.first;
      return '${first[0].toUpperCase()}${first.substring(1)}';
    }
    return 'Online Store';
  }

  static String _inferTitleFromUri(Uri? uri, String retailer) {
    if (uri == null || uri.pathSegments.isEmpty) {
      return '$retailer Tracked Product';
    }
    final meaningful = uri.pathSegments
        .where((s) =>
            s.length > 3 &&
            s.toLowerCase() != 'dp' &&
            s.toLowerCase() != 'site' &&
            s.toLowerCase() != 'product')
        .toList();
    if (meaningful.isEmpty) {
      return '$retailer Tracked Product';
    }
    final slug = meaningful.first
        .replaceAll(RegExp(r'[-_]+'), ' ')
        .replaceAll(RegExp(r'\.[a-zA-Z0-9]+$'), '')
        .trim();
    if (slug.isEmpty) return '$retailer Tracked Product';
    final words = slug.split(RegExp(r'\s+')).take(6).map((w) {
      if (w.isEmpty) return w;
      return '${w[0].toUpperCase()}${w.substring(1)}';
    }).join(' ');
    return words.isEmpty ? '$retailer Tracked Product' : words;
  }
}
