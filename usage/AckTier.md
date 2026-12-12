# AckTier mesh networking

Ackwrap can run an AckTier node and, when configured, delegate management to an AckTier center. The embedded client is available in the web console and the desktop app under **Advanced tools > Mesh networking**. On OpenWrt, Ackwrap runs its own node; you do not need `luci-app-acktier` or `acktierd`.

## Join a network

Open **Mesh networking**, enter the control center URL, and choose one of these paths:

- Enter an enrollment code and start networking.
- Import the owner's public trust JSON, leave the code blank, and submit a join request. The center must support keyless requests.

After the owner approves the device, start networking again. Enrollment codes still work and may be combined with the owner's public trust JSON.

On desktop, use the paste button beside the enrollment code to fill in an invitation. Review the center address before submitting. You can supply either an owner trust file path on the connected backend or the public JSON selected or pasted on your computer. Settings do not store enrollment codes. Ackwrap keeps its identity under the data directory.

## Desktop workbench

The desktop **Mesh** workbench is in beta. It opens on **Overview**, with network statistics and transfer rates directly above the topology. Its six tabs are **Overview**, **Peers**, **Policy and ACL**, **Diagnostics**, **Config** and **Logs**.

**Peers** shows authorized devices. Open **Path settings** on a peer to select a relay, add another hop or choose a protocol per hop. **Automatic** restores automatic path selection. The reported path can lag behind the saved preference. Mesh relays apply to peer traffic only. Ackwrap owns the default route, so the desktop workbench has no exit-node controls or badges.

**Policy and ACL** opens the selected center draft. Use **Test connectivity** to simulate its rules or the **Quick rule wizard** to create common rules. Clear the rule filter to change rule order. Choose **Save ACL to draft** to send edits, or discard them to reload the center draft. The policy status refers to the current authorization. Changes take effect only after signed publication.

Without a draft, the rule list shows the current authorization read-only. If the matching source is unavailable, you see compiled rules. When a policy contains settings managed outside the desktop app, the raw editor is unavailable. ACL edits preserve the hidden settings, and the signing export still contains the full policy.

**Members and requests** includes the device list and join requests. Select advertised subnets explicitly when adding a request to the draft. Use **Enrollment keys**, **DNS and STUN** and **Raw JSON** for the other policy settings.

**Diagnostics** offers Ping, NetCheck, MagicDNS and network refresh. Open **Logs** to fetch recent events, filter them or pause updates. Clearing the view does not erase backend logs.

**Config** groups the center address, hostname, public trust and enrollment under **Control plane & identity**. When stopped, **Join network** opens the center enrollment dialog. Once authorized, you can copy the device public key. **TUN & routing** shows the connected backend's interface and addresses and lets you configure peer relay, UPnP and LAN discovery. Ackwrap manages the interface, MTU and routes.

Save node preferences and transport listeners separately. Use **Restart mesh** to apply listener changes. Deleting enrollment affects the connected backend, including any trusted signing keys and local policies on that backend.

Mesh networking resumes when Ackwrap restarts if it was running. **Stop networking** keeps it stopped across restarts.

## Decentralized P2P on desktop

In **Config**, scroll below the transport listeners to **Decentralized Mesh (Zero-Center)**. The center and P2P modes share a single adapter. Stop the current mesh before switching. No center URL or enrollment code is needed for P2P.

- Choose **Create network** and then **Generate invite** on the administrator device. By default, the administrator must approve new devices.
- On a second device, choose **Join via invite** and paste the invitation. Pending requests appear on the administrator's card. The joining device connects automatically after approval.
- Use **Export recovery** to save an encrypted administrator backup. Store it and the passphrase safely offline. **Restore from recovery** imports the encrypted JSON.

**Start saved P2P network** resumes the existing identity. Center enrollment and P2P identity are stored separately on the connected backend. Deleting one does not remove the other. Replacing or deleting the P2P identity can remove the only copy of the local administrator key.

## Center management

Enable API delegation for your controller in the AckTier center console. Set these environment variables on the machine running Ackwrap and restart it:

| Variable | Value |
|---|---|
| `ACKWRAP_ACKTIER_CENTER_URL` | URL of the AckTier management listener. Use HTTPS for a remote center. |
| `ACKWRAP_ACKTIER_CONTROLLER_DIR` | Directory containing `controller-signer.json` and `controller-trust.json` from `acktier owner controller-init`. |
| `ACKWRAP_ACKTIER_CENTER_TLS_CA` | Optional PEM CA file for a center that uses a private CA. |

Once the center accepts the controller credentials, open **Mesh networking > Policy and ACL** on desktop or **Center management** in the web console. Update the AckTier center to the revision pinned by this repository for draft editing and publication previews.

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
