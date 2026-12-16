<p align="center">
  <a href="./GettingStarted.md">English</a> &middot; <strong>简体中文</strong>
</p>

# 1. 安装、首次访问与快速配置

> **内嵌核心说明**：Ackwrap 各平台安装包均已集成 **Go 管理服务、管理界面及定制版 `sing-box` 核心**，无需用户单独下载或配置 `sing-box` 二进制文件（OpenWrt 包同时静态链接了用于 NaiveProxy 的 Cronet 库）。

---

## 一、四平台默认端口与数据目录

| 平台 | 安装包命名格式 | 后台服务管理方式 | 默认控制台地址 | 服务默认数据目录 | 详细安装指南 |
| --- | --- | --- | --- | --- | --- |
| **OpenWrt** | `ackwrap_<版本>-1_<架构>.ipk` | `procd` (`/etc/init.d/ackwrap`) | `http://<路由器IP>:8080/`（可在 UCI 修改） | `/etc/ackwrap` | [OpenWrt 安装](../install/openwrt.md) |
| **Windows** | `ackwrap_<版本>_windows_amd64.exe` | Windows 系统服务 `Ackwrap` | 系统分配的回环端口，由面板自动读取 | `%SystemRoot%\System32\config\systemprofile\Ackwrap` | [Windows 安装](../install/windows.md) |
| **Linux** | `ackwrap_<版本>_linux_amd64.deb` / `.rpm` | `systemd` 服务 `ackwrap` | `http://127.0.0.1:18080/`（仅限本机回环） | `/var/lib/ackwrap` | [Linux 安装](../install/linux.md) |
| **macOS** | `ackwrap_<版本>_macos_<架构>.pkg` | `launchd` 守护进程 `com.ackwrap.service` | `http://127.0.0.1:18080/`（仅限本机回环） | `/Library/Application Support/Ackwrap` | [macOS 安装](../install/macos.md) |

> 架构选择提示：OpenWrt x86 设备请使用 `x86_64`，ARM64 设备请使用 `aarch64_generic`。完整架构说明、服务日志位置与卸载步骤参见 [平台总览](../install/README.md)。

---

## 二、首次访问与认证步骤

### 1. OpenWrt 路由器

1. 安装 `.ipk` 软件包后，通过浏览器登录路由器管理后台（LuCI）。
2. 在顶部菜单进入 **服务（Services）→ Ackwrap**。
3. **区分 LuCI 的两个保存按钮**：
   - **保存（Save）**：仅暂存页面表单修改，不会应用到运行中的服务。
   - **保存并应用（Save & Apply）**：将配置写入 UCI 并启动或更新 Ackwrap 服务。
4. 服务启动后，点击页面中的 **打开 Web 界面（Open Web Interface）** 按钮。LuCI 会将保存于 UCI（`ackwrap.main.api_token`）的密钥自动写入已认证浏览器会话，避免将凭据暴露在 URL 参数中。
5. 如需授权其他管理员，点击旁边的 **复制管理地址**，通过私密渠道分享完整链接。对方通过可信网络或 VPN 访问同一路由器和管理端口即可自动登录，无需登录 LuCI。链接包含管理 Token，拥有完整管理权限。WebUI 打开时会清除地址栏中的令牌，原链接仍可重复使用。需要撤销时，请更换 Token 并点击 **保存并应用**，其他使用旧 Token 的客户端也需要更新。

### 2. Windows / Linux / macOS 桌面端

1. 后台系统服务首次启动时，会自动生成 64 位十六进制随机管理 Token，并原子写入服务数据目录下的 `management-token` 文件。
2. 启动 **Ackwrap** 桌面客户端。桌面安装包会为安装帐号建立受保护的连接，无需填写地址或 Token。
3. 手动设置连接时，可用管理员或 `root` 权限执行以下命令获取 Token：
   - **Windows（以管理员身份运行 PowerShell）**：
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
4. 复制输出的 64 位 Token，填入桌面端 **设置 → 连接设置** 中保存。该 Token 仅缓存在当前客户端会话内存中。
5. **窗口关闭与后台服务机制**：关闭桌面客户端窗口仅隐藏至系统托盘（Windows/Linux）或维持后台服务运行，**不会停止 `sing-box` 核心**。如需停止代理，请在 **控制面板** 或系统托盘菜单中执行停止核心操作。

### 3. 命令行独立运行（进阶）

直接运行独立 `ackwrap` 二进制文件时默认监听 `0.0.0.0:8080`。出于访问控制要求，只要 `ACKWRAP_LISTEN_ADDR` 绑定到非回环地址（非 `127.0.0.1` 或 `localhost`），**必须同时设置环境变量 `ACKWRAP_API_TOKEN`**，否则服务将拒绝启动。本地调试建议运行：`ACKWRAP_LISTEN_ADDR=127.0.0.1:8080 ./ackwrap`。

---

## 三、首次配置流程（7 步完成接入）

全新安装后，按以下顺序操作即可完成基本代理配置与验证：

1. **生成初始默认配置**：  
   进入左侧 **控制面板**。若顶部横幅提示暂无配置文件，点击 **生成默认配置**，系统将初始化内置规则模板（广告拦截、常见域名直连/代理与兜底策略）及默认 DNS 参数。
2. **导入订阅或节点**：  
   进入 **订阅管理**：
   - 使用远程订阅链接时，点击右上角 **`+`**，填写名称与 `https://...` 订阅地址并保存。
   - 使用单条节点链接（如 `vless://`、`hy2://`、`ss://`）或 Clash/sing-box 配置文本时，点击 **本地订阅导入** 粘贴内容，在右侧预览确认后点击 **导入节点**。
3. **确认同步完成**：  
   在 **订阅管理** 列表中确认状态显示为 `已更新` 且节点数大于 0（点击节点数按钮可直接跳转至对应节点列表）。
4. **节点测速与地区分组**：  
   进入 **节点管理**：
   - 点击 **节点测速** 批量测试节点 TCP 连通性，停用不可达的节点。
   - 切换至 **节点分组** 标签页，点击 **智能快速配置** 自动创建常用国家与地区分组。
5. **核对路由规则与策略绑定**：  
   进入 **规则管理**，核对底部系统默认的 **`最终策略`** 出站动作（`策略 proxy` 或 `直连 direct`），并对需要指定节点的规则点击 **编辑策略** 绑定相应的节点分组。
6. **生成、校验并保存配置**：  
   进入 **配置生成**，等待内嵌核心完成校验并确认显示绿色的 **`校验通过`** 徽章，然后点击右上角 **保存当前生成结果**（默认文件名为 `config.json`）。
7. **重载配置并启动核心**：  
   返回 **控制面板**，点击 **重载配置**（若核心处于 `已停止` 状态，则点击 **启动核心**）。确认核心状态变为 `运行中`，并查看 **访问检查** 与 **IP 地址** 卡片，验证内外网连接均正常。

---

<p align="center">
  <a href="./UsageGuide.zh-CN.md">&larr; 返回总目录</a> &middot;
  <a href="./ControlPanel.zh-CN.md">下一篇：2. 控制面板详解 &rarr;</a>
</p>
