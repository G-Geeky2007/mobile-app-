/// A single historical price sample on a given date.
class PricePoint {
  final DateTime date;
  final double price;

  const PricePoint({
    required this.date,
    required this.price,
  });

  factory PricePoint.fromJson(Map<String, dynamic> json) {
    final rawDate = (json['date'] ?? json['timestamp'] ?? '').toString();
    final parsedDate = DateTime.tryParse(rawDate) ?? DateTime.now();
    final rawPrice = json['price'];

    return PricePoint(
      date: parsedDate,
      price: rawPrice is num
          ? rawPrice.toDouble()
          : double.tryParse(rawPrice?.toString() ?? '') ?? 0.0,
    );
  }

  Map<String, dynamic> toJson() {
    // Format as YYYY-MM-DD for compact FastAPI / Pydantic compatibility.
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return {
      'date': '${date.year}-$month-$day',
      'price': double.parse(price.toStringAsFixed(2)),
    };
  }
}

/// A tracked e-commerce product with target alert threshold and 10-day history.
class TrackedProduct {
  final String id;
  final String title;
  final String url;
  final String imageUrl;
  final double currentPrice;
  final double targetPrice;
  final String currency;
  final String retailer;
  final DateTime lastUpdated;
  final List<PricePoint> priceHistory;

  const TrackedProduct({
    required this.id,
    required this.title,
    required this.url,
    required this.imageUrl,
    required this.currentPrice,
    required this.targetPrice,
    this.currency = '\$',
    this.retailer = 'Online Store',
    required this.lastUpdated,
    required this.priceHistory,
  });

  /// True when the current price is at or below the user's target price.
  bool get isTargetMet => currentPrice <= targetPrice;

  /// Positive when above target, zero or negative when target is met.
  double get priceDelta => currentPrice - targetPrice;

  double get tenDayLow {
    if (priceHistory.isEmpty) return currentPrice;
    return priceHistory
        .map((point) => point.price)
        .reduce((a, b) => a < b ? a : b);
  }

  double get tenDayHigh {
    if (priceHistory.isEmpty) return currentPrice;
    return priceHistory
        .map((point) => point.price)
        .reduce((a, b) => a > b ? a : b);
  }

  double get tenDayAverage {
    if (priceHistory.isEmpty) return currentPrice;
    final sum = priceHistory.fold<double>(0, (acc, p) => acc + p.price);
    return sum / priceHistory.length;
  }

  TrackedProduct copyWith({
    String? id,
    String? title,
    String? url,
    String? imageUrl,
    double? currentPrice,
    double? targetPrice,
    String? currency,
    String? retailer,
    DateTime? lastUpdated,
    List<PricePoint>? priceHistory,
  }) {
    return TrackedProduct(
      id: id ?? this.id,
      title: title ?? this.title,
      url: url ?? this.url,
      imageUrl: imageUrl ?? this.imageUrl,
      currentPrice: currentPrice ?? this.currentPrice,
      targetPrice: targetPrice ?? this.targetPrice,
      currency: currency ?? this.currency,
      retailer: retailer ?? this.retailer,
      lastUpdated: lastUpdated ?? this.lastUpdated,
      priceHistory: priceHistory ?? this.priceHistory,
    );
  }

  factory TrackedProduct.fromJson(Map<String, dynamic> json) {
    final rawHistory = json['price_history'] as List<dynamic>? ?? const [];
    final parsedHistory = rawHistory
        .whereType<Map<String, dynamic>>()
        .map(PricePoint.fromJson)
        .toList();

    final current = json['current_price'];
    final target = json['target_price'];
    final rawUpdated = (json['last_updated'] ?? '').toString();

    return TrackedProduct(
      id: (json['id'] ?? DateTime.now().millisecondsSinceEpoch).toString(),
      title: (json['title'] ?? 'Tracked Product').toString(),
      url: (json['url'] ?? '').toString(),
      imageUrl: (json['image_url'] ?? '').toString(),
      currentPrice: current is num
          ? current.toDouble()
          : double.tryParse(current?.toString() ?? '') ?? 0.0,
      targetPrice: target is num
          ? target.toDouble()
          : double.tryParse(target?.toString() ?? '') ?? 0.0,
      currency: (json['currency'] ?? '\$').toString(),
      retailer: (json['retailer'] ?? 'Online Store').toString(),
      lastUpdated: DateTime.tryParse(rawUpdated) ?? DateTime.now(),
      priceHistory: parsedHistory,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'title': title,
      'url': url,
      'image_url': imageUrl,
      'current_price': currentPrice,
      'target_price': targetPrice,
      'currency': currency,
      'retailer': retailer,
      'last_updated': lastUpdated.toIso8601String(),
      'price_history': priceHistory.map((p) => p.toJson()).toList(),
    };
  }
}
