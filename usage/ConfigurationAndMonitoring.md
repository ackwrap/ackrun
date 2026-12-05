# Configuration and Monitoring

## Configuration Generation

The configuration generator assembles a complete sing-box configuration from the following settings and records.

- Operating mode and proxy mode.
- Subscriptions and enabled nodes.
- Node groups and strategy groups.
- Routing rules and rule subscriptions.
- DNS and Geo configuration.
- NTP and experimental settings.

### Generate a Configuration

1. Open **Configuration Generator**.
2. Review **Generation Parameters**. For a typical setup, verify the Mixed port and the addresses used by the operating mode.
3. Select **Generate Full Configuration**.
4. Wait for **Validation Passed**.
5. Expand the **Inbounds**, **Outbounds and Strategy Groups**, **Routing Rules**, and **DNS** sections to check their counts and contents.

The generator writes a temporary configuration for the embedded sing-box to validate. A validation failure preserves the existing configuration.

### Common Generation Parameters

- **Default Outbound** usually uses `proxy` for the configured strategy. Select `direct` temporarily when troubleshooting.
- **Log Level** can stay at `info` for normal use.
- **Mixed Listen Address** uses `127.0.0.1` for local use. Bind to a LAN address only when another device needs access, and secure access with API authentication and the firewall.
- **Mixed Listen Port** must be free on the host.
- **TUN IPv4/IPv6 Addresses** use CIDR notation. Choose ranges that do not overlap with the LAN, Docker, or other VPNs.

### Apply a Configuration

1. Confirm that the generated result shows **Validation Passed**.
2. Select **Save Generated Configuration**.
3. Enter a filename such as `home.json`.
4. Select **Save**, then open the control panel and select **Reload Configuration**.

Ackwrap appends `.json` when needed. Saving selects the candidate configuration. Reloading applies it. If the core is stopped, the applied configuration takes effect on its next start.

The page shows each file's validation status, whether it is in use, its size, its last update, and its backup retention in days.

## Runtime Statistics

While the embedded core is running, the control panel displays:

- Live upload and download rates.
- Total traffic.
- Active connections and memory used by the Ackwrap Go process.
- The currently selected node and latency for each strategy group.
- Source, destination, rule, and proxy chain for each active connection.

Test latency for a node or its entire strategy group. The tests use the URLs under **Settings > General > Connectivity Tests**.

Built-in statistics come from the current core instance. For a connection issue with an external Clash dashboard, check the Clash API port and secret under **Settings > Experimental Features**.

## Logs

The Logs page has two tabs.

- **sing-box Core Logs** covers inbounds, outbounds, routing, and DNS from the embedded core. Filter by severity, with separate `warn` and `error` levels.
- **Ackwrap Application Logs** covers configuration, subscription synchronization, scheduled tasks, and core start and stop operations. Filter by `info` or `error`.

View or refresh each log independently. The page follows new entries by default. Scroll up or use the follow control to pause automatic scrolling.

Each tab keeps up to the latest 1,000 lines. Clearing a tab only removes its displayed log entries.

1. Read the error shown in the interface.
2. Check application logs for management failures and core logs for connection, routing, or DNS problems.
3. Share only relevant, redacted lines when reporting an issue. Keep complete logs and configurations private.

## Verify the Configuration

1. Confirm that generation reports **Validation Passed**.
2. Check that there is at least one outbound and that the expected nodes or strategy groups are present.
3. Confirm that the routing rule and DNS counts match your settings.
4. After applying the configuration, confirm that the control panel shows it as loaded or configured.
5. Start the core and check the logs for recurring errors.
6. Verify that the control panel shows connections and runtime statistics.
