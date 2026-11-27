# FakeIP FAQ

## Why does Chrome fail to load pages in TUN mode?

If Chrome fails to load pages or images after an update while another browser such as Edge still works, open the following flag, set it to **Disabled**, and restart Chrome.

```
chrome://flags/#local-network-access-check
```

## Why are Docker services on the OpenWrt router unable to use the proxy?

Under **Settings > Other Settings**, enable OpenWrt dnsmasq DNS takeover. It is enabled by default and applies on OpenWrt in TUN or TUN + Mixed mode.
