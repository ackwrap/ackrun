# Native desktop contracts

The Flutter panel and tray control a separate Go service. Closing the panel or
exiting the client must preserve the service and core. Follow the shared
[platform boundaries](../AGENTS.md#platform-and-data-boundaries) when
synchronizing changes with the Vue WebUI.

## Integration

- Keep [management routes](lib/management_routes.dart) aligned with the
  [backend router](../backend/internal/api/router.go). Use `AckwrapApi` for
  authenticated requests and the existing dedicated methods for streams.
  Keep tokens out of URLs, command arguments and configuration files.
- Use [shared controls](../packages/ackwrap_ui/README.md) for common widgets
  and themes. Keep API access, navigation, storage and OS integration in the
  client. Check changed flows at narrow and wide window sizes.
- Update [localization sources](lib/l10n/) together, matching keys and
  placeholders to `app_en.arb`. Run `flutter gen-l10n` from `desktop/` when
  messages change or generated files are missing. Do not edit generated Dart.

## Verification

- In `desktop/`, use `flutter pub get --enforce-lockfile` for a fresh checkout
  with the existing lockfile. Run `flutter analyze --no-pub` and `flutter test --no-pub`.
  Route registration tests verify the wire contract; exercise the changed
  interaction separately with a widget or workflow test.
- For shared controls, run `flutter test --no-pub` in `packages/ackwrap_ui/`
  after dependency setup and check affected desktop consumers.
- The [live backend test](README.md#verification-and-packaging) is opt-in.
  Use an isolated test binary and temporary data. Report whether it ran when
  claiming backend integration coverage.
