<p align="center">
  <a href="./GettingStarted.md">English</a> &middot; <strong>简体中文</strong>
</p>

# 1. 安装、首次打开与 5 分钟快速上手

> **不需要自己去单独下载 `sing-box`**：Ackwrap 的四平台安装包均已把 **Go 管理后端 + Vue/Flutter 界面 + 定制版 `sing-box` 核心** 打包在一起（OpenWrt 版还内置静态编译 Cronet 以支持 NaiveProxy）。

---

## 一、四平台默认端口与文件位置速查

| 平台 | 安装包类型 | 后台如何运行 | 默认控制台地址 | 配置文件与数据库存放目录 | 详细安装指南 |
| --- | --- | --- | --- | --- | --- |
| **OpenWrt** | `ackwrap_<版本>-1_<架构>.ipk` | `procd` 系统服务 | `http://<路由器IP>:8080/`（可在 UCI 改端口） | `/etc/ackwrap` | [OpenWrt 安装](../install/openwrt.md) |
| **Windows** | `ackwrap_<版本>_windows_amd64.exe` | Windows 服务 `Ackwrap` | `http://127.0.0.1:18080/`（仅限本机访问） | `%SystemRoot%\System32\config\systemprofile\Ackwrap` | [Windows 安装](../install/windows.md) |
| **Linux** | `ackwrap_<版本>_linux_amd64.deb` / `.rpm` | `systemd` 服务 `ackwrap` | `http://127.0.0.1:18080/`（仅限本机访问） | `/var/lib/ackwrap` | [Linux 安装](../install/linux.md) |
| **macOS** | `ackwrap_<版本>_macos_<架构>.pkg` | `launchd` 系统守护进程 | `http://127.0.0.1:18080/`（仅限本机访问） | `/Library/Application Support/Ackwrap` | [macOS 安装](../install/macos.md) |

> 常见架构选择提示：OpenWrt 软路由 / x86 小主机选 `x86_64`，ARM64 硬路由（如树莓派、NanoPi 等）选 `aarch64_generic`。完整架构、日志和卸载方法见 [平台总览](../install/README.md)。

---

## 二、首次打开与登录认证（分平台手把手）

### 1. OpenWrt 路由器怎么打开

1. 用 `opkg install` 或系统软件包页面装好 `.ipk` 后，登录路由器管理后台（LuCI）。
2. 在顶部菜单进入 **服务（Services）→ Ackwrap**。
3. **⚠️ 新手必看 LuCI 两个按钮的区别**：
   - 点 **保存（Save）**：只是把网页上的输入暂存，**不会生效**；
   - 点 **保存并应用（Save & Apply）**：才会真正写入配置并拉起 Ackwrap 后台服务。
4. 服务启动后，直接点击页面上的 **打开 Web 界面（Open Web Interface）** 按钮。LuCI 会自动把保存在路由器 UCI（`ackwrap.main.api_token`）里的密钥安全地送入浏览器 Cookie 会话，既不用你自己记密码，也不会把密钥暴露在地址栏 URL 里。

### 2. Windows / Linux / macOS 桌面端怎么打开

1. 安装完桌面安装包后，Ackwrap 的后台服务会自动在后台启动，并随机生成一个 64 位的管理密钥（存在服务数据目录的 `management-token` 里）。
2. 从开始菜单 / 应用程序列表打开 **Ackwrap** 桌面软件（会自动尝试连接本机 `http://127.0.0.1:18080`）。
3. 如果界面提示需要认证 Token，按你的电脑系统用管理员/root 权限跑下面对应命令即可把 Token 打印出来：
   - **Windows（右键开始菜单 → 终端管理员 / 管理员 PowerShell）**：
     ```powershell
     & "C:\Program Files\Ackwrap\ackwrap.exe" service-token
     ```
   - **Linux 终端**：
     ```sh
     sudo /usr/bin/ackwrap service-token
     ```
   - **macOS 终端**：
     ```sh
     sudo "/Library/Ackwrap/ackwrap" service-token
     ```
