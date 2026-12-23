/// Built-in reference metadata and per-1M-token USD pricing for well-known
/// models. Used both to enrich auto-fetched provider models without manual
/// entry and to estimate local agent session costs offline.
class AiKnownModelMeta {
  const AiKnownModelMeta({
    required this.pattern,
    this.contextWindow = 0,
    this.supportsTools = true,
    this.supportsVision = false,
    this.supportsReasoning = false,
    this.inputPrice = 0,
    this.outputPrice = 0,
    this.cacheReadPrice = 0,
    this.cacheWritePrice = 0,
  });

  final String pattern;
  final int contextWindow;
  final bool supportsTools;
  final bool supportsVision;
  final bool supportsReasoning;
  final double inputPrice;
  final double outputPrice;
  final double cacheReadPrice;
  final double cacheWritePrice;

  Map<String, Object?> toSpecJson(String modelId) => {
    'id': modelId,
    if (contextWindow > 0) 'context_window': contextWindow,
    'supports_tools': supportsTools,
    'supports_vision': supportsVision,
    'supports_reasoning': supportsReasoning,
    if (inputPrice > 0) 'input_price': inputPrice,
    if (outputPrice > 0) 'output_price': outputPrice,
    if (cacheReadPrice > 0) 'cache_read_price': cacheReadPrice,
    if (cacheWritePrice > 0) 'cache_write_price': cacheWritePrice,
  };
}

