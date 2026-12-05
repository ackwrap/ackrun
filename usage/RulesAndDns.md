# Rules and DNS

## Routing Rules

Use **Custom Rules** to match exact domains, suffixes, keywords, IP addresses or CIDRs, GeoIP or GeoSite categories, or subscribed rule sets. Choose `proxy`, `direct`, or `block`. Rules match from top to bottom. Place specific matches first. Moving a rule saves its order immediately. Built-in Ad Blocking and Global Direct have protected positions.

Use **View** for read-only details and **Preview** to inspect the generated `route.rules` and `route.rule_set` JSON. For a proxy rule, configure the nodes or node groups in its associated strategy.

## Rule Subscriptions

Supported formats include sing-box binary rule sets, sing-box source JSON, and Clash Rule Provider YAML. Add complete Clash node subscriptions under **Subscriptions**.

Enter a name, URL, unique tag such as `geosite-cn`, format, download method, and sync schedule. Choose `auto` when unsure of the format. Downloads can connect directly or through a proxy. You can also create a referencing route rule and select its outbound.

Use **Manage** to edit, sync, preview, enable, disable, or delete a subscription. Check its row for sync errors, including unreachable URLs, invalid formats, and duplicate tags.

## Geo Databases

Sync the GeoIP and GeoSite databases individually or select **Sync All**. Verify synchronization before using Geo rules. For download failures, check **Settings > Check for Updates**, the resource URL, and its proxy settings.

## DNS

Manage global settings, DNS mode, servers, static Hosts mappings, and rules. Add a built-in server from providers such as Alibaba, Tencent, Cloudflare, Google, or Quad9, or enter one manually. Keep reachable servers enabled and select an enabled default server. Reorder servers with the up and down controls. **Detour** selects direct access, a proxy, or a specific strategy for DNS queries.

Global settings include DNS management, the default server, IPv4 or IPv6 preference, cache size, and cache or expiration controls. Start with the defaults.

DNS rules match from top to bottom. Select a condition such as a domain suffix, enter one match value per line, and choose an enabled server. Set **Disable Cache** and **Rewrite TTL** as needed. DNS rules control resolution. Routing rules select the outbound for application traffic.

### FakeIP and Real IP

DNS mode is independent of the inbound mode.

- **FakeIP** returns virtual addresses for A and AAAA queries that miss device DNS, Hosts, and explicit DNS rules.
- **Real IP (redir-host)** returns real addresses and enables `reverse_mapping`. Ackwrap uses reverse mappings and connection sniffing to match domain rules.

Both modes preserve explicit DNS rules, fixed device outbounds, and the proxy DNS final server. Real IP can still use a proxy. Inbound changes and upgrades preserve the effective DNS mode. Save the mode, generate and validate a configuration, then apply it.

In redir-host mode, client-side DNS, missing mappings, shared IP addresses, or unavailable sniffing can prevent domain matches. Core bypass rules run before regular sniffing. Verify CN and GeoIP bypasses and the fallback strategy.

Switching to redir-host stops new FakeIP allocations across all inbounds. Persisted mappings and compatible transport continue to handle cached FakeIP addresses. TUN retains address pool protection. If old mappings are missing, flush the client DNS cache. Keep the pool and existing mappings during the transition.

Set the FakeIP pool under **DNS Mode** and TUN interface addresses under **Configuration Generator**. Generate a new configuration and check validation after changing rules or DNS.
