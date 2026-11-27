# Troubleshooting and Maintenance

## Common Problems

### The updater still offers to install sing-box

Embedded builds update the whole Ackwrap package. Check the installed Ackwrap version and reload the web interface to confirm that you are using the embedded build.

### No Configuration

Generate the default configuration in the control panel or generate and apply a full configuration in **Configuration Generator**.

### Subscription sync fails

Check whether the subscription URL is reachable, the User-Agent matches provider requirements, the timeout is adequate, the response contains nodes, at least one node passes filtering, and HTTPS works. Failed syncs preserve existing nodes. Correct the settings and retry.

### All nodes are unavailable

Check whether nodes are enabled, whether protocol authentication succeeds beyond TCP reachability, and whether UDP or QUIC nodes are in the applied configuration. Check core status, proxy mode, and configuration validation.

### Configuration validation fails

Read the validation error and **Logs > Ackwrap Application Logs**. Check recently added nodes, rules, DNS servers, or strategy groups. Temporarily disable recent additions and regenerate. If needed, select a previously validated configuration in the control panel and reload it. Validation runs on a temporary file and preserves the previous configuration on failure.

### TUN fails to start

Check root privileges or network capabilities, TUN support, routing and nftables permissions, and kernel-matched NFQUEUE modules on OpenWrt. Check for overlapping LAN, Docker, or VPN subnets and conflicting routes or firewall rules. Review capture and protection status under **Settings > Network and Firewall**. For browser-only testing, try Mixed mode with an HTTP or SOCKS5 proxy.

### The browser cannot connect in Mixed mode

Use the Ackwrap host address, usually `127.0.0.1` for a local connection, and the Mixed port shown in runtime statistics. Try SOCKS5 if HTTP fails. Generate and apply a configuration after changing the address or port.

### Runtime statistics are empty

Check the embedded core status and logs. For an external Clash dashboard, check its Clash API listener and secret.

### The page stays on Connecting

Reload the page and check WebSocket Upgrade support in the reverse proxy, API token authentication, and client network restrictions. After refresh, check the REST-backed status to see whether the operation completed. Some pages poll when WebSocket is unavailable.

### Chrome has connectivity problems with TUN

If Chrome fails to load pages or images while other browsers work, see the [FakeIP FAQ](qa/fakeip.md).

## Backup

Back up the data directory, especially `ackwrap.db`, `config/`, and the `.applied-core-config` snapshot. The `rules/` and `geo/` caches can be recreated by synchronization. On OpenWrt, the default data directory is `/etc/ackwrap`.

## Restore

Stop Ackwrap and its embedded core before restoring files to avoid concurrent writes. Start Ackwrap and validate the current configuration afterward.

## Upgrade

1. Back up the data directory.
2. Record the Ackwrap and core versions, inbound mode, and proxy mode.
3. Update the whole package from the control panel, LuCI, or `opkg`.
4. Check the management service and core status and review application logs for migration errors.

## Browser-Only Setup

1. Install Ackwrap and generate the default configuration.
2. Add and synchronize a subscription.
3. Test nodes and keep working nodes enabled.
4. Generate and save a configuration, then select **Reload Configuration**.
5. Select **Mixed** and **Rule** modes, then start the core.
6. Enter the Mixed address and port in the browser.

Verify Mixed mode before moving to TUN or TUN + Mixed. This helps isolate subscription, configuration, core, and system routing issues.

## Security

Keep subscription links, node connection details, API tokens, Clash secrets, and external dashboard URLs private. Restrict management and proxy ports to trusted networks. Prefer a VPN, SSH tunnel, or HTTPS for remote access. Back up configurations before changes and review prompts and logs before repeating a risky operation.
