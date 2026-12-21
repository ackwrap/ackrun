# Ackwrap Desktop for Windows

The native Flutter panel and tray connect to an already running local Ackwrap backend. The Go service owns the configuration, database, and embedded sing-box. Installed desktop panels read the protected connection for the installing account. For a manual connection, the default address is `http://127.0.0.1:18080`. Set the address or management token under **Settings > Connection Settings**. The same entry is available after a connection failure.

The title bar follows Windows minimize, maximize or restore, and close order. Drag the empty area to move the window or double-click it to maximize. The application opens maximized with the taskbar available. Restoring from the tray preserves the window state. Closing hides the window when the tray is available. Exiting leaves the backend and core running.

## Features

- **AI Workbench (desktop build).** Add an OpenAI-compatible or Anthropic provider with a versioned API base, key and optional token prices. The local service encrypts stored provider keys. Start the loopback gateway, then copy its address and one-time access key from Clients into a matching client. Stopping revokes this key. Existing CLI settings and backups remain untouched. A running listener does not verify provider access.
  - Load the first model directory page on demand (up to 2 MiB or 2,000 IDs). Save up to 128 models per provider. Let clients choose a model, pin one, or group up to eight same-protocol targets in priority or round-robin order. The directory uses the first group member. Only upstream 429 and 503 responses trigger fallback before output begins. Switch targets live within one protocol. Stop before changing protocol or port.
  - Usage samples up to 256 KiB per JSON response or SSE event. Costs are estimates based on reported tokens and configured provider rates. History shows up to 200 recent inference summaries. New records trigger cleanup of records older than 30 days. The workbench stores neither prompts nor response bodies.

