# Embedded sing-box Experiment: Registering the SSR Outbound

This standalone Go module tests whether Ackwrap can register `shadowsocksr` before creating an unmodified official sing-box v1.14.4 core and forward TCP and UDP with the existing configuration type. It is outside the default server build.

Run in this directory with Go 1.26.3+, Python 3, and Git.

```sh
python prepare.py
go test -mod=readonly -count=1 -v ./...
```

The preparation script extracts the SSR outbound and transport files from `core/patches/0004-shadowsocksr-outbound.patch`, then rewrites their imports. No submodule initialization is required. Keep the generated source local.

The control test checks that the official registry rejects SSR and that custom registration enables validation. A loopback Mixed/SOCKS5 inbound and synthetic `origin` / `plain` / `aes-128-cfb` peer verify TCP domains, UDP IPs, and UDP domains including `udp_connect`. The registration layer supplies a domain-aware packet interface because the original implementation returns `net.PacketConn`. The experiment uses loopback without TUN or DNS or firewall changes. Shared codec fixtures establish registration and forwarding behavior for the tested cases.
