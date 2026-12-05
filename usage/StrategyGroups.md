<p align="center">
  <strong>English</strong> &middot; <a href="./StrategyGroups.zh-CN.md">简体中文</a>
</p>

# 4. Node Groups & Proxy Strategies

Ackwrap separates **Node Groups** (organizing nodes into collections) from **Proxy Strategies** (defining how each `proxy` routing rule selects from those collections):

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

- **Node Groups** live under **Nodes → Node Groups (`#node-groups`)**.
- **Proxy Strategies** are bound **1:1** to custom `proxy` rules inside **Routing rules** (there is no separate Strategy Groups sidebar page).

---

## Node Groups (`#node-groups`)

![Ackwrap node groups view](../image/web-node-groups.png)

> Light theme preview: [Light theme screenshot](../image/web-node-groups-light.png)

### Built-in Group & Smart Quick Setup
- **`DIRECT`**: Read-only built-in group, always enabled.
- **Smart Quick Setup**: Automatically generates regional node groups (HK, JP, SG, US, DE, Auto Select, All Nodes) for initial deployment.

### Custom Node Group Fields

| Field | Purpose | Recommendation |
| --- | --- | --- |
| **Name** | Display label | e.g. `Japan Fast` |
| **Type** | `Selector (Manual)` or `URLTest (Auto)` | Use `URLTest` for automatic lowest-latency selection |
| **Tolerance (ms)** | Minimum latency improvement required before `URLTest` switches nodes | Keep default **`100` ms** to prevent frequent switching on minor fluctuations |
| **Fixed Manual Nodes** | Pin specific nodes manually | Leave empty if you want dynamic filters below to apply |
| **Protocol / Subscription Filters** | Restrict allowed protocols or sources (empty = all) | Isolate specific providers or protocols such as `hysteria2` |
| **Include / Exclude Regex** | Go regex against node names | e.g. Include `JP\|Tokyo\|Osaka\|Japan` |

> **Shared Speed-Test Parameters**  
> All `URLTest` groups use the single **Connectivity Test** URL (`http://www.gstatic.com/generate_204`) and interval (`300s`) configured under [Settings → General](Settings.md#1-general-general).

---

## Configuration Examples

### Example 1: Automatic "Japan Streaming" Node Group
1. Navigate to **Nodes → Node Groups → `+ Add Node Group`**.
2. Set Name to `Japan Auto`, Type to `URLTest (Auto)`, and Tolerance to `100`.
3. Leave Fixed Nodes empty and set **Include Regex** to `JP|Tokyo|Osaka|Japan`.
4. Save. Any future Japanese nodes synced from subscriptions are included automatically.

### Example 2: Rule-Bound Strategy with Region Switching and `DIRECT` Fallback
1. Under **Routing rules**, edit (or create) your `OpenAI` rule (`proxy`) and click **Edit Strategy**.
2. Set Switching Mode to `Selector`, Node Source to `Node Groups`, select `Japan` / `Singapore` / `US`, and check **Include `DIRECT`**.
3. Save, generate and save in [Config Generation](ConfigurationAndMonitoring.md), and click **Reload Configuration** on the Dashboard.

---

<p align="center">
  <a href="./SubscriptionsAndNodes.md">&larr; Prev: 3. Subscriptions &amp; Node List</a> &middot;
  <a href="./UsageGuide.md">Index</a> &middot;
  <a href="./RulesAndDns.md">Next: 5. Routing Rules &amp; DNS &rarr;</a>
</p>
