<p align="center">
  <strong>English</strong> &middot; <a href="./StrategyGroups.zh-CN.md">简体中文</a>
</p>

# 4. Node Groups & Proxy Strategies

Understand the clean 4-layer relationship between nodes, groups, rule strategies, and the Dashboard workbench:

```mermaid
flowchart LR
    N["Enabled Nodes Pool"] --> G1["Node Group: Japan"]
    N --> G2["Node Group: Hong Kong"]
    N --> G3["Built-in: DIRECT"]
    G1 --> S1["Rule 'YouTube' Strategy<br/>(Auto URLTest)"]
    G1 --> S2["Rule 'OpenAI' Strategy<br/>(Manual Selector)"]
    G2 --> S2
    G3 --> S2
    S1 --> W["Switch & Speed-Test in Dashboard Workbench"]
    S2 --> W
```

- **Node Groups** (`Nodes → Node Groups`) organize nodes into reusable buckets.
- **Proxy Strategies** are bound **1:1** to custom `proxy` rules inside **Routing rules** (there is no separate Strategy Groups sidebar page).

---

## Node Groups (`#node-groups`)

![Ackwrap node groups view](../image/web-node-groups.png)

> Light theme preview: [Light theme screenshot](../image/web-node-groups-light.png)

### Built-in Group & Smart Quick Setup
- **`DIRECT`**: Read-only built-in group, always enabled.
- **Smart Quick Setup**: Click **Smart Quick Setup** to automatically generate regional node groups (HK, JP, SG, US, DE, Auto Select, All Nodes)—best starting point for beginners.

### Custom Node Group Fields

| Field | Purpose | Recommendation |
| --- | --- | --- |
| **Name** | Display label | e.g. `Japan Fast` |
| **Type** | `Selector (Manual)` or `URLTest (Auto)` | Use `URLTest` for hands-off speed selection |
| **Tolerance (ms)** | Minimum latency gain required before `URLTest` switches nodes | Keep default **`100` ms** to avoid jittery switching |
| **Fixed Manual Nodes** | Pin specific nodes manually | Leave empty if you want dynamic filters below to apply |
| **Protocol / Subscription Filters** | Restrict allowed protocols or sources (empty = all) | Isolate specific providers or protocols like `hysteria2` |
| **Include / Exclude Regex** | Go regex against node names | e.g. Include `JP\|Tokyo\|Osaka\|Japan` |

> **Where are the test URL and interval configured?**  
> All `URLTest` groups share the single **Connectivity Test** URL (`http://www.gstatic.com/generate_204`) and interval (`300s`) under [Settings → General](Settings.md#1-general-general).

---

## Two Practical Recipes

### Recipe 1: Auto-Fastest "Japan Streaming" Node Group
1. Go to **Nodes → Node Groups → `+ Add Node Group`**.
2. Set Name `Japan Auto`, Type `URLTest (Auto)`, Tolerance `100`.
3. Leave Fixed Nodes empty and set **Include Regex** to `JP|Tokyo|Osaka|Japan`.
4. Save—any future Japanese nodes synced from subscriptions join automatically.

### Recipe 2: Rule-Bound Strategy with Region Switching + Optional `DIRECT`
1. Under **Routing rules**, edit (or create) your `OpenAI` rule (`proxy`) and click **Edit Strategy**.
2. Set Switching Mode to `Selector`, Node Source to `Node Groups`, check `Japan` / `Singapore` / `US`, and check **Include `DIRECT`**.
3. Save, then generate & save in [Config Generation](ConfigurationAndMonitoring.md) and click **Reload Configuration** on the Dashboard.

---

<p align="center">
  <a href="./SubscriptionsAndNodes.md">&larr; Prev: 3. Subscriptions &amp; Node List</a> &middot;
  <a href="./UsageGuide.md">Index</a> &middot;
  <a href="./RulesAndDns.md">Next: 5. Routing Rules &amp; DNS &rarr;</a>
</p>
