import 'package:intl/intl.dart';

/// Shared currency formatter using Indian numbering (`en_IN`) for INR (`₹`)
/// and standard grouping for USD/EUR/GBP, plus compact formatting for chart axes.
class PriceFormatter {
  PriceFormatter._();

  static String normalizeSymbol(String currency) {
    final trimmed = currency.trim();
    switch (trimmed.toUpperCase()) {
      case 'INR':
      case '₹':
        return '₹';
      case 'USD':
      case '\$':
        return '\$';
      case 'EUR':
      case '€':
        return '€';
      case 'GBP':
      case '£':
        return '£';
      default:
        return trimmed.isEmpty ? '₹' : trimmed;
    }
  }

  /// Formats a price with Indian comma grouping for INR (e.g., `₹1,29,999`, `₹1,042.12`).
  static String format(
    double amount, {
    String currency = '₹',
    int? decimalDigits,
  }) {
    final symbol = normalizeSymbol(currency);
    final digits = decimalDigits ??
        ((amount - amount.roundToDouble()).abs() < 0.005 ? 0 : 2);
    final locale = symbol == '₹' ? 'en_IN' : 'en_US';

    return NumberFormat.currency(
      locale: locale,
      symbol: symbol,
      decimalDigits: digits,
    ).format(amount);
  }

  /// Compact Y-axis label formatter so large values never clip or collide.
  /// Examples: `₹1.3L`, `₹45k`, `₹1,200`, `$1.5k`.
  static String formatCompactAxis(
    double amount, {
    String currency = '₹',
  }) {
    final symbol = normalizeSymbol(currency);

    if (symbol == '₹') {
      if (amount >= 100000) {
        final lakhs = amount / 100000;
        final text = lakhs % 1 == 0
            ? lakhs.toStringAsFixed(0)
            : lakhs.toStringAsFixed(lakhs >= 10 ? 1 : 2).replaceFirst(RegExp(r'\.?0+$'), '');
        return '$symbol${text}L';
      }
      if (amount >= 10000) {
        final thousands = amount / 1000;
        final text = thousands % 1 == 0
            ? thousands.toStringAsFixed(0)
            : thousands.toStringAsFixed(1).replaceFirst(RegExp(r'\.?0+$'), '');
        return '$symbol${text}k';
      }
      return format(amount, currency: symbol, decimalDigits: 0);
    }

    if (amount >= 1000000) {
      final millions = amount / 1000000;
      return '$symbol${millions.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')}M';
    }
    if (amount >= 10000) {
      final thousands = amount / 1000;
      return '$symbol${thousands.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')}k';
    }
    return format(amount, currency: symbol, decimalDigits: 0);
  }
}