// Ordered from most-specific to broadest prefix/substring match.
const List<AiKnownModelMeta> _kKnownModelMetadata = [
  // OpenAI GPT-5 / o-series / GPT-4.1 / 4o
  AiKnownModelMeta(
    pattern: 'gpt-5-nano',
    contextWindow: 400000,
    supportsVision: true,
    supportsReasoning: true,
    inputPrice: 0.05,
    outputPrice: 0.4,
    cacheReadPrice: 0.005,
  ),
  AiKnownModelMeta(
    pattern: 'gpt-5-mini',
    contextWindow: 400000,
    supportsVision: true,
    supportsReasoning: true,
    inputPrice: 0.25,
    outputPrice: 2.0,
    cacheReadPrice: 0.025,
  ),
  AiKnownModelMeta(
    pattern: 'gpt-5-codex',
    contextWindow: 400000,
    supportsVision: true,
    supportsReasoning: true,
    inputPrice: 1.25,
    outputPrice: 10.0,
    cacheReadPrice: 0.125,
  ),
  AiKnownModelMeta(
    pattern: 'gpt-5',
    contextWindow: 400000,
    supportsVision: true,
    supportsReasoning: true,
    inputPrice: 1.25,
    outputPrice: 10.0,
    cacheReadPrice: 0.125,
  ),
  AiKnownModelMeta(
    pattern: 'o4-mini',
    contextWindow: 200000,
    supportsVision: true,
    supportsReasoning: true,
    inputPrice: 1.1,
    outputPrice: 4.4,
    cacheReadPrice: 0.275,
  ),
  AiKnownModelMeta(
    pattern: 'o3-mini',
    contextWindow: 200000,
    supportsReasoning: true,
    inputPrice: 1.1,
    outputPrice: 4.4,
    cacheReadPrice: 0.55,
  ),
  AiKnownModelMeta(
    pattern: 'o3',
    contextWindow: 200000,
    supportsVision: true,
    supportsReasoning: true,
    inputPrice: 2.0,
    outputPrice: 8.0,
    cacheReadPrice: 0.5,
  ),
  AiKnownModelMeta(
    pattern: 'gpt-4.1-mini',
    contextWindow: 1047576,
    supportsVision: true,
    inputPrice: 0.4,
    outputPrice: 1.6,
    cacheReadPrice: 0.1,
  ),
  AiKnownModelMeta(
    pattern: 'gpt-4.1-nano',
    contextWindow: 1047576,
    supportsVision: true,
    inputPrice: 0.1,
    outputPrice: 0.4,
    cacheReadPrice: 0.025,
  ),
  AiKnownModelMeta(
    pattern: 'gpt-4.1',
    contextWindow: 1047576,
    supportsVision: true,
    inputPrice: 2.0,
    outputPrice: 8.0,
    cacheReadPrice: 0.5,
  ),
  AiKnownModelMeta(
    pattern: 'gpt-4o-mini',
    contextWindow: 128000,
    supportsVision: true,
    inputPrice: 0.15,
    outputPrice: 0.6,
    cacheReadPrice: 0.075,
  ),
  AiKnownModelMeta(
    pattern: 'gpt-4o',
    contextWindow: 128000,
    supportsVision: true,
    inputPrice: 2.5,
    outputPrice: 10.0,
    cacheReadPrice: 1.25,
  ),

  // Anthropic Claude
  AiKnownModelMeta(
    pattern: 'claude-opus-4',
    contextWindow: 200000,
    supportsVision: true,
    supportsReasoning: true,
    inputPrice: 15.0,
    outputPrice: 75.0,
    cacheReadPrice: 1.5,
    cacheWritePrice: 18.75,
  ),
  AiKnownModelMeta(
    pattern: 'claude-sonnet-4',
    contextWindow: 200000,
    supportsVision: true,
    supportsReasoning: true,
    inputPrice: 3.0,
    outputPrice: 15.0,
    cacheReadPrice: 0.3,
    cacheWritePrice: 3.75,
  ),
  AiKnownModelMeta(
    pattern: 'claude-haiku-4',
    contextWindow: 200000,
    supportsVision: true,
    inputPrice: 1.0,
    outputPrice: 5.0,
    cacheReadPrice: 0.1,
    cacheWritePrice: 1.25,
  ),
  AiKnownModelMeta(
    pattern: 'claude-3-7-sonnet',
    contextWindow: 200000,
    supportsVision: true,
    supportsReasoning: true,
    inputPrice: 3.0,
    outputPrice: 15.0,
    cacheReadPrice: 0.3,
    cacheWritePrice: 3.75,
  ),
  AiKnownModelMeta(
    pattern: 'claude-3-5-sonnet',
    contextWindow: 200000,
    supportsVision: true,
    inputPrice: 3.0,
    outputPrice: 15.0,
    cacheReadPrice: 0.3,
    cacheWritePrice: 3.75,
  ),
  AiKnownModelMeta(
    pattern: 'claude-3-5-haiku',
    contextWindow: 200000,
    inputPrice: 0.8,
    outputPrice: 4.0,
    cacheReadPrice: 0.08,
    cacheWritePrice: 1.0,
  ),

  // Google Gemini
  AiKnownModelMeta(
    pattern: 'gemini-2.5-pro',
    contextWindow: 1048576,
    supportsVision: true,
    supportsReasoning: true,
    inputPrice: 1.25,
    outputPrice: 10.0,
    cacheReadPrice: 0.31,
  ),
  AiKnownModelMeta(
    pattern: 'gemini-2.5-flash-lite',
    contextWindow: 1048576,
    supportsVision: true,
    inputPrice: 0.1,
    outputPrice: 0.4,
    cacheReadPrice: 0.025,
  ),
  AiKnownModelMeta(
    pattern: 'gemini-2.5-flash',
    contextWindow: 1048576,
    supportsVision: true,
    supportsReasoning: true,
    inputPrice: 0.3,
    outputPrice: 2.5,
    cacheReadPrice: 0.075,
  ),
  AiKnownModelMeta(
    pattern: 'gemini-2.0-flash',
    contextWindow: 1048576,
    supportsVision: true,
    inputPrice: 0.1,
    outputPrice: 0.4,
    cacheReadPrice: 0.025,
  ),

  // DeepSeek
  AiKnownModelMeta(
    pattern: 'deepseek-reasoner',
    contextWindow: 128000,
    supportsReasoning: true,
    inputPrice: 0.55,
    outputPrice: 2.19,
    cacheReadPrice: 0.14,
  ),
  AiKnownModelMeta(
    pattern: 'deepseek-r1',
    contextWindow: 128000,
    supportsReasoning: true,
    inputPrice: 0.55,
    outputPrice: 2.19,
    cacheReadPrice: 0.14,
  ),
  AiKnownModelMeta(
    pattern: 'deepseek-chat',
    contextWindow: 128000,
    inputPrice: 0.27,
    outputPrice: 1.1,
    cacheReadPrice: 0.07,
  ),
  AiKnownModelMeta(
    pattern: 'deepseek-v3',
    contextWindow: 128000,
    inputPrice: 0.27,
    outputPrice: 1.1,
    cacheReadPrice: 0.07,
  ),

  // Domestic & Open-weights families
  AiKnownModelMeta(
    pattern: 'kimi-k2',
    contextWindow: 128000,
    inputPrice: 0.6,
    outputPrice: 2.5,
    cacheReadPrice: 0.15,
  ),
  AiKnownModelMeta(
    pattern: 'glm-4.5',
    contextWindow: 128000,
    supportsReasoning: true,
    inputPrice: 0.6,
    outputPrice: 2.2,
  ),
  AiKnownModelMeta(
    pattern: 'glm-4',
    contextWindow: 128000,
    inputPrice: 0.5,
    outputPrice: 1.5,
  ),
  AiKnownModelMeta(
    pattern: 'qwen3-coder',
    contextWindow: 256000,
    inputPrice: 0.4,
    outputPrice: 1.6,
  ),
  AiKnownModelMeta(
    pattern: 'qwen-max',
    contextWindow: 128000,
    inputPrice: 1.6,
    outputPrice: 6.4,
  ),
  AiKnownModelMeta(
    pattern: 'qwen-plus',
    contextWindow: 128000,
    inputPrice: 0.4,
    outputPrice: 1.2,
  ),
  AiKnownModelMeta(
    pattern: 'grok-4',
    contextWindow: 256000,
    supportsVision: true,
    supportsReasoning: true,
    inputPrice: 3.0,
    outputPrice: 15.0,
    cacheReadPrice: 0.75,
  ),
  AiKnownModelMeta(
    pattern: 'grok-3',
    contextWindow: 131072,
    supportsReasoning: true,
    inputPrice: 3.0,
    outputPrice: 15.0,
  ),
];

