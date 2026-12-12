# AckTier mesh networking

Ackwrap can run an AckTier node and, when configured, delegate management to an AckTier center. The embedded client is available in the web console and the desktop app under **Advanced tools > Mesh networking**. On OpenWrt, Ackwrap runs its own node; you do not need `luci-app-acktier` or `acktierd`.

## Join a network

Open **Mesh networking**, enter the control center URL, and choose one of these paths:

- Enter an enrollment code and start networking.
- Import the owner's public trust JSON, leave the code blank, and submit a join request. The center must support keyless requests.

After the owner approves the device, start networking again. Enrollment codes still work and may be combined with the owner's public trust JSON.

On desktop, use the paste button beside the enrollment code to fill in an invitation. Review the center address before submitting. You can supply either an owner trust file path on the connected backend or the public JSON selected or pasted on your computer. Settings do not store enrollment codes. Ackwrap keeps its identity under the data directory.

## Desktop workbench

**Peers** shows authorized devices. Open **Path settings** on a peer to select a relay, add another hop or choose a protocol per hop. **Automatic** restores automatic path selection. The reported path can lag behind the saved preference. Mesh relays apply to peer traffic only. Ackwrap owns the default route, so the desktop workbench has no exit-node controls or badges.

Use **Overview** to inspect the topology, transfer rates and recent events. **Diagnostics** offers Ping, NetCheck, MagicDNS and network refresh. In **Logs**, you can filter or pause the view. Clearing the view does not erase backend logs.

**Config** saves node preferences and transport listeners separately. Restart the node to apply listener changes. Deleting enrollment affects the connected backend, including any trusted signing keys and local policies on that backend. **Center management** uses the delegated workflow below.

Mesh networking resumes when Ackwrap restarts if it was running. **Stop networking** keeps it stopped across restarts.

## Center management

Enable API delegation for your controller in the AckTier center console. Set these environment variables on the machine running Ackwrap and restart it:

| Variable | Value |
|---|---|
| `ACKWRAP_ACKTIER_CENTER_URL` | URL of the AckTier management listener. Use HTTPS for a remote center. |
| `ACKWRAP_ACKTIER_CONTROLLER_DIR` | Directory containing `controller-signer.json` and `controller-trust.json` from `acktier owner controller-init`. |
| `ACKWRAP_ACKTIER_CENTER_TLS_CA` | Optional PEM CA file for a center that uses a private CA. |

Open **Mesh networking > Center management** to view devices and join requests and to manage enrollment codes after the center accepts the controller credentials. Update the AckTier center to the revision pinned by this repository for **ACL and Policies** and publication previews.

## Policy and signed publication

The policy page edits center drafts, adds verified join requests, and shows the center's validation and compiled rules.

1. Export `policy.json` from a valid draft.
2. Sign it on the owner's device.
3. Upload the resulting `authorization.json` under **Signed publication**.
4. Review the changes and publish.

The owner's signing key stays on the owner's device.

## Routing boundaries

The router keeps its own proxy routing under Ackwrap and cannot select an AckTier exit node for itself. Other members can use the router as an exit node when the AckTier center grants it a default route in the signed policy.

Joining does not advertise routes or publish the OpenWrt LAN. Ackwrap does not change firewall4 zones, forwarding, or NAT for mesh access; firewall4 still controls access to router services. The sing-box TUN automatically bypasses traffic entering or routed through `acktier`, including member routes from custom IPv4 and IPv6 address pools.

For OpenWrt-specific behavior, including device leak protection and network repair, see the [OpenWrt package notes](../openwrt/README.md).
