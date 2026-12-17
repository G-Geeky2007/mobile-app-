/// Normalized recommendation category returned by Gemini via `POST /ai-verdict`.
enum VerdictAction {
  buyNow,
  wait,
  watch;

  static VerdictAction fromRaw(String raw) {
    final normalized = raw.trim().toUpperCase();
    if (normalized.contains('BUY')) return VerdictAction.buyNow;
    if (normalized.contains('WAIT') || normalized.contains('HOLD')) {
      return VerdictAction.wait;
    }
    return VerdictAction.watch;
  }
}

/// AI deal analysis response from `POST /ai-verdict`.
class AiVerdict {
  final String verdict;
  final VerdictAction action;
  final double confidence;
  final String summary;
  final List<String> reasoning;
  final String recommendedAction;
  final DateTime generatedAt;
  final bool isFallback;

  const AiVerdict({
    required this.verdict,
    required this.action,
    required this.confidence,
    required this.summary,
    required this.reasoning,
    required this.recommendedAction,
    required this.generatedAt,
    this.isFallback = false,
  });

  factory AiVerdict.fromJson(
    Map<String, dynamic> json, {
    bool isFallback = false,
  }) {
    final rawVerdict = (json['verdict'] ?? json['decision'] ?? 'WATCH')
        .toString()
        .toUpperCase();
    final rawConfidence = json['confidence'];
    final parsedConfidence = rawConfidence is num
        ? rawConfidence.toDouble().clamp(0.0, 1.0)
        : 0.78;

    final rawReasoning = json['reasoning'];
    final List<String> reasoningList;
    if (rawReasoning is List) {
      reasoningList = rawReasoning.map((item) => item.toString()).toList();
    } else if (rawReasoning is String && rawReasoning.trim().isNotEmpty) {
      reasoningList = [rawReasoning.trim()];
    } else {
      reasoningList = const [];
    }

    final summaryText =
        (json['summary'] ?? json['explanation'] ?? 'Price trend analyzed.')
            .toString();

    final recommended = (json['recommended_action'] ??
            json['recommendation'] ??
            'Monitor price movements against your target alert.')
        .toString();

    return AiVerdict(
      verdict: rawVerdict,
      action: VerdictAction.fromRaw(rawVerdict),
      confidence: parsedConfidence,
      summary: summaryText,
      reasoning: reasoningList,
      recommendedAction: recommended,
      generatedAt: DateTime.now(),
      isFallback: isFallback,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'verdict': verdict,
      'confidence': confidence,
      'summary': summary,
      'reasoning': reasoning,
      'recommended_action': recommendedAction,
    };
  }
}
