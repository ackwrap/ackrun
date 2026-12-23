part of 'ackwrap_api.dart';

/// Only locally authored messages may reach the toast and configuration preview.
final class _GenerationFailure extends ApiException {
  _GenerationFailure(super.message, {super.statusCode, super.code});
}

final class ConfigValidationException extends ApiException {
  ConfigValidationException({Object? diagnostic})
    : super(_validationMessage(diagnostic));
}

String? configGenerationErrorMessage(Object error) => switch (error) {
  _GenerationFailure(:final message) ||
  ConfigValidationException(:final message) => message,
  ApiException(code: 'NO_ENABLED_NODES') => strings.enableNodeFirst,
  ApiException(code: 'CONFIG_CONFIRMATION_REQUIRED') => strings.configPending,
  ManagedServiceUnavailable() => strings.managedServiceUnavailable,
  _ApiUnavailable() => strings.generationUnavailable,
  _InvalidApiResponse() => strings.generationBadResponse,
  _ApiTimeout() || TimeoutException() => strings.generationTimeout,
  _ => null,
};

Future<ApiException> _generationHttpError(HttpClientResponse response) async {
  final status = response.statusCode;
  final fallback = AckwrapApi._httpError(status);
  if (response.headers.contentType?.mimeType != 'application/json') {
    return fallback;
  }
  try {
    final data = AckwrapApi._decodeJson(
      await AckwrapApi._readResponseBytes(response, 8192),
    );
    if (data case {'error': {'code': final String code} && final Map error}) {
      final hint = switch ((status, code)) {
        (400, 'INVALID_REQUEST') =>
          strings.configureGenerationParametersInvalid,
        (500, 'CONFIG_GENERATE_SETTINGS_ERROR') =>
          strings.readConfigGenerationOptionsFailed,
        // apiresponse moves the original cause to diagnostic when translating
        // a summary. Older services and untranslated responses use message.
        (500, 'GENERATE_FAILED') =>
          _generationHint(error['diagnostic']) ??
              _generationHint(error['message']),
        _ => null,
      };
      if (hint != null) {
        return _GenerationFailure(hint, statusCode: status, code: code);
      }
    }
  } on ApiException {
    // Malformed and oversized bodies carry no usable diagnosis.
  }
  return fallback;
}

// GENERATE_FAILED covers multiple stages. Match the generator's known causes,
// never interpolating names, addresses, filenames or arbitrary server text.
String? _generationHint(Object? cause) {
  if (cause is! String) return null;
  final text = cause.toLowerCase();
  if (text.startsWith('tun ipv4 address invalid')) {
    return strings.generationTun4;
  }
  if (text.startsWith('tun ipv6 address invalid')) {
    return strings.generationTun6;
  }
  if (text.startsWith('clash api port ') && text.contains('conflict')) {
    return strings.generationClashConflict;
  }
  if ((text.startsWith('mixed port ') ||
          text.startsWith('could not generate inbounds: mixed entry port ')) &&
      text.contains('conflict')) {
    return strings.generationMixedConflict;
  }
  if (text.startsWith('the device rules require tun')) {
    return strings.generationDeviceMode;
  }
  if (text.startsWith('device rules need to enable dns')) {
    return strings.generationDeviceDns;
  }
  if (text.startsWith(
    'mac device rules cannot be combined with source address bypasses',
  )) {
    return strings.generationDeviceMacSourceBypass;
  }
  if (text.startsWith(
        'device rules cannot be activated at the same time as domain traffic exclusion',
      ) ||
      text.startsWith('device rules allow only local targets') ||
      text.startsWith(
        'mac device rules cannot be activated with the exclusion',
      ) ||
      text.contains('remove the direct link from the device first')) {
    return strings.generationDeviceExclusion;
  }
  if (text.contains('equipment rules ')) {
    if (text.contains('overlap')) return strings.generationDeviceOverlap;
    if (text.contains('fixed node policy') ||
        text.contains('not bound to enable proxy policy') ||
        text.contains('device policy must manually fix')) {
      return strings.generationDeviceNode;
    }
  }
  if (text.contains('proxy rules ') &&
      text.contains('not tied to a valid policy group')) {
    return strings.generationRulePolicy;
  }
  if (text.contains('sync geo data first') ||
      text.contains('synchronise geo data first') ||
      text.contains('geoip database is not ready')) {
    return strings.generationGeoMissing;
  }
  if (text.startsWith('could not generate outbounds: ')) {
    if (text.contains('invalid proxy chain') ||
        text.contains('proxy chain dependency') ||
        text.contains("can't discard the agency chain")) {
      return strings.generationChain;
    }
    if (text.startsWith('could not generate outbounds: wireguard node ')) {
      return strings.generationWireGuard;
    }
    if (text.contains('invalid server_ports')) {
      return strings.generationNodePort;
    }
    if (text.contains('use sing-box unsupported type')) {
      return strings.generationGroupType;
    }
    if (text.contains('no nodes available for the policy group') ||
        text.contains('no node group references available') ||
        text.contains('no node available for the policy group') ||
        text.contains('policy group has no available nodes')) {
      return strings.generationGroupNodes;
    }
    if (text.contains('requires a proxy path')) {
      return strings.generationProxyRequired;
    }
  }
  if (text.startsWith('could not validate the dns detour: dns server ')) {
    return text.contains('includes a direct option')
        ? strings.generationDnsDirect
        : strings.generationDnsDetour;
  }
  if (text.contains(
        'dns leak protection requires an available remote dns server',
      ) ||
      text.contains('device dns missing available proxy dns')) {
    return strings.generationDnsRemote;
  }
  if (text.contains('proxy dns final server ')) {
    return strings.generationDnsFinal;
  }
  if (text.startsWith('failed to generate dns configuration: ')) {
    if (text.contains('invalid conditions_json')) {
      return strings.generationDnsRule;
    }
    if (text.contains('dns hosts mapping ') &&
        text.contains('invalid configuration')) {
      return strings.generationDnsHosts;
    }
    if (text.contains('dns server ') &&
        (text.contains('invalid configuration') ||
            text.contains('options_json invalid'))) {
      return strings.generationDnsServer;
    }
  }
  if (text.startsWith('could not write the temporary configuration file')) {
    return strings.generationWrite;
  }
  if (text.startsWith('failed to save configuration generation parameters') ||
      text.startsWith('saving log settings failed')) {
    return strings.generationSaveSettings;
  }
  return null;
}

