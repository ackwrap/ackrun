# Settings

The Settings page includes General, Traffic Exclusions, Experimental Features, and Check for Updates.

## General

General settings cover connectivity test URLs, the URLTest interval for node and strategy groups, the GeoIP provider, and NTP synchronization.

### Connectivity Tests

Add, edit, or disable HTTP and HTTPS test URLs and set the global interval. These settings apply to automatic URLTest, background health checks, and strategy group tests on the control panel. Keep at least one stable, reachable HTTP or HTTPS URL.

### GeoIP Provider

The GeoIP provider supplies location information for exit IP lookups and route traces. Ackwrap includes a default provider.

To configure a custom provider, enter an HTTPS URL and map its JSON fields. The backend connects directly to the provider. Use a trusted endpoint and keep any credentials embedded in its URL private.

### NTP Synchronization

NTP keeps the internal sing-box clock accurate. Enable it for Reality, VLESS-XTLS, and TLS certificate validation.

Changes take effect the next time you generate a configuration. Common settings include the NTP server, port, synchronization interval, and outbound strategy.

## Traffic Exclusions

Use traffic exclusions to connect directly for selected processes, network interfaces, source or destination addresses, and domain suffixes.

- Process name.
- Network interface.
- Destination IP address or CIDR.
- Source IP address or CIDR.
- Domain suffix.

Common uses include excluding local subnets, a virtual interface, or a networking tool such as EasyTier. Select **Save Traffic Exclusions** to update the configuration.

Keep exclusions as narrow as possible. A broad subnet can bypass proxying or DNS rules for unintended traffic.

## Experimental Features

Experimental features include the Clash API, external dashboards, and cache files.

### Clash API and External Dashboards

To use a dashboard such as MetaCubeXD, Yacd-meta, or Zashboard:

1. Select the dashboard from the dropdown.
2. If needed, select **Install Dashboard**.
3. Set the Clash API port and secret. Use **Generate Random Secret** to create a secret.
4. Save the settings and wait for the configuration to apply.
5. Select **Open Dashboard**.

Treat the dashboard URL as a credential because it can include connection settings and the API secret. Keep it out of public chats, screenshots, and support tickets.

### Cache Files

Cache files preserve FakeIP mappings and the complete DNS cache across restarts. The default setting keeps caching enabled.

## Check for Updates

Check the Ackwrap package version, configure download acceleration, and install updates. The web interface, backend, and embedded sing-box are updated together.

Before updating:

- Back up the Ackwrap data directory, including the database, configurations, and applied configuration snapshot.
- Wait for important synchronization tasks to finish.
- Note the current operating mode. The management service restarts briefly and attempts to restore a previously running core.

Download options include direct access, GitHub acceleration, and a custom mirror. Use a trusted, reachable mirror if you configure one.
