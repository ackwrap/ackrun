# Ackwrap User Guide

Use this guide to install, configure, operate, and maintain Ackwrap through its web interface.

## Documentation

### Install

- [Platform overview](../install/README.md) covers artifacts, ports, data directories, and requirements.
- [OpenWrt](../install/openwrt.md), [Windows](../install/windows.md), [Linux](../install/linux.md), and [macOS](../install/macos.md) cover installation, first access, service management, and uninstall.

### Use

- [Getting Started](GettingStarted.md) covers first access, permissions, and secure remote access.
- [Control Panel](ControlPanel.md) covers package updates, core controls, and operating modes.
- [Subscriptions and Nodes](SubscriptionsAndNodes.md) covers synchronization, manual imports, node filters, and latency tests.
- [Strategy Groups](StrategyGroups.md) covers node groups, strategy groups, and automatic selection based on latency tests.
- [Rules and DNS](RulesAndDns.md) covers routing rules, rule subscriptions, Geo databases, and DNS.
- [Configuration and Monitoring](ConfigurationAndMonitoring.md) covers configuration generation, runtime statistics, and logs.
- [Settings](Settings.md) covers connectivity testing, NTP, traffic exclusions, external dashboards, and updates.
- [Troubleshooting and Maintenance](TroubleshootingAndMaintenance.md) covers common issues, backups, upgrades, and security.

### Integrations

- [Application MCP](Mcp.md) covers the built-in application control endpoint.
- [SSH MCP](SshMcp.md) covers remote shell and file transfer tools.
- [AckTier mesh networking](AckTier.md) covers enrollment, center delegation, and signed policy publication.

## What Ackwrap Does

Ackwrap is a local management service with an embedded sing-box core. It runs on OpenWrt, Windows, Linux, and macOS and manages subscriptions, nodes, routing rules, DNS, and the running core from one interface.

- Install and update the web interface, backend, and embedded core together.
- Add multiple proxy subscriptions and synchronize them manually or on a schedule.
- View, filter, test, enable, or disable nodes.
- Import individual nodes or a batch of node definitions.
- Create node groups and proxy strategy groups.
- Manage manual routing rules, rule subscriptions, and Geo databases.
- Manage DNS servers and rules, and independently choose FakeIP or real-IP (redir-host) mode.
- Generate, validate, back up, and apply sing-box configurations.
- Start, stop, or restart the core and view live logs and runtime status.

Bring a subscription you own or are authorized to use, or import node URIs, Clash YAML, or sing-box JSON.

## Recommended Workflow

1. Follow [Getting Started](GettingStarted.md) to install Ackwrap and open the web interface.
2. Generate the default configuration in the [Control Panel](ControlPanel.md).
3. Add a subscription under [Subscriptions and Nodes](SubscriptionsAndNodes.md) and wait for synchronization.
4. Test nodes from the node list, disable unusable nodes, and mark preferred nodes as needed.
5. Configure traffic routing using [Strategy Groups](StrategyGroups.md) and [Rules and DNS](RulesAndDns.md).
6. Generate, validate, and save a full configuration under [Configuration and Monitoring](ConfigurationAndMonitoring.md).
7. Select **Reload Configuration** in the control panel, start the core, and check runtime statistics.

Rule and strategy edits are saved as drafts. To apply them, regenerate and save a candidate configuration, then select **Reload Configuration**.

## Terminology

| Term | Meaning |
| --- | --- |
| Subscription | A URL that returns multiple nodes, usually supplied by a provider. |
| Node | An individual proxy server. |
| Node group | A set of nodes selected by protocol, subscription, or keywords. |
| Strategy group | A proxy strategy for a class of traffic. It can let you select a node manually or pick a fast node automatically through testing. |
| Routing rule | A rule that proxies, directly connects, or blocks traffic based on a domain, IP address, or rule set. |
| DNS server | A server that resolves domain names to IP addresses. |
| Mixed mode | Offers an HTTP and SOCKS5 proxy port. Client applications must configure the proxy address. |
| TUN mode | Creates a virtual network interface to capture system or LAN traffic. |
| TUN + Mixed | Enables the TUN interface and the Mixed proxy port together. |
| Rule mode | Uses routing rules to choose an outbound for matching traffic. |
| Global mode | Sends traffic through the proxy by default. |
| Direct mode | Connects directly by default. |