- **Control Panel.** View core state, subscription usage, operating modes, statistics, connections, and strategy groups. Start, stop, restart, reload, update checks, and Mixed authentication appear directly when space allows. Other core actions move into the overflow menu. Scheduled restarts have their own control. Saving Mixed authentication reads the settings back, and the password is hidden by default. Copy proxy addresses explicitly. Generate a default configuration without starting the core. Stop the core to change modes. Live group switching applies to selectors.
- **IP and connectivity.** While the panel is visible, the desktop performs HTTP checks and waits a minute after each round. Manual refresh is available. Leaving the page or hiding the window pauses automatic checks. IP.SB location and flag data must match the exit IP. A failed location lookup falls back to plain IP and sends no other probe results or management credentials. Click a row to copy the address. Connectivity checks report HTTP response and elapsed time.
- **Subscriptions.** Add, edit, sync, or delete subscriptions and configure schedules, User-Agent, and timeout. Local import accepts URI lists, Clash YAML, and sing-box JSON. Pasted text stays visible and editable while nodes are parsed automatically. Preview shows redacted names and protocols. Import reads back the local source and node count. Click the count to open the node list. Clearing the read-only local source requires confirmation and keeps its row.
- **Nodes and groups.** Filter nodes, view redacted details, batch rename, enable, disable, prefer, or delete with confirmation. Explicit share actions copy links directly to the clipboard. Route tracing and exit-IP probes are user-initiated backend calls. Geo lookup is off by default. Groups support details, manual selection of enabled nodes, quick setup, editing, and confirmed deletion. Global Direct is read-only. Group edits and live Selector switching are separate actions.
- **Routes and subscriptions.** Use the table or compact cards to filter, inspect, and edit direct and reject rules. Clear filters to reorder by drag handle or keyboard. Ad Blocking and the final strategy have fixed positions. Ordering changes save drafts. Rule subscriptions support editing, enabling, deletion, individual or bulk sync, source or Clash JSON previews, and creation of referencing rules. URLs are hidden by default.
- **Rule sharing and import.** Copy the share code directly to the clipboard. Import explicitly to merge by name, update matching rules and the final policy, and keep other rules. Readback reports added and updated counts. The import only contains rules and the final policy and leaves configuration application to the user.
- **Geo and mixed rules.** Search GeoSite categories and GeoIP regions, select a result, or enter a value and press Enter. Match values and `rule_set` preview update immediately. Mixed rules combine domains, CIDRs, process names, GeoIP, GeoSite, and rule sets. New proxy rules save their strategy in the same operation. Edits to existing proxy conditions preserve their strategy binding. Saved rules remain drafts.
- **Proxy strategies.** Edit non-system proxy rules to use manual selection or automatic testing with groups or selected nodes. A rule can receive its first binding here. Device rules require a single enabled proxy node. Saving reads back the strategy and binding without applying the configuration.
- **Geo databases.** Update individual databases or all of them, set download proxies and schedules, and query GeoIP or page through reverse GeoSite matches. Downloads and lookups are explicit backend actions.
- **DNS.** Manage global settings, mode, servers, Hosts, and rules. The tables scroll horizontally on wide windows and use cards on narrow windows. Edit server resolvers, both resolution strategies, outbound, and client subnet. Leaving an existing address blank preserves it and hidden options remain intact. Rules support the WebUI's ten match types and combinations. Custom logic, device source matches, and legacy FakeIP rules are read-only. Reorder servers by drag or keyboard and rules with move controls. Global settings and mode save independently. Open real-IP exceptions in the rule editor.
- **Configuration.** Generate a full configuration with a loopback Mixed listener, then expand, view, or copy redacted summaries. Save with an optional `.json` extension and confirm overwrites. In **Configuration Files and Modes**, select files and inspect or create backups. Confirm restoration of the server's latest backup to restore and select its original file. Saving and restoration leave application to **Reload Configuration**. Reload while stopped applies the selection for the next start.
- **Logs.** View core and application tabs with time, level, and message. New entries appear at the bottom. Scrolling up or selecting text pauses following. Polling backs up the live connection. Search by content or source. Confirm clearing the current source.
- **Settings.** Configure connectivity tests, GeoIP provider, NTP, and core settings. NTP saves explicitly. The backend applies saved connectivity settings and runs the probes. Network and firewall status follows the backend platform. Desktop local traffic protection defaults off and requires administrator confirmation and automatic-route TUN. Blocking persists across reload, restart, and abnormal exit, and manual core stop pauses it. Typical LAN addresses remain available, with ordinary DNS outside the tunnel and FakeIP excluded from exceptions. Traffic exclusions support five match types and save explicitly. Stop the core before changing interface exclusions. Experimental settings include the Clash API port, secret, and cache, with explicit save and readback. Check for Ackwrap updates, copy official release links, and configure the download proxy. When the connected OpenWrt backend supports installation, confirm the update and verify the new version after the backend restarts. The desktop application itself is not replaced.
- **Geo source and MCP.** Under **General > Core and Geo**, select SagerNet or Loyalsoldier. The backend downloads and checks the selected source and the desktop displays status and readback. MCP settings enable the service and generate or replace tokens after confirmation. New tokens are hidden by default and kept only on the current page. Templates use placeholders. Editing the copied address does not change the management connection.
- **Node entries.** Configure a fixed Mixed entry for an enabled node. Edit, disable, or delete with confirmation. A non-loopback listener requires authentication. Leaving the password blank on edit preserves it. Proxy links are fetched only on explicit copy.
- **SSH hosts.** Manage hosts, password or key credentials, and distinct SSH MCP settings. Hosts can connect directly or through a node entry. Address hiding, connection tests, host-key confirmation, encrypted sharing, and import are supported. **Shell** opens a quick terminal. **Workbench** opens a new maximized Windows window with SFTP and a terminal, using tabs at narrow widths. Both terminals show remote Linux metrics. SFTP supports browsing, transfer, creation, renaming, copying, deletion, and small UTF-8 edits. The terminal follows the theme and offers copy, paste, select all, and clear screen. Clearing preserves the current line and column. Shift+right-click opens the menu when the remote program captures the mouse. Deployment remains in the WebUI.
- **Mesh networking.** Under **Advanced Tools > Mesh Networking**, start, restart or stop AckTier on the connected backend. Inspect peers and topology, set hop-by-hop relay protocols, run diagnostics, and filter logs. Mesh settings and transport listeners save separately. Ackwrap controls the default route; the desktop mesh workbench offers only subnet routes and peer links. With [center delegation](../README.md#acktier-center-management), view devices and join requests, generate or revoke enrollment keys, and edit and validate ACL and member drafts. Export `policy.json` for the owner to sign, then open the resulting `authorization.json` to review, publish, and inspect the publication history. Windows adapter permissions and `wintun.dll` apply to the [backend process](../backend/EMBEDDED-CORE.md#acktier-on-openwrt-linux-windows-and-macos).

This preview connects to the backend for TUN and requires its configuration and privileges. Windows service installation, automatic system proxy, and elevation are outside the preview. Use the WebUI for device rules and MAC/IP/CIDR or direct-domain allowlists. Use LuCI for OpenWrt firewall management and repair. See the [backend network documentation](../backend/EMBEDDED-CORE.md) for WFP and PF protection.

The native layout follows the [WebUI](../frontend/) with components from [ackwrap_ui](../packages/ackwrap_ui/). Narrow windows reflow the dashboard and subscription form. Wide subscription lists scroll horizontally and narrow lists use cards. Existing subscription links and filter patterns remain hidden. Blank edits preserve saved values. Bundled Twemoji render flags, and rule icons can be selected, searched, or pasted. Transient notifications leave controls clickable. Form and connection errors stay in place.

The header theme menu offers the system appearance, light, dark and Liquid Glass. Liquid Glass follows the system brightness. The app remembers your choice locally. High contrast replaces the translucent navigation surfaces with solid colors.

The desktop follows the system language when possible and falls back to English. Choose **Settings > General > Display language** to use English or Simplified Chinese regardless of the system setting. The choice applies immediately to the desktop, tray, and open SSH Workbench windows without reconnecting. The desktop localizes labels for recognized statuses and built-in rules. Log contents, user-defined names, and backend data keep their original language.

## Development

Use Flutter 3.50.1, Dart 3.14.0, and the Visual Studio [Desktop development with C++ workload](https://docs.flutter.dev/platform-integration/windows/setup). Initialize the pinned `acktier` submodule before resolving desktop dependencies (see [Development](../DEVELOPMENT.md)). If a local backend is needed, start it from `backend/` with a data directory free of other Ackwrap processes.

```powershell
$env:ACKWRAP_LISTEN_ADDR = '127.0.0.1:18080'
$env:ACKWRAP_API_TOKEN = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
python scripts/embedded-core.py --desktop run ./cmd/server
```

In another terminal, run from `desktop/`.

```powershell
flutter pub get --enforce-lockfile
flutter run -d windows
```

Enter the management token under **Settings > Connection Settings**. Initial connection settings can also come from `ACKWRAP_DESKTOP_URL` and `ACKWRAP_API_TOKEN`. Keep tokens out of URLs, command-line arguments, and configuration files.

Desktop messages live in [`lib/l10n/`](lib/l10n/). To add a language, add `app_<locale>.arb` with the English template's message keys and placeholders, and set `languageName` to the language's own name. Run `flutter gen-l10n` to regenerate the typed Dart messages; the app gets its language choices from the generated locale list.

## Verification and Packaging

`lib/management_routes.dart` defines the Go `/api/v1` methods and paths. `AckwrapApi.callManagement` handles JSON and 204 responses. WebSocket, rule content, and SFTP streams use dedicated methods. Management route coverage and UI coverage are tracked separately. The standalone MCP protocols and temporary transfers are outside the desktop management interface.

- `test/management_routes_test.dart` checks registration and sends synthetic loopback requests.
- `test/acktier_workflow_test.dart` covers enrollment, peer paths, overview, diagnostics, settings, logs, backend switching, delegated policies and signed publication using synthetic loopback responses.
- `test/geo_sort_loopback_test.dart` covers Geo querying, pagination, schedules, WebSocket progress, polling, and sort failure recovery at 1440 and 420 pixels.
- `test/route_rule_form_workflow_test.dart` covers Geo search and mixed conditions, previews, save, and readback.
- `test/rule_sharing_workflow_test.dart` covers copying, cancellation, error handling, and successful importing. Tests intercept clipboard calls and omit share codes from evidence.
- `test/rule_strategy_workflow_test.dart` covers strategy editing, a single device node, initial binding, retry, and readback.

Run `node test/support/geo_rule_chrome.cjs <Chrome path> <Dart executable> <offline WebUI directory> <evidence directory>` from `desktop/` with Node.js 22+. Use `--mixed`, `--sharing`, or `--strategy` for the corresponding flow. Set `ACKWRAP_GEO_RULE_EVIDENCE`, `ACKWRAP_MIXED_RULE_EVIDENCE`, `ACKWRAP_RULE_SHARE_EVIDENCE`, or `ACKWRAP_RULE_STRATEGY_EVIDENCE` to an existing directory to export Flutter evidence.

```powershell
flutter analyze --no-pub
flutter test --no-pub
flutter build windows --release
```

The Windows x64 output is in `build/windows/x64/runner/Release/`. Distribute the EXE, `flutter_windows.dll`, the supplied DLLs, and the complete `data/` directory together.

For the optional live backend test, first run `python scripts/embedded-core.py --desktop build -o <test-directory>\ackwrap-backend.exe ./cmd/server` from `backend/`, then run from `desktop/`.

```powershell
$env:ACKWRAP_DESKTOP_TEST_BACKEND = 'C:\path\to\ackwrap-backend.exe'
flutter test --no-pub test/live_backend_test.dart
```

The test uses temporary data and synthetic loopback Mixed configuration. It covers management authentication, live traffic, lifecycle, configuration generation, save and restore, subscriptions, nodes, routes, DNS, and settings. The dashboard workflow test uses loopback fixtures for IP, connectivity, and update checks. Reserve TCP `9097` for an isolated test instance. Keep existing services running.