4. 复制命令行输出的 64 位字符串，粘贴到桌面端 **设置 → 连接设置** 里保存即可连上（该 Token 仅保存在当前窗口内存中，不落盘到桌面端明文配置）。
5. **⚠️ 桌面端关窗口 ≠ 关代理**：点击桌面端窗口右上角关闭按钮只会缩小到系统托盘（Windows/Linux）或让后台系统服务继续运行，**你的代理依然在工作**！真正想暂停代理，请在软件的 **控制面板** 点停止核心（或在系统托盘菜单点停止核心）。

### 3. 命令行裸跑与安全监听（进阶）

如果你不装系统服务、自己在终端里直接执行 `ackwrap` 二进制：
- 默认会监听 `0.0.0.0:8080`。
- 出于安全防暴露机制，只要你设置的 `ACKWRAP_LISTEN_ADDR` 不是本机回环地址（`127.0.0.1` 或 `localhost`），**必须同时设置环境变量 `ACKWRAP_API_TOKEN`**，否则程序会直接拒绝启动。
- 仅在自己电脑调试使用时，推荐执行：`ACKWRAP_LISTEN_ADDR=127.0.0.1:8080 ./ackwrap`。

---

## 三、5 分钟新手快速上手清单（跟着这 7 步走，稳稳通网）

第一次装好打开控制台，按下面顺序操作一遍即可完成从 0 到通网的全流程：

1. **第 1 步 · 生成内置默认模板**：  
   打开左侧 **控制面板**，如果看到顶部横幅提示当前还没有配置文件，点击 **生成默认配置**。  
   *作用*：系统会自动帮你预置好一套常用国内外分流规则（广告拦截、Apple、Google、GitHub、内网直连等）和默认 DNS，不用自己从零写规则。
2. **第 2 步 · 导入你的节点**：  
   点击左侧 **订阅管理**：
   - 有机场订阅链接：点右上角 **`+`**，填名字和 `https://...` 地址保存；
   - 只有单条分享链接（如 `vless://`、`hy2://`、`ss://`）或一段 Clash/sing-box 配置：点 **本地订阅导入** 粘贴进去，等右侧识别出节点后点 **导入节点**。
3. **第 3 步 · 确认节点同步到位**：  
   在 **订阅管理** 列表看到状态变成绿色 `已更新` 且节点数 `> 0`（点一下节点数字可以直接跳过去查看节点）。
4. **第 4 步 · 筛选测速并按地区分组**：  
   进入 **节点管理**：
   - 先点 **节点测速**，把明显超时连不上的坏节点点 **启用** 关掉；
   - 再切换到顶部的 **节点分组** 标签页，点一下 **智能快速配置**，一键自动建好香港、日本、新加坡、美国等地区组。
5. **第 5 步 · 绑定默认走哪个地区/节点**：  
   进入 **规则管理**，往下拉找到最后一条 **`最终策略`**（系统默认），点击 **编辑** 确认动作是 `策略 proxy`（如果希望未命中规则的流量默认直连就选 `direct`）；把上面你要代理的规则（如 YouTube、OpenAI）点 **编辑策略** 绑到刚才建好的节点分组。
6. **第 6 步 · 生成、校验并保存配置文件**：  
   进入 **配置生成**，等 1 秒钟看到页面中间出现绿色的 **`校验通过`** 徽章，然后点击右上角橙色的 **保存当前生成结果**（默认保存成 `config.json`）。
7. **第 7 步 · 重载配置并启动核心**：  
   回到 **控制面板**，点 **重载配置**（如果核心目前显示 `已停止`，就直接点 **启动核心**）。看到上方状态变成绿色的 **`运行中`**，且中间 **访问检查** 的网站后面亮起绿/黄色延迟毫秒数，说明已经成功通网！

---

<p align="center">
  <a href="./UsageGuide.zh-CN.md">&larr; 返回总目录</a> &middot;
  <a href="./ControlPanel.zh-CN.md">下一篇：2. 控制面板详解 &rarr;</a>
</p>
