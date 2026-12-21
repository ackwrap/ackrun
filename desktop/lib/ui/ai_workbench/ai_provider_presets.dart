part of 'ai_workbench_page.dart';

enum AiPresetCategory {
  international,
  domestic,
  aggregator,
  local,
  custom,
}

class AiModelPreset {
  const AiModelPreset({
    required this.id,
    this.contextWindow = 0,
    this.supportsTools = true,
    this.supportsVision = false,
    this.supportsReasoning = false,
    this.inputPrice = 0,
    this.outputPrice = 0,
    this.cacheReadPrice = 0,
    this.cacheWritePrice = 0,
  });

  final String id;
  final int contextWindow;
  final bool supportsTools;
  final bool supportsVision;
  final bool supportsReasoning;
  final double inputPrice;
  final double outputPrice;
  final double cacheReadPrice;
  final double cacheWritePrice;

  Map<String, Object?> toSpecJson() => {
    'id': id,
    'context_window': contextWindow,
    'supports_tools': supportsTools,
    'supports_vision': supportsVision,
    'supports_reasoning': supportsReasoning,
    'input_price': inputPrice,
    'output_price': outputPrice,
    'cache_read_price': cacheReadPrice,
    'cache_write_price': cacheWritePrice,
  };
}

class AiProviderPreset {
  const AiProviderPreset({
    required this.id,
    required this.name,
    required this.category,
    required this.protocol,
    required this.baseUrl,
    this.models = const [],
    this.defaultInputPrice = 0,
    this.defaultOutputPrice = 0,
    this.defaultCacheReadPrice = 0,
    this.defaultCacheWritePrice = 0,
    this.requiresKey = true,
  });

  final String id;
  final String name;
  final AiPresetCategory category;
  final String protocol;
  final String baseUrl;
  final List<AiModelPreset> models;
  final double defaultInputPrice;
  final double defaultOutputPrice;
  final double defaultCacheReadPrice;
  final double defaultCacheWritePrice;
  final bool requiresKey;
}

