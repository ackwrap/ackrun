# sing-box 内嵌实验：注册 SSR 出站

验证一件事：使用**未修改的官方 sing-box v1.14.4**，Ackwrap 能否在构造核心之前注册自己的 `shadowsocksr`，并用原配置类型完成真实 TCP/UDP 转发。此目录是独立 Go module，不进入 `backend/cmd/server` 或默认构建。

在本目录运行（需要 Go 1.26.3+、Python 3 和 Git）：

```sh
python prepare.py
go test -mod=readonly -count=1 -v ./...
```

`prepare.py` 默认读取父仓库 gitlink 对应的 `sing-box-wrap/patches/0004-shadowsocksr-outbound.patch`。如果是在未初始化子模块的独立 worktree 中，可传 `--patch <同一版本的补丁路径>`。脚本只抽取 SSR 出站和 transport 新文件、改写它们的 import 路径；不会应用官方注册表的改动、修改核心或生成核心工作树。生成源码不跟踪，不要提交或当作独立运行发行包。

对照测试确认官方注册表会拒绝 SSR，覆盖注册后会正确验证配置。转发测试使用 loopback 上的 Mixed/SOCKS5 和合成 SSR peer（`origin` / `plain` / `aes-128-cfb`），验证 TCP 域名、UDP IP 和 UDP 域名（含 `udp_connect`）的往返，检查目标与载荷传递。原 SSR 实现只返回 `net.PacketConn`；实验注册层补上保留域名的包接口，避免通用适配将域名丢给只支持 IP 的 `net.UDPAddr`。测试不访问外网、不启动 TUN、不改 DNS 或防火墙；复用同一编解码器的 peer 不证明与第三方服务或全部 SSR 模式兼容。

本实验只验证协议注册可从核心补丁中拆开，不替换 Ackwrap 的生产核心，也不覆盖其他四个补丁。
