# Roadmap

## Proxy Collections

Clash Meta and Mihomo's `proxy-providers` are a reference for loading named sets of nodes from external subscriptions, setting update intervals and health-check URLs, and referencing the sets from strategy groups. Ackwrap uses the product term **Proxy Collections** and maps collections to sing-box outbounds such as selector and URLTest.

### Responsibilities

- Subscriptions manage source URLs.
- Nodes show and manage parsed proxy entries.
- Proxy collections group subscription sources or individual nodes and specify how to use them. Give each collection a name, such as Hong Kong Nodes or Automatic Latency Group. Configure updates, health checks, and latency testing.

### Implementation Order

1. Complete subscription CRUD.
2. Implement subscription synchronization and node parsing.
3. Complete the node management page.
4. Add the proxy collections page.
5. Generate sing-box configurations from collections.
6. Add health checks, latency tests, and automatic selection.

Keep the first version focused on the relationship between subscriptions, nodes, and collections. Adapt sing-box selector and URLTest internally and keep provider-specific schemas out of the UI.
