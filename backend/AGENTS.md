# Backend contracts

Follow [root validation](../AGENTS.md#validation). Use the same [runner](scripts/embedded-core.py)
for focused checks so they use the indexed pin, ordered patches and build tags.
For example, to test rule reloads from `backend/`:

```sh
python scripts/embedded-core.py test -run '^TestRuleReload' ./internal/service
```

## Architecture

- [Server startup](cmd/server/main.go) reads process settings. Wire shared
  services and lifecycle in [application](internal/application/application.go);
  register routes in [internal/api](internal/api/router.go).
- Keep the stack pinned in [go.mod](go.mod) and `go.sum`. Use the existing
  SQLite store; new infrastructure needs a concrete requirement.
- `handler` translates HTTP requests and responses; `service` owns behavior,
  orchestration and logging; `store` owns SQL; `model` defines data types.
  Keep Gin out of services and SQL and core execution out of handlers.
  Split `parser` by protocol and keep it independent of HTTP and storage.
- Use `internal/paths.Paths` for filesystem locations. Preserve environment
  overrides, legacy config migration, active config selection and backup exclusion.
  Defaults and markers are maintained in `internal/paths/paths.go`.
- Put DDL in `internal/store/migrations.go`. Add columns with the existing
  `ALTER TABLE` convention and ignore only allowlisted duplicate-column errors
  through `isDuplicateColumnMigration()`. Verify migrations preserve existing data.

## API and observability

- REST uses `/api/v1`. Errors retain
  `{ "error": { "code": "STRING_CODE", "message": "...", "details": {} } }`.
  Return resources directly on success, or `{ "success": true, "message": "..." }`
  for actions. Preserve existing API contracts when extending a feature.
- The realtime channel is `/api/v1/realtime/ws`. Events contain `type`, millisecond
  `time`, and a stable `data` payload. Use `module.event` names. REST starts actions;
  WebSocket reports progress and final state. A failed `subscription.sync` includes
  `error` so the UI can show the cause.
- Use `internal/logging` for key actions, state transitions, sync and scheduler
  failures, with the existing `module.action` names. Never log connection secrets.
- For wire changes check the [WebUI services](../frontend/src/services/) and
  [desktop routes](../desktop/lib/management_routes.dart) against the Go contract.
  Verify both the success payload and the error the client receives.

## Subscriptions and nodes

- Preserve supported formats. Fetch with the saved user agent and sync timeout.
  Parse, apply enabled backend filters, then write. Zero parsed or remaining
  nodes is a failed sync that preserves the previous nodes. Validate Go regular
  expressions on filter writes; previews use the same backend pipeline.
- Replace subscription nodes by [stable UID](internal/nodeidentity/identity.go)
  and update usage, expiry, count and sync state. Preserve the short SHA-256
  hash of whitelisted connection fields. Names, tags, raw text, status,
  database IDs and timestamps must not affect it.
- Inherit `enabled`, `preferred`, `latency_ms`, `status` and overridden names by
  UID. Rename and emoji actions set `name_overridden=1`; later sync must preserve
  the custom name. Prefer disabling subscription nodes over deleting them.
- Manual imports use `manual://local`, append/update by UID and retain older
  manual nodes. `SyncAll()` skips this source. Apply the same parsers and enabled
  filters to manual import and preview as to subscription sync.
- Maintain jobs on create/update/delete via the [shared scheduler](internal/service/scheduler_timezone.go).
  Preserve six-field cron, daily and weekly scheduling and `ACKWRAP_TIMEZONE`.
  Creation and URL changes trigger asynchronous sync.
- Follow existing protocol selection for latency probes. Core probes require
  nodes in the active config; missing nodes fail without falling back to TCPing.
  TCP probes use `net.JoinHostPort` for IPv6 and prove only TCP reachability.
  Success stores latency and `available`; failure stores zero and `unavailable`.

## Routing and rule sources

- Node filters are separate from routing rules. Rule preview converts enabled
  manual rules and rule subscriptions to `route.rules` and `route.rule_set`.
- Cache rule subscriptions through `Paths.RulesDir`. The content endpoint serves
  cache first and fetches upstream when absent; upstream requests honor `use_proxy`.
  Infer auto format from URL suffix and convert Clash YAML `payload`/`rules`,
  classical lines, plain domains and CIDRs through the existing converter.
- Generated subscription and remote Geo rule sets read the same content service
  as the authenticated download endpoints, without HTTP inside Ackwrap. Preserve
  caching, refresh and legacy managed config support; third-party remote rule sets
  keep their own HTTP client and version-specific schema.
- Rule subscription creation and URL/format/proxy changes trigger async sync.
  Maintain manual and daily/weekly sync for rule subscriptions and Geo assets,
  including observable failures. Geo assets use `Paths.GeoDir`.
- Apply [platform limits](../AGENTS.md#platform-and-data-boundaries) to the
  runtime copy. Preserve the portable configuration, applied snapshot and
  original subscription cache. Removing a condition must not broaden a match.
- Keep Ackwrap's own process and enabled-node direct bypasses ahead of user
  rules, with the process lookup needed for TUN loop prevention. Match domains
  as `domain`, IPv4 as `/32` and IPv6 as `/128`; never log the addresses.
- Device source policies take precedence over node/process bypasses, including
  DNS and ICMP. While device policies are active, do not add node IPs to global
  TUN destination exclusions; ordinary sources use the pre-match bypass instead.

## Embedded core

- Keep drafts, the selected candidate and the applied revision distinct. Validate
  a temporary candidate with the linked library without starting listeners or
  TUN. Replace the file only on success. Saving alone must not apply a draft;
  recovery uses the applied snapshot.
- For [in-place reloads](internal/service/core_hot_reload.go), verify network
  ownership, DNS and protection before reuse. Fall back to a full reload when
  dependencies need initialization. Test failure rollback as well as success:
  running rules and the saved revision must agree, and errors must reach callers.
- For lifecycle or update changes, exercise startup, interruption and recovery
  with isolated resources. Prove traffic with data exchange; a timeout alone
  is not evidence of disconnection. Keep protection active until readiness.
- For `unknown outbound type`, compare the actual version, build tags,
  [patch series](../core/patches/series), upstream registration and Ackwrap's
  generator/tests. Verify with a synthetic config and matching official docs.
  Core protocol support and standalone node import support are distinct.
