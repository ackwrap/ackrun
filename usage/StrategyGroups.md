# Strategy Groups

**Node Groups** organize nodes by protocol, subscription, included keywords, and excluded keywords. Select **Details** to see matches. Dynamic membership updates as nodes change. **Smart Quick Setup** creates groups from selected subscriptions and protocols. Selecting all or none leaves the filter open to future additions.

**Strategy Groups** assign nodes to proxy rules. Use `selector` for manual switching or `urltest` to choose a fast node automatically. Direct and reject strategies are built in. For a proxy rule, select **Configure** and reference node groups, groups and their member nodes, or manually selected nodes.

URLTest uses the URLs and interval in **Settings > General > Connectivity Tests**. Keep at least one reachable HTTP or HTTPS test URL. Strategy order follows routing rule order. Reorder rules in **Rules**.

Subscriptions supply nodes, node groups filter them, strategy groups select among them, and routing rules determine which traffic uses the strategy. For example, group nodes whose names contain Japan and assign the group to a video rule using URLTest. Check the group's matches before saving.