/// Normalizes a provider-prefixed model ID (e.g. `anthropic/claude-sonnet-4-5`,
/// `models/gemini-2.5-pro`, `us.anthropic.claude-sonnet-4-5-20250929-v1:0`) to
/// a canonical lower-case key for metadata lookup.
String normalizeModelKey(String raw) {
  var s = raw.trim().toLowerCase();
  if (s.isEmpty) return '';
  final slash = s.lastIndexOf('/');
  if (slash >= 0 && slash + 1 < s.length) {
    s = s.substring(slash + 1);
  }
  s = s.replaceFirst(RegExp(r'^(?:us|eu|ap|global)\.[a-z0-9_-]+\.'), '');
  return s;
}

/// Returns built-in reference metadata for [modelId], or `null` when unknown.
AiKnownModelMeta? lookupKnownModelMetadata(String modelId) {
  final key = normalizeModelKey(modelId);
  if (key.isEmpty) return null;
  for (final meta in _kKnownModelMetadata) {
    if (key == meta.pattern ||
        key.startsWith('${meta.pattern}-') ||
        key.startsWith('${meta.pattern}.') ||
        key.startsWith('${meta.pattern}:') ||
        key.contains(meta.pattern)) {
      return meta;
    }
  }
  return null;
}

/// Estimates USD cost for a token breakdown using built-in reference pricing.
/// Returns `null` when the model has no known reference pricing.
double? estimateLocalModelCostUsd({
  required String modelId,
  required int inputTokens,
  required int outputTokens,
  int cacheReadTokens = 0,
  int cacheWriteTokens = 0,
}) {
  final meta = lookupKnownModelMetadata(modelId);
  if (meta == null || (meta.inputPrice <= 0 && meta.outputPrice <= 0)) {
    return null;
  }
  final cacheReadRate = meta.cacheReadPrice > 0
      ? meta.cacheReadPrice
      : meta.inputPrice * 0.25;
  final cacheWriteRate = meta.cacheWritePrice > 0
      ? meta.cacheWritePrice
      : meta.inputPrice * 1.25;
  final total =
      (inputTokens * meta.inputPrice +
          outputTokens * meta.outputPrice +
          cacheReadTokens * cacheReadRate +
          cacheWriteTokens * cacheWriteRate) /
      1000000.0;
  return total.isFinite && total >= 0 ? total : null;
}

/// Builds auto-enriched `model_catalog` JSON entries for a list of fetched
/// model IDs while preserving any existing user-edited catalog specs.
List<Map<String, Object?>> enrichModelCatalogSpecs(
  Iterable<String> modelIds, {
  Iterable<Map<String, Object?>> existing = const [],
}) {
  final byId = <String, Map<String, Object?>>{};
  for (final item in existing) {
    final id = (item['id'] as String? ?? '').trim();
    if (id.isNotEmpty) {
      byId[id] = Map<String, Object?>.from(item);
    }
  }
  for (final raw in modelIds) {
    final id = raw.trim();
    if (id.isEmpty || byId.containsKey(id)) continue;
    final meta = lookupKnownModelMetadata(id);
    if (meta != null) {
      byId[id] = meta.toSpecJson(id);
    }
  }
  return byId.values.toList();
}
