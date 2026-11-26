# AckTier 与 sing-box 共用虚拟网卡实验

原型把一张设备的收包队列交给 sing-box 读取。目标为 AckTier 组网地址且源地址与本节点
组网地址匹配的报文送入 `client.TUNCustom`。目标为组网地址但源地址不匹配的报文丢弃。
其余报文走 sing-box TUN 入站。两边的回包都写回原设备。
AckTier 关闭自己的逻辑接口后，sing-box 还可以继续使用设备。

从仓库根目录运行以下命令。

```sh
git submodule update --init -- sing-box acktier
cd backend/experiments/acktier-shared-tun
go test -mod=readonly -tags with_gvisor -v ./...
```

测试启动真实的 sing-box TUN 入站和两个 AckTier SDK 节点。控制服务、节点传输
和 UDP 回显均使用本机回环地址。测试验证普通 UDP 经 sing-box 转发，组网 IPv4
和 IPv6 可双向收发，包括对端主动发包。内存设备模拟单个 Wintun 会话及收包
缓冲区的释放。

实验独立于默认后端构建。当前阶段聚焦组网地址的数据路径，Windows 网卡地址、路由
和 DNS 的配置、授权子网更新以及核心重载期间的会话连续性有待实机接入验证。