// sing-box reports both JSON paths and initialization steps. Keep only a
// known section, bounded numeric index and allowlisted field.
final _configLocation = RegExp(
  r'(?:^|: )(?:initialize |parse )?'
  r'(inbounds?|outbounds?|endpoints?|dns\.servers|dns server|dns\.rules|dns rule|'
  r'route\.rules|rule|route\.rule_set|rule-set)\[([0-9]{1,5})\]'
  r'(\.(?:type|tag|server_port|server_ports|listen_port|listen|address|stack|'
  r'tls|transport|outbound|outbounds|detour|rule_set|domain_regex)\b)?',
);

String _validationMessage(Object? cause) {
  if (cause is! String || cause.isEmpty || cause.length > 8192) {
    return strings.candidateConfigInvalid;
  }
  final text = cause.toLowerCase();
  final match = _configLocation.firstMatch(text);
  final section = switch (match?[1]) {
    'inbound' => 'inbounds',
    'outbound' => 'outbounds',
    'endpoint' => 'endpoints',
    'dns server' => 'dns.servers',
    'dns rule' => 'dns.rules',
    'rule' => 'route.rules',
    'rule-set' => 'route.rule_set',
    final other => other,
  };
  final advice = switch (text) {
    _
        when text.contains('unknown outbound type') ||
            text.contains('outbound type not found') =>
      strings.validationUnknownOutbound,
    _
        when text.contains('duplicate outbound/endpoint tag') ||
            text.contains('duplicate outbound tag') ||
            text.contains('duplicate endpoint tag') =>
      strings.validationDuplicateOutbound,
    _ when text.contains('duplicate dns server tag') =>
      strings.validationDuplicateDns,
    _
        when text.contains('dns server not found') ||
            (section == 'dns.rules' && text.contains('server not found')) =>
      strings.validationMissingDns,
    _ when text.contains('rule-set not found') =>
      strings.validationMissingRuleSet,
    _ when text.contains('outbound not found') =>
      strings.validationMissingOutbound,
    _ => switch (section) {
      'inbounds' => strings.validationInbound,
      'outbounds' || 'endpoints' => strings.validationOutbound,
      'dns.servers' => strings.generationDnsServer,
      'dns.rules' => strings.generationDnsRule,
      'route.rules' || 'route.rule_set' => strings.validationRouting,
      _ => null,
    },
  };
  if (advice == null) return strings.candidateConfigInvalid;
  if (section == null || match == null) return strings.validationReason(advice);
  final location = '$section[${match[2]}]${match[3] ?? ''}';
  return strings.validationLocation(location, advice);
}
