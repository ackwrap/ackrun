import 'dart:convert';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

final _suffix = RegExp(
  r'(?:节点|節點|流媒[体體]|串流|\s+(?:nodes?|proxies|streaming))$',
  caseSensitive: false,
);

Future<Map<String, String>> _parseNames(String source) async {
  final regions = jsonDecode(source) as Map<String, dynamic>;
  return {
    for (final entry in regions.entries)
      for (final name in (entry.value as List).cast<String>()) name: entry.key,
  };
}

class ProxyGroupFlag extends StatelessWidget {
  const ProxyGroupFlag({super.key, required this.name, required this.fallback});

  final String name;
  final Widget fallback;

  @override
  Widget build(BuildContext context) {
    final explicit = AckwrapCountryFlag.firstCodeInText(name);
    if (explicit != null) return AckwrapCountryFlag(explicit, size: 24);

    final label = name.trim().replaceFirst(_suffix, '').trim().toLowerCase();
    return FutureBuilder<Map<String, String>>(
      future: DefaultAssetBundle.of(context).loadStructuredData(
        'packages/ackwrap_ui/assets/flags/region-names.json',
        _parseNames,
      ),
      builder: (context, snapshot) {
        final code = snapshot.data?[label];
        return code == null ? fallback : AckwrapCountryFlag(code, size: 24);
      },
    );
  }
}
