import 'dart:convert';
import 'dart:io';

/// A locally running OpenAI-compatible model server discovered on loopback
/// (e.g. Ollama or LM Studio). Strictly loopback-only, read-only and bounded.
class AiLocalModelService {
  const AiLocalModelService({
    required this.id,
    required this.name,
    required this.protocol,
    required this.baseUrl,
    required this.models,
  });

  final String id;
  final String name;
  final String protocol;
  final String baseUrl;
  final List<String> models;
}

typedef LocalModelServiceProbe = Future<List<AiLocalModelService>> Function();

Future<Map<String, dynamic>?> _fetchLocalJson(
  Uri uri, {
  Duration timeout = const Duration(milliseconds: 650),
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    final req = await client.getUrl(uri).timeout(timeout);
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final resp = await req.close().timeout(timeout);
    if (resp.statusCode != 200) return null;
    final bytes = <int>[];
    const maxBytes = 512 * 1024;
    await for (final chunk in resp.timeout(timeout)) {
      if (bytes.length + chunk.length > maxBytes) break;
      bytes.addAll(chunk);
    }
    final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
    return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

/// Discovers locally running Ollama (`127.0.0.1:11434`) and LM Studio
/// (`127.0.0.1:1234`) servers and returns their currently available models.
/// Never touches non-loopback hosts.
Future<List<AiLocalModelService>> discoverLocalModelServices({
  int ollamaPort = 11434,
  int lmStudioPort = 1234,
  Duration timeout = const Duration(milliseconds: 650),
}) async {
  final results = await Future.wait([
    _probeOllama(ollamaPort, timeout),
    _probeLmStudio(lmStudioPort, timeout),
  ]);
  return [for (final item in results) ?item];
}

Future<AiLocalModelService?> _probeOllama(int port, Duration timeout) async {
  final body = await _fetchLocalJson(
    Uri.http('127.0.0.1:$port', '/api/tags'),
    timeout: timeout,
  );
  if (body == null) return null;
  final rawModels = body['models'];
  final ids = <String>{};
  if (rawModels is List) {
    for (final item in rawModels) {
      if (item is Map) {
        final name = (item['name'] ?? item['model'] ?? '').toString().trim();
        if (name.isNotEmpty) ids.add(name);
      }
    }
  }
  final sorted = ids.toList()..sort();
  return AiLocalModelService(
    id: 'ollama',
    name: 'Ollama',
    protocol: 'openai',
    baseUrl: 'http://127.0.0.1:$port/v1',
    models: sorted,
  );
}

Future<AiLocalModelService?> _probeLmStudio(int port, Duration timeout) async {
  final body = await _fetchLocalJson(
    Uri.http('127.0.0.1:$port', '/v1/models'),
    timeout: timeout,
  );
  if (body == null) return null;
  final rawModels = body['data'];
  final ids = <String>{};
  if (rawModels is List) {
    for (final item in rawModels) {
      if (item is Map) {
        final id = (item['id'] ?? '').toString().trim();
        if (id.isNotEmpty) ids.add(id);
      }
    }
  }
  final sorted = ids.toList()..sort();
  return AiLocalModelService(
    id: 'lmstudio',
    name: 'LM Studio',
    protocol: 'openai',
    baseUrl: 'http://127.0.0.1:$port/v1',
    models: sorted,
  );
}