const List<AiProviderPreset> kAiProviderPresets = [
  // 国际厂商
  AiProviderPreset(
    id: 'openai',
    name: 'OpenAI',
    category: AiPresetCategory.international,
    protocol: 'openai',
    baseUrl: 'https://api.openai.com/v1',
    defaultInputPrice: 2.5,
    defaultOutputPrice: 10.0,
    defaultCacheReadPrice: 1.25,
    models: [
      AiModelPreset(
        id: 'gpt-5',
        contextWindow: 400000,
        supportsTools: true,
        supportsVision: true,
        supportsReasoning: true,
        inputPrice: 1.25,
        outputPrice: 10.0,
        cacheReadPrice: 0.125,
      ),
      AiModelPreset(
        id: 'gpt-5-mini',
        contextWindow: 400000,
        supportsTools: true,
        supportsVision: true,
        supportsReasoning: true,
        inputPrice: 0.25,
        outputPrice: 2.0,
        cacheReadPrice: 0.025,
      ),
      AiModelPreset(
        id: 'o3',
        contextWindow: 200000,
        supportsTools: true,
        supportsVision: true,
        supportsReasoning: true,
        inputPrice: 2.0,
        outputPrice: 8.0,
        cacheReadPrice: 0.5,
      ),
    ],
  ),
  AiProviderPreset(
    id: 'anthropic',
    name: 'Anthropic',
    category: AiPresetCategory.international,
    protocol: 'anthropic',
    baseUrl: 'https://api.anthropic.com/v1',
    defaultInputPrice: 3.0,
    defaultOutputPrice: 15.0,
    defaultCacheReadPrice: 0.3,
    defaultCacheWritePrice: 3.75,
    models: [
      AiModelPreset(
        id: 'claude-opus-4-1',
        contextWindow: 200000,
        supportsTools: true,
        supportsVision: true,
        supportsReasoning: true,
        inputPrice: 15.0,
        outputPrice: 75.0,
        cacheReadPrice: 1.5,
        cacheWritePrice: 18.75,
      ),
      AiModelPreset(
        id: 'claude-sonnet-4-5',
        contextWindow: 200000,
        supportsTools: true,
        supportsVision: true,
        supportsReasoning: true,
        inputPrice: 3.0,
        outputPrice: 15.0,
        cacheReadPrice: 0.3,
        cacheWritePrice: 3.75,
      ),
      AiModelPreset(
        id: 'claude-haiku-4-5',
        contextWindow: 200000,
        supportsTools: true,
        supportsVision: true,
        inputPrice: 1.0,
        outputPrice: 5.0,
        cacheReadPrice: 0.1,
        cacheWritePrice: 1.25,
      ),
    ],
  ),
  AiProviderPreset(
    id: 'gemini',
    name: 'Google Gemini',
    category: AiPresetCategory.international,
    protocol: 'gemini',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
    defaultInputPrice: 1.25,
    defaultOutputPrice: 10.0,
    defaultCacheReadPrice: 0.31,
    models: [
      AiModelPreset(
        id: 'gemini-2.5-pro',
        contextWindow: 1048576,
        supportsTools: true,
        supportsVision: true,
        supportsReasoning: true,
        inputPrice: 1.25,
        outputPrice: 10.0,
        cacheReadPrice: 0.31,
      ),
      AiModelPreset(
        id: 'gemini-2.5-flash',
        contextWindow: 1048576,
        supportsTools: true,
        supportsVision: true,
        supportsReasoning: true,
        inputPrice: 0.15,
        outputPrice: 0.6,
        cacheReadPrice: 0.0375,
      ),
    ],
  ),
  AiProviderPreset(
    id: 'xai',
    name: 'xAI (Grok)',
    category: AiPresetCategory.international,
    protocol: 'openai',
    baseUrl: 'https://api.x.ai/v1',
    defaultInputPrice: 3.0,
    defaultOutputPrice: 15.0,
    models: [
      AiModelPreset(
        id: 'grok-4',
        contextWindow: 256000,
        supportsTools: true,
        supportsVision: true,
        supportsReasoning: true,
        inputPrice: 3.0,
        outputPrice: 15.0,
      ),
      AiModelPreset(
        id: 'grok-3-mini',
        contextWindow: 131072,
        supportsTools: true,
        supportsReasoning: true,
        inputPrice: 0.3,
        outputPrice: 0.5,
      ),
    ],
  ),
  AiProviderPreset(
    id: 'mistral',
    name: 'Mistral AI',
    category: AiPresetCategory.international,
    protocol: 'openai',
    baseUrl: 'https://api.mistral.ai/v1',
    defaultInputPrice: 2.0,
    defaultOutputPrice: 6.0,
    models: [
      AiModelPreset(
        id: 'mistral-large-latest',
        contextWindow: 128000,
        supportsTools: true,
        inputPrice: 2.0,
        outputPrice: 6.0,
      ),
      AiModelPreset(
        id: 'codestral-latest',
        contextWindow: 256000,
        supportsTools: true,
        inputPrice: 0.3,
        outputPrice: 0.9,
      ),
    ],
  ),
  // 国内厂商
  AiProviderPreset(
    id: 'deepseek',
    name: 'DeepSeek',
    category: AiPresetCategory.domestic,
    protocol: 'openai',
    baseUrl: 'https://api.deepseek.com/v1',
    defaultInputPrice: 0.27,
    defaultOutputPrice: 1.1,
    defaultCacheReadPrice: 0.07,
    models: [
      AiModelPreset(
        id: 'deepseek-chat',
        contextWindow: 128000,
        supportsTools: true,
        inputPrice: 0.27,
        outputPrice: 1.1,
        cacheReadPrice: 0.07,
      ),
      AiModelPreset(
        id: 'deepseek-reasoner',
        contextWindow: 128000,
        supportsTools: true,
        supportsReasoning: true,
        inputPrice: 0.55,
        outputPrice: 2.19,
        cacheReadPrice: 0.14,
      ),
    ],
  ),
  AiProviderPreset(
    id: 'zhipu',
    name: '智谱 GLM (BigModel)',
    category: AiPresetCategory.domestic,
    protocol: 'openai',
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    defaultInputPrice: 0.5,
    defaultOutputPrice: 2.0,
    models: [
      AiModelPreset(
        id: 'glm-4.5',
        contextWindow: 128000,
        supportsTools: true,
        supportsReasoning: true,
        inputPrice: 0.5,
        outputPrice: 2.0,
      ),
      AiModelPreset(
        id: 'glm-4.5-air',
        contextWindow: 128000,
        supportsTools: true,
        inputPrice: 0.15,
        outputPrice: 0.6,
      ),
    ],
  ),
  AiProviderPreset(
    id: 'kimi',
    name: 'Kimi Code (Moonshot)',
    category: AiPresetCategory.domestic,
    protocol: 'anthropic',
    baseUrl: 'https://api.kimi.com/coding',
    defaultInputPrice: 0.6,
    defaultOutputPrice: 2.5,
    models: [
      AiModelPreset(
        id: 'kimi-for-coding',
        contextWindow: 256000,
        supportsTools: true,
        supportsReasoning: true,
        inputPrice: 0.6,
        outputPrice: 2.5,
      ),
    ],
  ),
  AiProviderPreset(
    id: 'minimax',
    name: 'MiniMax',
    category: AiPresetCategory.domestic,
    protocol: 'anthropic',
    baseUrl: 'https://api.minimaxi.com/anthropic',
    defaultInputPrice: 0.3,
    defaultOutputPrice: 1.2,
    models: [
      AiModelPreset(
        id: 'MiniMax-M2.5',
        contextWindow: 204800,
        supportsTools: true,
        supportsReasoning: true,
        inputPrice: 0.3,
        outputPrice: 1.2,
      ),
    ],
  ),
  AiProviderPreset(
    id: 'qwen',
    name: '通义千问 (DashScope)',
    category: AiPresetCategory.domestic,
    protocol: 'openai',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    defaultInputPrice: 0.4,
    defaultOutputPrice: 1.2,
    models: [
      AiModelPreset(
        id: 'qwen3-coder-plus',
        contextWindow: 262144,
        supportsTools: true,
        supportsReasoning: true,
        inputPrice: 0.4,
        outputPrice: 1.2,
      ),
      AiModelPreset(
        id: 'qwen-plus',
        contextWindow: 131072,
        supportsTools: true,
        inputPrice: 0.2,
        outputPrice: 0.6,
      ),
    ],
  ),
  AiProviderPreset(
    id: 'volcengine',
    name: '火山引擎 (方舟)',
    category: AiPresetCategory.domestic,
    protocol: 'openai',
    baseUrl: 'https://ark.cn-beijing.volces.com/api/v3',
    defaultInputPrice: 0.3,
    defaultOutputPrice: 0.9,
    models: [
      AiModelPreset(
        id: 'doubao-seed-1-6',
        contextWindow: 256000,
        supportsTools: true,
        supportsVision: true,
        supportsReasoning: true,
        inputPrice: 0.3,
        outputPrice: 0.9,
      ),
    ],
  ),
  // 聚合平台
  AiProviderPreset(
    id: 'openrouter',
    name: 'OpenRouter',
    category: AiPresetCategory.aggregator,
    protocol: 'openai',
    baseUrl: 'https://openrouter.ai/api/v1',
    models: [
      AiModelPreset(
        id: 'anthropic/claude-sonnet-4.5',
        contextWindow: 200000,
        supportsTools: true,
        supportsVision: true,
        supportsReasoning: true,
      ),
      AiModelPreset(
        id: 'openai/gpt-5',
        contextWindow: 400000,
        supportsTools: true,
        supportsVision: true,
        supportsReasoning: true,
      ),
    ],
  ),
  AiProviderPreset(
    id: 'siliconflow',
    name: '硅基流动 (SiliconFlow)',
    category: AiPresetCategory.aggregator,
    protocol: 'openai',
    baseUrl: 'https://api.siliconflow.cn/v1',
    models: [
      AiModelPreset(
        id: 'deepseek-ai/DeepSeek-V3',
        contextWindow: 128000,
        supportsTools: true,
      ),
      AiModelPreset(
        id: 'Qwen/Qwen3-Coder-480B-A35B-Instruct',
        contextWindow: 262144,
        supportsTools: true,
      ),
    ],
  ),
  // 本地模型
  AiProviderPreset(
    id: 'ollama',
    name: 'Ollama (Local)',
    category: AiPresetCategory.local,
    protocol: 'openai',
    baseUrl: 'http://127.0.0.1:11434/v1',
    requiresKey: false,
    models: [
      AiModelPreset(
        id: 'qwen3:latest',
        contextWindow: 65536,
        supportsTools: true,
        supportsReasoning: true,
      ),
    ],
  ),
  AiProviderPreset(
    id: 'lmstudio',
    name: 'LM Studio (Local)',
    category: AiPresetCategory.local,
    protocol: 'openai',
    baseUrl: 'http://127.0.0.1:1234/v1',
    requiresKey: false,
    models: [
      AiModelPreset(
        id: 'local-model',
        contextWindow: 32768,
        supportsTools: true,
      ),
    ],
  ),
  // 自定义
  AiProviderPreset(
    id: 'custom_openai',
    name: 'Custom OpenAI',
    category: AiPresetCategory.custom,
    protocol: 'openai',
    baseUrl: 'https://api.openai.com/v1',
  ),
  AiProviderPreset(
    id: 'custom_anthropic',
    name: 'Custom Anthropic',
    category: AiPresetCategory.custom,
    protocol: 'anthropic',
    baseUrl: 'https://api.anthropic.com/v1',
  ),
  AiProviderPreset(
    id: 'custom_gemini',
    name: 'Custom Gemini',
    category: AiPresetCategory.custom,
    protocol: 'gemini',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
  ),
];
