# Control Panel

The control panel is the Ackwrap home page. It shows core status, runtime statistics, and connection details.

## Runtime Status

| Status | Meaning |
| --- | --- |
| No Configuration | Generate a default configuration to get started. |
| Stopped | The embedded core is stopped. The Ackwrap management service remains available. |
| Running | The embedded sing-box instance is running. |
| Error | A core operation failed. Check the error message and logs. |

## Check for Ackwrap Updates

Select **Check for Ackwrap Updates** to check for a new package. The same OpenWrt IPK updates the web interface, backend, and embedded sing-box. The version next to runtime status identifies the embedded sing-box core. The updater displays the Ackwrap package version separately.

An update briefly restarts the management service and attempts to restore a previously running core. See [Check for Updates](Settings.md#check-for-updates) for download acceleration and backup guidance.

When testing an unreleased embedded build, verify that an update also embeds sing-box before installing it. An older package with an external core can still appear as a newer release.

## Core Controls

- **Start Core** starts sing-box with the applied configuration.
- **Stop Core** stops sing-box.
- **Restart Core** stops and starts sing-box.
- **Reload Configuration** applies the selected configuration and rebuilds the in-process core while keeping Ackwrap running. When the core is stopped, the configuration takes effect on the next start.

Ackwrap validates the configuration before starting the core. Invalid configurations are rejected and the previous valid configuration is preserved.

Select a configuration file in the core controls, then use **Reload Configuration** to apply it. Starting, stopping, and scheduled restarts use the applied configuration. Rule drafts require generation and explicit reload.

## Operating Modes

- **TUN** captures traffic through a virtual interface for transparent proxying.
- **Mixed** exposes a local Mixed proxy port. Configure the browser or application to use it.
- **TUN + Mixed** enables both methods.

Stop the core before changing the operating mode. On OpenWrt, TUN attempts to capture traffic from the router and LAN clients. Mixed applies to applications configured to use its proxy port.

## Proxy Modes

- **Rule** uses routing rules to choose proxy, direct, or block. Use it as the default for everyday operation.
- **Global** sends traffic to the proxy strategy by default.
- **Direct** connects directly by default. Use it for troubleshooting or a temporary proxy bypass.

Stop the core before changing the proxy mode. Ackwrap generates and applies the configuration after a successful change.

## Troubleshooting

If startup or forwarding fails, check the [logs](ConfigurationAndMonitoring.md#logs). On OpenWrt, view capture and protection status under **Settings > Network and Firewall**. See [Network and Service Management](../openwrt/README.md#network-and-service-management) for network repair.

## Scheduled Core Restarts

In the core controls, choose Off, Daily, or Weekly. Scheduled restarts apply to a running core.

If subscription synchronization overlaps with a scheduled restart, Ackwrap coordinates the tasks so configuration generation uses the latest node state.

## Recommended Sequence

1. Install the Ackwrap IPK.
2. Generate the default configuration.
3. Add and synchronize subscriptions.
4. Generate and save the complete configuration, then select **Reload Configuration**.
5. Select operating and proxy modes.
6. Start the core.
