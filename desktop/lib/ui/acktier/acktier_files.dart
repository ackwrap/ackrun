import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../../ackwrap_api.dart' show ApiException;
import '../../acktier_api.dart';
import '../../l10n/desktop_language.dart';

class AckTierFiles {
  const AckTierFiles();

  static const _windows = WindowsOptions(lockParentWindow: true);

  Future<String?> readPolicy() => _read(
    title: strings.ackTierReadPolicy,
    limit: ackTierPolicyFileLimit,
    invalid: strings.ackTierInvalidPolicy,
  );

  Future<String?> readAuthorization() => _read(
    title: strings.ackTierSelectAuthorization,
    limit: ackTierAuthorizationFileLimit,
    invalid: strings.ackTierInvalidAuthorization,
  );

  Future<String?> readOwnerTrust() => _read(
    title: strings.ackTierImportTrust,
    limit: 64 * 1024,
    invalid: strings.ackTierInvalidTrust,
  );

  Future<String?> _read({
    required String title,
    required int limit,
    required String invalid,
  }) async {
    try {
      final selected = await FilePicker.pickFile(
        dialogTitle: title,
        type: FileType.custom,
        allowedExtensions: ['json'],
        windowsOptions: _windows,
      );
      if (selected == null) return null;
      if (selected.uri.scheme != 'file') throw ApiException(invalid);
      final file = await File.fromUri(selected.uri).open();
      try {
        final bytes = await file.read(limit + 1);
        if (bytes.isEmpty || bytes.length > limit) throw ApiException(invalid);
        return utf8.decode(bytes);
      } finally {
        await file.close();
      }
    } on ApiException {
      rethrow;
    } on FormatException {
      throw ApiException(invalid);
    } catch (_) {
      throw ApiException(strings.ackTierFileReadFailed);
    }
  }

  Future<bool> savePolicy(Uint8List bytes) async {
    try {
      return await FilePicker.saveFile(
            dialogTitle: strings.ackTierExportPolicy,
            fileName: 'policy.json',
            mimeType: 'application/json',
            bytes: bytes,
            windowsOptions: _windows,
          ) !=
          null;
    } catch (_) {
      throw ApiException(strings.ackTierFileSaveFailed);
    }
  }
}
