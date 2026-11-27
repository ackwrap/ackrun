# Subscriptions and Nodes

## Subscriptions

Select **+** and enter a name, subscription URL, User-Agent, sync schedule, sync time, and timeout. Use the provider's recommended User-Agent or start with the default. Scheduling supports Off, Daily, Weekly, and Monthly.

Ackwrap accepts sing-box JSON, Clash YAML, Base64 URI lists, and plain URI lists. Saving normally triggers an initial sync. Refresh a subscription from its row or select **Sync All Subscriptions**. Select the node count to open its node list.

Sync status and errors appear in the subscription row. Ackwrap replaces a subscription's nodes only after parsing succeeds and at least one node remains after filtering.

### Manual Import

Under **Local Subscription Import**, paste a URI list, Base64 URI list, Clash YAML, or sing-box JSON. Select **Preview Nodes**, inspect names, counts, and JSON or YAML details, then select **Import Nodes**. Ackwrap adds or updates nodes in the local source by stable UID. Keep node URIs and their credentials private.

### Node Filters

Backend filters apply during synchronization and manual imports. Match all fields, node name, protocol, server address, raw content, or parsed JSON. An enabled regular expression excludes matching nodes. For example, use `expired` in the node name field to exclude names containing that word. To include a region, use a node list filter or a group with an inclusion keyword. Test new patterns on one subscription. If all nodes are excluded, the sync fails and preserves the previous nodes.

## Nodes

Filter by protocol, subscription, status, enabled state, or preference. Search by name, address, or UID. Counts come from backend statistics, and changing filters reloads the list.

Enabled nodes participate in configuration generation. Disabled nodes stay in the database. Preferred status is a management and filtering label. Prefer disabling nodes you plan to exclude across syncs. Sync can reintroduce a deleted node, while disabled status follows the stable UID.

### Latency Tests

Select a node's latency or select multiple nodes and use **Test Nodes**. TCP tests measure connection time. UDP and QUIC protocols such as Hysteria, Hysteria2, TUIC, and WireGuard use loaded sing-box outbounds. If an outbound is missing, generate and apply a configuration, start the core, and try again. Latency measures reachability and provides limited evidence about authentication, TLS, Reality, or download throughput.

### Batch Actions

Add flags inferred from node names, rename nodes using prefixes, suffixes, replacements, or one name per line, change preferred status, enable or disable nodes, or delete selected nodes. Confirm that deleted nodes are no longer needed. Custom names and flags survive subscription sync.

### Route Trace and Exit IP

**Route Trace** shows the network hops from the Ackwrap host to the node server. **Exit IP** contacts a probe service through the selected node and shows the node address and observed exit address. The backend can probe a disabled node with the main core stopped by opening and closing a temporary outbound. NAT, relays, and anycast can cause the two addresses to differ.
