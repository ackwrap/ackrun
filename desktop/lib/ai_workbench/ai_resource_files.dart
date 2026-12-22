part of 'ai_client_integrator.dart';

// Only the owned fragment is shown in the confirmation dialog. In particular
// the surrounding client config and backups may contain credentials.
class AiResourcePlan {
  const AiResourcePlan._(
    this.client,
    this.path,
    this.before,
    this.after,
    this.change,
    this._root,
    this._writes,
  );
  final AiCliClient client;
  final String path;
  final String? before, after;
  final Map<String, Object?> change;
  final Directory _root;
  final List<_FileMutation> _writes;
  bool get keepLocalFile => _writes.isEmpty;
}

String _resourcePath(
  String kind,
  String name,
  AiCliClient client,
  bool project,
) {
  if (!RegExp(r'^[a-z0-9]+(-[a-z0-9]+)*$').hasMatch(name) ||
      name.length > 64 ||
      RegExp(r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$').hasMatch(name)) {
    throw const FormatException('Invalid resource name');
  }
  final folder = switch (client) {
    AiCliClient.codex => '.codex',
    AiCliClient.claudeCode => '.claude',
    AiCliClient.claudeDesktop => '.config/Claude',
    AiCliClient.antigravity => project ? '.agents' : '.gemini/config',
    AiCliClient.openCode => project ? '.opencode' : '.config/opencode',
    AiCliClient.cursorCli => '.cursor',
    AiCliClient.copilotCli => '.copilot',
  };
  return switch (kind) {
    'skill' =>
      client == AiCliClient.codex
          ? '.agents/skills/$name/SKILL.md'
          : '$folder/skills/$name/SKILL.md',
    'agent' =>
      client == AiCliClient.codex
          ? '$folder/agents/$name.toml'
          : '$folder/agents/$name.md',
    'rule' when client == AiCliClient.claudeCode => '.claude/rules/$name.md',
    'instruction' when client == AiCliClient.antigravity =>
      project ? 'GEMINI.md' : '.gemini/GEMINI.md',
    'instruction' =>
      (project ? '' : '$folder/') +
          switch (client) {
            AiCliClient.claudeCode || AiCliClient.claudeDesktop => 'CLAUDE.md',
            _ => 'AGENTS.md',
          },
    'mcp' => switch (client) {
      AiCliClient.claudeCode => project ? '.mcp.json' : '.claude.json',
      AiCliClient.claudeDesktop =>
        project ? '.mcp.json' : '.config/Claude/claude_desktop_config.json',
      AiCliClient.codex => '.codex/config.toml',
      AiCliClient.antigravity => '$folder/mcp_config.json',
      AiCliClient.openCode =>
        project ? 'opencode.json' : '$folder/opencode.json',
      AiCliClient.cursorCli => '.cursor/mcp.json',
      AiCliClient.copilotCli => '.copilot/mcp-config.json',
    },
    _ => throw const FormatException('Unsupported resource'),
  };
}

Never _resourceConflict() => throw const AiClientConflictException(
  AiClientConflictCode.modifiedExternally,
);

String? _resourceRead(Directory root, File file) {
  final prefix = root.path.endsWith(Platform.pathSeparator)
      ? root.path
      : '${root.path}${Platform.pathSeparator}';
  if (!file.path.startsWith(prefix) ||
      FileSystemEntity.typeSync(root.path, followLinks: false) !=
          FileSystemEntityType.directory) {
    _resourceConflict();
  }
  var path = root.path;
  final segments = file.path
      .substring(prefix.length)
      .split(Platform.pathSeparator);
  for (final segment in segments.take(segments.length - 1)) {
    if (segment == '.' || segment == '..' || segment.isEmpty) {
      _resourceConflict();
    }
    path = path.endsWith(Platform.pathSeparator)
        ? '$path$segment'
        : '$path${Platform.pathSeparator}$segment';
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.directory) _resourceConflict();
  }
  final type = FileSystemEntity.typeSync(file.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return null;
  if (type != FileSystemEntityType.file || file.lengthSync() > 4 << 20) {
    _resourceConflict();
  }
  return file.readAsStringSync();
}

typedef _ResourcePatch = ({String? document, String? before, String? after});

// Adapted from internal/library/instructions.go split and withBlock in
// yetone/magpie @ 757c20deefb6a63d4462174c5f91a192145c65c5.
// Copyright (c) 2026 yetone. MIT, see backend/internal/ai/gateway/AI-Gateway-LICENSE.txt.
// Use a marker per resource and retain the user's text outside that block.
_ResourcePatch _resourceInstruction(
  String? original,
  String name,
  String? output,
  bool created,
) {
  final text = original ?? '';
  final begin = '<!-- ackwrap:instruction:$name -->';
  final end = '<!-- ackwrap:end:$name -->';
  final i = text.indexOf(begin), j = text.indexOf(end);
  if ((i < 0) != (j < 0) ||
      i > j ||
      i != text.lastIndexOf(begin) ||
      j != text.lastIndexOf(end)) {
    _resourceConflict();
  }
  final newline = text.contains('\r\n') ? '\r\n' : '\n';
  final before = i < 0 ? null : text.substring(i, j + end.length);
  final after = output == null
      ? null
      : '$begin$newline${output.replaceAll('\r\n', '\n').replaceAll('\n', newline)}$newline$end';
  if (before == null && after == null) {
    return (before: null, after: null, document: original);
  }
  var left = i < 0 ? text : text.substring(0, i);
  var right = i < 0 ? '' : text.substring(j + end.length);
  if (before == null && left.isNotEmpty) left += '$newline$newline';
  if (after == null && left.endsWith('$newline$newline')) {
    left = left.substring(0, left.length - newline.length * 2);
  }
  final next = '$left${after ?? ''}$right';
  return (
    before: before,
    after: after,
    document: created && next.isEmpty ? null : next,
  );
}

_ResourcePatch _resourceMcp(
  String? raw,
  AiCliClient client,
  String name,
  String? output,
  bool created,
) {
  final text = raw ?? '';
  final toml = client == AiCliClient.codex ? CodexToml.parse(text) : null;
  final group = toml != null
      ? 'mcp_servers'
      : client == AiCliClient.openCode
      ? 'mcp'
      : 'mcpServers';
  final root =
      toml?.values ?? AiClientIntegrator._decodeJsonObjectOrEmpty(text);
  final members = root[group];
  if (root.containsKey(group) && members is! Map) _resourceConflict();
  final servers = members as Map? ?? const {};
  final current = servers[name];
  if (servers.containsKey(name) && current is! Map) _resourceConflict();
  String? canonical(Map? m) => m == null
      ? null
      : jsonEncode({
          for (final k in (m.keys.cast<String>().toList()..sort())) k: m[k],
        });
  final entry = output == null
      ? null
      : Map<String, dynamic>.from(jsonDecode(output) as Map);
  final previous = canonical(current as Map?);
  final next = canonical(entry);
  if (previous == next) return (before: previous, after: next, document: raw);
  if (created &&
      entry == null &&
      servers.length == 1 &&
      root.length == 1 &&
      toml == null) {
    return (before: previous, after: null, document: null);
  }
  String? document;
  if (toml != null) {
    final section = entry == null
        ? null
        : '[$group.$name]\n${TomlDocument.fromMap(entry).toString().trimRight()}';
    document = toml.replaceSection(group, name, section: section);
    if (created && entry == null && document.trim().isEmpty) document = null;
  } else {
    document = entry == null
        ? McpClientInstaller.removeJsonServer(text, name, group: group)
        : McpClientInstaller.mergeJsonServer(text, name, entry, group: group);
  }
  return (document: document, before: previous, after: next);
}

class AiLocalSkill {
  const AiLocalSkill._(this._root, this.file, this.client, this.name);
  final Directory _root;
  final File file;
  final AiCliClient client;
  final String name;
  String read() {
    final text = _resourceRead(_root, file);
    if (text == null || utf8.encode(text).length > 48 << 10) {
      throw const FormatException();
    }
    return text;
  }
}

extension AiResourceFiles on AiClientIntegrator {
  Directory _resourceRoot(String? directory) {
    final root = directory == null
        ? resolveHomeDirectory()
        : projectDirectory?.call(directory) ?? Directory(directory);
    if (root == null ||
        !root.isAbsolute ||
        root.path.split(RegExp(r'[\\/]')).contains('..')) {
      _resourceConflict();
    }
    return root;
  }

  // An edited file is user-owned. Only an explicit withdrawal may drop the
  // binding while leaving that file alone (upstream syncOwnFiles).
  AiResourcePlan keepEditedResource({
    required AiCliClient client,
    required String kind,
    required String name,
    String? directory,
  }) {
    final root = _resourceRoot(directory);
    final sep = Platform.pathSeparator;
    final relative = _resourcePath(
      kind,
      name,
      client,
      directory != null,
    ).replaceAll('/', sep);
    return AiResourcePlan._(
      client,
      '${root.path}$sep$relative',
      null,
      null,
      {'client': client.id, 'digest': ''},
      root,
      const [],
    );
  }

  // No file paths are accepted from a rendered resource. Only the verified
  // local environment and selected project determine the destination.
  AiResourcePlan previewResource({
    required AiCliClient client,
    required String kind,
    required String name,
    required String? output,
    Map<String, dynamic>? binding,
    String? directory,
  }) {
    final root = _resourceRoot(directory);
    final relative = _resourcePath(kind, name, client, directory != null);
    final sep = Platform.pathSeparator;
    final file = File(
      '${root.path}${root.path.endsWith(sep) ? '' : sep}${relative.replaceAll('/', sep)}',
    );
    String? read(File f) => _resourceRead(root, f);
    final content = read(file);
    if (client == AiCliClient.codex &&
        kind == 'instruction' &&
        read(File('${file.parent.path}${sep}AGENTS.override.md')) != null &&
        output != null) {
      _resourceConflict();
    }
    if (client == AiCliClient.openCode &&
        kind == 'mcp' &&
        content == null &&
        read(File('${file.path}c')) != null) {
      _resourceConflict();
    }
    if (output == null && binding == null ||
        output != null && output.trim().isEmpty) {
      _resourceConflict();
    }
    var created = binding?['created'] == true || content == null;
    _ResourcePatch transform(String? raw, bool newFile) {
      final patch = switch (kind) {
        'mcp' => _resourceMcp(raw, client, name, output, newFile),
        'instruction' => _resourceInstruction(raw, name, output, newFile),
        _ => (before: raw, after: output, document: output),
      };
      if (patch.before != null &&
          (binding == null ||
              AiClientIntegrator._sha256(patch.before!) != binding['digest'])) {
        _resourceConflict();
      }
      return patch;
    }

    final patch = transform(content, created);
    final writes = <_FileMutation>[];
    void replace(File f, String? before, String? after) {
      writes.add(_FileMutation(file: f, before: before, after: after));
    }

    replace(file, content, patch.document);

    // Codex and OpenCode use the same file for routing and MCP. Merge this
    // member into the restore baseline too, preserving other managed state.
    if (kind == 'mcp' &&
        directory == null &&
        _targets(root, client).any((f) => f.path == file.path)) {
      final meta = AiClientIntegrator._metaFile(file);
      final orig = AiClientIntegrator._origBackupFile(file);
      final absent = AiClientIntegrator._absentBackupFile(file);
      final metadata = read(meta),
          original = read(orig),
          missing = read(absent);
      if (metadata != null || original != null || missing != null) {
        if (metadata == null ||
            content == null ||
            patch.document == null ||
            (original == null) == (missing == null)) {
          _resourceConflict();
        }
        final info = Map<String, dynamic>.from(jsonDecode(metadata) as Map);
        if (info['written_sha256'] != AiClientIntegrator._sha256(content) ||
            info['orig_sha256'] !=
                (original == null
                    ? null
                    : AiClientIntegrator._sha256(original))) {
          _resourceConflict();
        }
        created = created || original == null;
        final baseline = transform(
          original,
          created || info['resource_created'] == true,
        ).document;
        if (original == null && baseline != null) {
          info['resource_created'] = true;
        }
        if (baseline == null) info.remove('resource_created');
        info['written_sha256'] = AiClientIntegrator._sha256(patch.document!);
        info['orig_sha256'] = baseline == null
            ? null
            : AiClientIntegrator._sha256(baseline);
        replace(orig, original, baseline);
        replace(absent, missing, baseline == null ? 'absent\n' : null);
        replace(meta, metadata, '${jsonEncode(info)}\n');
      } else {
        // A gateway apply between preview and confirmation invalidates it.
        replace(meta, null, null);
        replace(orig, null, null);
        replace(absent, null, null);
      }
    }
    String? preview(String? fragment) => fragment == null
        ? null
        : AiClientIntegrator._redactInlineSecrets(fragment);
    return AiResourcePlan._(
      client,
      file.path,
      preview(patch.before),
      preview(patch.after),
      {
        'client': client.id,
        'digest': patch.after == null
            ? ''
            : AiClientIntegrator._sha256(patch.after!),
        if (created) 'created': true,
      },
      root,
      writes,
    );
  }

  Future<void> applyResources(
    List<AiResourcePlan> plans, {
    required Future<void> Function() commitWorkspace,
  }) async {
    if (plans.isEmpty) throw const FormatException();
    final changes = <_FileMutation>[];
    for (final plan in plans) {
      for (final m in plan._writes) {
        if (_resourceRead(plan._root, m.file) != m.before) {
          throw const AiClientConflictException(
            AiClientConflictCode.changedSincePreview,
          );
        }
        if (m.before != m.after) changes.add(m);
      }
    }
    await _commitWithWorkspace(changes, commitWorkspace);
  }
}
