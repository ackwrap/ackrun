package service

import (
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/mail"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/crypto/ssh"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

const (
	sshSingboxDeployTimeout        = 10 * time.Minute
	sshSingboxRollbackGrace        = 15 * time.Second
	sshSingboxMaximumOutput        = 8 << 10
	sshSingboxConfigPath           = "/etc/sing-box/config.json"
	sshSingboxManagedMarkerPath    = "/etc/sing-box/.ackwrap-managed"
	sshSingboxDefaultRealityServer = "www.microsoft.com"
)

const (
	sshSingboxProtocolVLESSReality = "vless-reality"
	sshSingboxProtocolShadowsocks  = "shadowsocks-2022"
	sshSingboxProtocolVMess        = "vmess-ws-tls"
	sshSingboxProtocolTrojan       = "trojan-tls"
	sshSingboxProtocolHysteria2    = "hysteria2"
	sshSingboxProtocolTUIC         = "tuic"
	sshSingboxProtocolAnyTLS       = "anytls"
)

const sshSingboxPrivilegeCommand = `if test "$(id -u)" = "0"; then
  printf 'ACKWRAP_PRIVILEGE\troot\n'
elif command -v sudo >/dev/null 2>&1 && sudo -n sh -c 'exit 0' >/dev/null 2>&1; then
  printf 'ACKWRAP_PRIVILEGE\tsudo\n'
else
  printf 'ACKWRAP_PRIVILEGE\tunsupported\n'
fi`

type sshSingboxDeployment struct {
	serverConfig []byte
	clientConfig map[string]interface{}
	nodes        []model.SSHSingboxNode
	protocols    []string
}

type sshSingboxCommandOutput struct {
	mu       sync.Mutex
	buffer   bytes.Buffer
	overflow bool
}

func (output *sshSingboxCommandOutput) result(err error) ([]byte, error) {
	output.mu.Lock()
	defer output.mu.Unlock()
	if err == nil && output.overflow {
		err = errors.New("SSH sing-box command output is too large")
	}
	return bytes.Clone(output.buffer.Bytes()), err
}

func (output *sshSingboxCommandOutput) Write(content []byte) (int, error) {
	output.mu.Lock()
	defer output.mu.Unlock()
	written := len(content)
	remaining := sshSingboxMaximumOutput - output.buffer.Len()
	if remaining <= 0 {
		output.overflow = true
		return written, nil
	}
	if len(content) > remaining {
		content = content[:remaining]
		output.overflow = true
	}
	_, _ = output.buffer.Write(content)
	return written, nil
}

func (svc *SSHHostService) DeploySingbox(ctx context.Context, hostID int64, request model.SSHSingboxDeployRequest) (*model.SSHSingboxDeployResponse, error) {
	started := svc.now()
	host, err := svc.store.GetSSHHost(hostID)
	if err != nil {
		return nil, normalizeSSHStoreError(err)
	}
	if !host.Enabled {
		return nil, sshError("SSH_HOST_DISABLED", "SSH Host disabled", nil)
	}
	deployCtx, cancel := context.WithTimeout(ctx, sshSingboxDeployTimeout)
	if !svc.beginSingboxDeploy(hostID, cancel) {
		cancel()
		return nil, sshError("SSH_SINGBOX_DEPLOY_BUSY", "The host is in the process of sing-box deployment", nil)
	}
	defer svc.endSingboxDeploy(hostID)
	defer cancel()

	deployment, err := buildSSHSingboxDeployment(host, request)
	if err != nil {
		return nil, err
	}
	logging.Info("ssh_singbox.deploy", "Starting remote sing-box deployment: host_id=%d protocols=%s", hostID, strings.Join(deployment.protocols, ","))
	svc.broadcastSingboxDeploy(hostID, "deploying", "Connecting to remote host", "")

	client, _, _, _, err := svc.connect(deployCtx, host)
	if err != nil {
		svc.finishSingboxDeployAudit(host, started, err)
		return nil, err
	}
	defer client.Close()

	privilegeOutput, privilegeErr := runSSHSingboxCommand(deployCtx, client, sshSingboxPrivilegeCommand, nil)
	privilege := parseSSHSingboxPrivilege(privilegeOutput)
	if errors.Is(privilegeErr, context.DeadlineExceeded) {
		err = sshError("SSH_SINGBOX_DEPLOY_TIMEOUT", "Remote sing-box deployment timed out", privilegeErr)
	} else if privilegeErr != nil || privilege == "" {
		err = sshError("SSH_SINGBOX_PREFLIGHT_FAILED", "Could not check remote installation permissions", privilegeErr)
	} else if privilege == "unsupported" {
		err = sshError("SSH_SINGBOX_ROOT_REQUIRED", "One-key deployment requires root user or secret sudo permissions", nil)
	}
	if err != nil {
		svc.finishSingboxDeployAudit(host, started, err)
		return nil, err
	}

	clientConfig, err := json.MarshalIndent(deployment.clientConfig, "", "  ")
	if err != nil {
		return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to generate client configuration", err)
	}
	script := buildSSHSingboxDeployScript(deployment.serverConfig, clientConfig, request.ReplaceExistingConfig)
	command := "sh -s"
	if privilege == "sudo" {
		command = "sudo -n sh -s"
	}
	svc.broadcastSingboxDeploy(hostID, "deploying", "Verifying configuration and starting sing-box", "")
	output, runErr := runSSHSingboxCommand(deployCtx, client, command, strings.NewReader(script))
	version, backupPath, resultErr := parseSSHSingboxDeployOutput(output, runErr)
	if resultErr != nil {
		svc.finishSingboxDeployAudit(host, started, resultErr)
		return nil, resultErr
	}

	_ = svc.store.TouchSSHHostKey(hostID)
	svc.audit(host, "singbox_deploy", "success", "", svc.now().Sub(started), "")
	logging.Info("ssh_singbox.deploy", "Remote sing-box deployment complete: host_id=%d", hostID)
	svc.broadcastSingboxDeploy(hostID, "success", "sing-box deployment complete", "")
	return &model.SSHSingboxDeployResponse{
		Success: true, Message: "sing-box verified and started", Version: version,
		ConfigPath: sshSingboxConfigPath, BackupPath: backupPath,
		Nodes: deployment.nodes, ClientConfig: deployment.clientConfig,
	}, nil
}

func (svc *SSHHostService) beginSingboxDeploy(hostID int64, cancel context.CancelFunc) bool {
	svc.sessionMu.Lock()
	defer svc.sessionMu.Unlock()
	if svc.closed {
		return false
	}
	svc.singboxDeployMu.Lock()
	defer svc.singboxDeployMu.Unlock()
	if svc.singboxDeploying[hostID] {
		return false
	}
	svc.singboxDeploying[hostID] = true
	svc.singboxDeployCancels[hostID] = cancel
	return true
}

func (svc *SSHHostService) endSingboxDeploy(hostID int64) {
	svc.singboxDeployMu.Lock()
	delete(svc.singboxDeploying, hostID)
	delete(svc.singboxDeployCancels, hostID)
	svc.singboxDeployMu.Unlock()
}

func (svc *SSHHostService) finishSingboxDeployAudit(host *model.SSHHost, started time.Time, err error) {
	code, _ := sshErrorInfo(err)
	svc.audit(host, "singbox_deploy", "error", code, svc.now().Sub(started), "")
	logging.Error("ssh_singbox.deploy", "Remote sing-box deployment failed: host_id=%d code=%s", host.ID, code)
	svc.broadcastSingboxDeploy(host.ID, "error", "sing-box deployment failed", code)
}

func (svc *SSHHostService) broadcastSingboxDeploy(hostID int64, status, message, errorCode string) {
	svc.sessionMu.Lock()
	realtime := svc.realtime
	svc.sessionMu.Unlock()
	if realtime == nil {
		return
	}
	payload := map[string]interface{}{"host_id": hostID, "status": status, "message": message}
	if errorCode != "" {
		payload["error_code"] = errorCode
	}
	realtime.Broadcast("ssh.singbox.deploy", payload)
}

func buildSSHSingboxDeployment(host *model.SSHHost, request model.SSHSingboxDeployRequest) (*sshSingboxDeployment, error) {
	serverAddress := strings.TrimSpace(request.ServerAddress)
	if !validSSHDeploymentAddress(serverAddress) {
		return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Server address must be a valid IP or domain name and cannot contain protocols and ports", nil)
	}
	protocol := strings.ToLower(strings.TrimSpace(request.Protocol))
	if !supportedSSHSingboxProtocol(protocol) {
		return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Only official sing-box common service-end agreements are supported, no SSR or removed protocols are supported", nil)
	}
	if request.ListenPort == 0 {
		request.ListenPort = defaultSSHSingboxPort(protocol)
	}
	if !validSSHDeploymentPort(request.ListenPort, host.Port) {
		return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Protocol listening port invalid or conflicting with SSH port", nil)
	}
	request.RealityServerName = strings.TrimSpace(request.RealityServerName)
	request.TLSServerName = strings.TrimSpace(request.TLSServerName)
	request.ACMEEmail = strings.TrimSpace(request.ACMEEmail)
	if protocol == sshSingboxProtocolVLESSReality {
		if request.RealityServerName == "" {
			request.RealityServerName = sshSingboxDefaultRealityServer
		}
		if !validSSHDeploymentDomain(request.RealityServerName) {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Reality", nil)
		}
	}
	if sshSingboxProtocolUsesACME(protocol) {
		if !validSSHDeploymentDomain(request.TLSServerName) {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "TLS certificate domain name must be a valid domain name and cannot use IP address", nil)
		}
		if request.ACMEEmail != "" {
			address, err := mail.ParseAddress(request.ACMEEmail)
			if err != nil || address.Address != request.ACMEEmail {
				return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "ACME Mailbox Format Invalid", nil)
			}
		}
	}

	var inbound, outbound map[string]interface{}
	var node model.SSHSingboxNode
	port := request.ListenPort
	shareHost := net.JoinHostPort(serverAddress, strconv.Itoa(port))
	name := host.Name
	switch protocol {
	case sshSingboxProtocolVLESSReality:
		privateKey, publicKey, keyErr := generateSSHX25519KeyPair()
		if keyErr != nil {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to generate Reality key", keyErr)
		}
		uuid, uuidErr := generateSSHUUID()
		if uuidErr != nil {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to generate VLESS UUID", uuidErr)
		}
		shortID, shortIDErr := randomHex(8)
		if shortIDErr != nil {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to generate Reality Short ID", shortIDErr)
		}
		inbound = map[string]interface{}{
			"type": "vless", "tag": "vless-reality-in", "listen": "::", "listen_port": port,
			"users": []interface{}{map[string]interface{}{"name": "ackwrap", "uuid": uuid, "flow": "xtls-rprx-vision"}},
			"tls": map[string]interface{}{
				"enabled": true,
				"reality": map[string]interface{}{
					"enabled":     true,
					"handshake":   map[string]interface{}{"server": request.RealityServerName, "server_port": 443},
					"private_key": privateKey, "short_id": []string{shortID},
				},
			},
		}
		outbound = map[string]interface{}{
			"type": "vless", "tag": "vless-reality", "server": serverAddress, "server_port": port,
			"uuid": uuid, "flow": "xtls-rprx-vision",
			"tls": map[string]interface{}{
				"enabled": true, "server_name": request.RealityServerName,
				"utls":    map[string]interface{}{"enabled": true, "fingerprint": "chrome"},
				"reality": map[string]interface{}{"enabled": true, "public_key": publicKey, "short_id": shortID},
			},
		}
		query := url.Values{
			"encryption": {"none"}, "flow": {"xtls-rprx-vision"}, "security": {"reality"},
			"sni": {request.RealityServerName}, "fp": {"chrome"}, "pbk": {publicKey}, "sid": {shortID}, "type": {"tcp"},
		}
		shareURL := &url.URL{Scheme: "vless", User: url.User(uuid), Host: shareHost, RawQuery: query.Encode(), Fragment: name + " VLESS Reality"}
		node = model.SSHSingboxNode{Type: protocol, Name: name + " VLESS Reality", ListenPort: port, Network: "TCP", ShareURI: shareURL.String(), ClientOutbound: outbound}
	case sshSingboxProtocolShadowsocks:
		password, err := generateSSHBase64Secret(16)
		if err != nil {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to generate Shadowsocks password", err)
		}
		const method = "2022-blake3-aes-128-gcm"
		inbound = map[string]interface{}{
			"type": "shadowsocks", "tag": "shadowsocks-in", "listen": "::", "listen_port": port,
			"method": method, "password": password,
		}
		outbound = map[string]interface{}{
			"type": "shadowsocks", "tag": "shadowsocks-2022", "server": serverAddress,
			"server_port": port, "method": method, "password": password,
		}
		userInfo := base64.RawURLEncoding.EncodeToString([]byte(method + ":" + password))
		shareURL := &url.URL{Scheme: "ss", User: url.User(userInfo), Host: shareHost, Fragment: name + " Shadowsocks 2022"}
		node = model.SSHSingboxNode{Type: protocol, Name: name + " Shadowsocks 2022", ListenPort: port, Network: "TCP + UDP", ShareURI: shareURL.String(), ClientOutbound: outbound}
	case sshSingboxProtocolVMess:
		uuid, err := generateSSHUUID()
		if err != nil {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to generate VMess UUID", err)
		}
		pathValue, err := randomHex(8)
		if err != nil {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to generate WebSocket path", err)
		}
		wsPath := "/" + pathValue
		serverTLS, clientTLS := buildSSHACMETLS(request.TLSServerName, request.ACMEEmail)
		transport := map[string]interface{}{"type": "ws", "path": wsPath}
		inbound = map[string]interface{}{
			"type": "vmess", "tag": "vmess-ws-tls-in", "listen": "::", "listen_port": port,
			"users": []interface{}{map[string]interface{}{"name": "ackwrap", "uuid": uuid}}, "tls": serverTLS, "transport": transport,
		}
		outbound = map[string]interface{}{
			"type": "vmess", "tag": "vmess-ws-tls", "server": serverAddress, "server_port": port,
			"uuid": uuid, "security": "auto", "tls": clientTLS, "transport": transport,
		}
		vmessShare, err := json.Marshal(map[string]string{
			"v": "2", "ps": name + " VMess WS TLS", "add": serverAddress, "port": strconv.Itoa(port), "id": uuid,
			"aid": "0", "scy": "auto", "net": "ws", "type": "none", "host": request.TLSServerName,
			"path": wsPath, "tls": "tls", "sni": request.TLSServerName,
		})
		if err != nil {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to generate VMess information-sharing", err)
		}
		node = model.SSHSingboxNode{Type: protocol, Name: name + " VMess WS TLS", ListenPort: port, Network: "TCP (WebSocket)", ShareURI: "vmess://" + base64.StdEncoding.EncodeToString(vmessShare), ClientOutbound: outbound}
	case sshSingboxProtocolTrojan:
		password, err := generateSSHURLSafeSecret(24)
		if err != nil {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to generate Trojan password", err)
		}
		serverTLS, clientTLS := buildSSHACMETLS(request.TLSServerName, request.ACMEEmail)
		inbound = map[string]interface{}{
			"type": "trojan", "tag": "trojan-tls-in", "listen": "::", "listen_port": port,
			"users": []interface{}{map[string]interface{}{"name": "ackwrap", "password": password}}, "tls": serverTLS,
		}
		outbound = map[string]interface{}{
			"type": "trojan", "tag": "trojan-tls", "server": serverAddress, "server_port": port,
			"password": password, "tls": clientTLS,
		}
		query := url.Values{"security": {"tls"}, "sni": {request.TLSServerName}, "type": {"tcp"}}
		shareURL := &url.URL{Scheme: "trojan", User: url.User(password), Host: shareHost, RawQuery: query.Encode(), Fragment: name + " Trojan TLS"}
		node = model.SSHSingboxNode{Type: protocol, Name: name + " Trojan TLS", ListenPort: port, Network: "TCP", ShareURI: shareURL.String(), ClientOutbound: outbound}
	case sshSingboxProtocolHysteria2:
		password, err := generateSSHURLSafeSecret(24)
		if err != nil {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to generate Hysteria2 password", err)
		}
		obfsPassword, err := generateSSHURLSafeSecret(16)
		if err != nil {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to create Hysteria2 confused passwords", err)
		}
		serverTLS, clientTLS := buildSSHACMETLS(request.TLSServerName, request.ACMEEmail)
		obfs := map[string]interface{}{"type": "salamander", "password": obfsPassword}
		inbound = map[string]interface{}{
			"type": "hysteria2", "tag": "hysteria2-in", "listen": "::", "listen_port": port,
			"users": []interface{}{map[string]interface{}{"name": "ackwrap", "password": password}}, "obfs": obfs, "tls": serverTLS,
		}
		outbound = map[string]interface{}{
			"type": "hysteria2", "tag": "hysteria2", "server": serverAddress, "server_port": port,
			"password": password, "obfs": obfs, "tls": clientTLS,
		}
		query := url.Values{"sni": {request.TLSServerName}, "obfs": {"salamander"}, "obfs-password": {obfsPassword}}
		shareURL := &url.URL{Scheme: "hysteria2", User: url.User(password), Host: shareHost, RawQuery: query.Encode(), Fragment: name + " Hysteria2"}
		node = model.SSHSingboxNode{Type: protocol, Name: name + " Hysteria2", ListenPort: port, Network: "UDP (QUIC)", ShareURI: shareURL.String(), ClientOutbound: outbound}
	case sshSingboxProtocolTUIC:
		uuid, err := generateSSHUUID()
		if err != nil {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to generate TUIC UUID", err)
		}
		password, err := generateSSHURLSafeSecret(24)
		if err != nil {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to generate TUIC password", err)
		}
		serverTLS, clientTLS := buildSSHACMETLS(request.TLSServerName, request.ACMEEmail)
		inbound = map[string]interface{}{
			"type": "tuic", "tag": "tuic-in", "listen": "::", "listen_port": port,
			"users":              []interface{}{map[string]interface{}{"name": "ackwrap", "uuid": uuid, "password": password}},
			"congestion_control": "bbr", "zero_rtt_handshake": false, "tls": serverTLS,
		}
		outbound = map[string]interface{}{
			"type": "tuic", "tag": "tuic", "server": serverAddress, "server_port": port,
			"uuid": uuid, "password": password, "congestion_control": "bbr", "udp_relay_mode": "native",
			"zero_rtt_handshake": false, "tls": clientTLS,
		}
		query := url.Values{"sni": {request.TLSServerName}, "congestion_control": {"bbr"}, "udp_relay_mode": {"native"}, "alpn": {"h3"}}
		shareURL := &url.URL{Scheme: "tuic", User: url.UserPassword(uuid, password), Host: shareHost, RawQuery: query.Encode(), Fragment: name + " TUIC"}
		node = model.SSHSingboxNode{Type: protocol, Name: name + " TUIC", ListenPort: port, Network: "UDP (QUIC)", ShareURI: shareURL.String(), ClientOutbound: outbound}
	case sshSingboxProtocolAnyTLS:
		password, err := generateSSHURLSafeSecret(24)
		if err != nil {
			return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to generate AnyTLS password", err)
		}
		serverTLS, clientTLS := buildSSHACMETLS(request.TLSServerName, request.ACMEEmail)
		inbound = map[string]interface{}{
			"type": "anytls", "tag": "anytls-in", "listen": "::", "listen_port": port,
			"users": []interface{}{map[string]interface{}{"name": "ackwrap", "password": password}}, "tls": serverTLS,
		}
		outbound = map[string]interface{}{
			"type": "anytls", "tag": "anytls", "server": serverAddress, "server_port": port,
			"password": password, "tls": clientTLS,
		}
		query := url.Values{"security": {"tls"}, "sni": {request.TLSServerName}}
		shareURL := &url.URL{Scheme: "anytls", User: url.User(password), Host: shareHost, RawQuery: query.Encode(), Fragment: name + " AnyTLS"}
		node = model.SSHSingboxNode{Type: protocol, Name: name + " AnyTLS", ListenPort: port, Network: "TCP", ShareURI: shareURL.String(), ClientOutbound: outbound}
	}

	serverConfig := map[string]interface{}{
		"log":       map[string]interface{}{"level": "info", "timestamp": true},
		"inbounds":  []interface{}{inbound},
		"outbounds": []interface{}{map[string]interface{}{"type": "direct", "tag": "direct"}},
		"route":     map[string]interface{}{"final": "direct"},
	}
	serverJSON, err := json.MarshalIndent(serverConfig, "", "  ")
	if err != nil {
		return nil, sshError("SSH_SINGBOX_CONFIG_INVALID", "Failed to generate service-end configuration", err)
	}
	finalOutbound := outbound["tag"].(string)
	clientConfig := map[string]interface{}{
		"log":       map[string]interface{}{"level": "info", "timestamp": true},
		"inbounds":  []interface{}{map[string]interface{}{"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": 7890}},
		"outbounds": []interface{}{outbound},
		"route":     map[string]interface{}{"final": finalOutbound},
	}
	return &sshSingboxDeployment{serverConfig: serverJSON, clientConfig: clientConfig, nodes: []model.SSHSingboxNode{node}, protocols: []string{protocol}}, nil
}

func supportedSSHSingboxProtocol(protocol string) bool {
	switch protocol {
	case sshSingboxProtocolVLESSReality, sshSingboxProtocolShadowsocks, sshSingboxProtocolVMess,
		sshSingboxProtocolTrojan, sshSingboxProtocolHysteria2, sshSingboxProtocolTUIC, sshSingboxProtocolAnyTLS:
		return true
	default:
		return false
	}
}

func sshSingboxProtocolUsesACME(protocol string) bool {
	switch protocol {
	case sshSingboxProtocolVMess, sshSingboxProtocolTrojan, sshSingboxProtocolHysteria2,
		sshSingboxProtocolTUIC, sshSingboxProtocolAnyTLS:
		return true
	default:
		return false
	}
}

func defaultSSHSingboxPort(protocol string) int {
	if protocol == sshSingboxProtocolShadowsocks {
		return 8388
	}
	return 443
}

func buildSSHACMETLS(serverName, email string) (map[string]interface{}, map[string]interface{}) {
	acme := map[string]interface{}{
		"domain": []string{serverName}, "provider": "letsencrypt",
		"data_directory": "/var/lib/sing-box/acme", "disable_tls_alpn_challenge": true,
	}
	if email != "" {
		acme["email"] = email
	}
	return map[string]interface{}{
		"enabled": true, "server_name": serverName, "acme": acme,
	}, map[string]interface{}{
		"enabled": true, "server_name": serverName,
	}
}

func generateSSHBase64Secret(size int) (string, error) {
	value := make([]byte, size)
	if _, err := rand.Read(value); err != nil {
		return "", err
	}
	encoded := base64.StdEncoding.EncodeToString(value)
	clearBytes(value)
	return encoded, nil
}

func generateSSHURLSafeSecret(size int) (string, error) {
	value := make([]byte, size)
	if _, err := rand.Read(value); err != nil {
		return "", err
	}
	encoded := base64.RawURLEncoding.EncodeToString(value)
	clearBytes(value)
	return encoded, nil
}

func generateSSHX25519KeyPair() (string, string, error) {
	privateKey, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		return "", "", err
	}
	return base64.RawURLEncoding.EncodeToString(privateKey.Bytes()), base64.RawURLEncoding.EncodeToString(privateKey.PublicKey().Bytes()), nil
}

func generateSSHUUID() (string, error) {
	value := make([]byte, 16)
	if _, err := rand.Read(value); err != nil {
		return "", err
	}
	value[6] = (value[6] & 0x0f) | 0x40
	value[8] = (value[8] & 0x3f) | 0x80
	encoded := hex.EncodeToString(value)
	return encoded[0:8] + "-" + encoded[8:12] + "-" + encoded[12:16] + "-" + encoded[16:20] + "-" + encoded[20:32], nil
}

func validSSHDeploymentPort(port, sshPort int) bool {
	return port > 0 && port <= 65535 && port != sshPort
}

func validSSHDeploymentAddress(value string) bool {
	if value == "" || len(value) > 253 || strings.ContainsAny(value, "/?#@") || strings.Contains(value, "://") {
		return false
	}
	if net.ParseIP(value) != nil {
		return true
	}
	if looksLikeInvalidIPv4(value) {
		return false
	}
	return validSSHDeploymentDomain(value)
}

func looksLikeInvalidIPv4(value string) bool {
	parts := strings.Split(value, ".")
	if len(parts) != 4 {
		return false
	}
	for _, part := range parts {
		if part == "" {
			return false
		}
		for _, character := range part {
			if character < '0' || character > '9' {
				return false
			}
		}
	}
	return true
}

func validSSHDeploymentDomain(value string) bool {
	if value == "" || len(value) > 253 || strings.HasPrefix(value, ".") || strings.HasSuffix(value, ".") {
		return false
	}
	for _, label := range strings.Split(value, ".") {
		if label == "" || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return false
		}
		for _, character := range label {
			if (character < 'a' || character > 'z') && (character < 'A' || character > 'Z') && (character < '0' || character > '9') && character != '-' {
				return false
			}
		}
	}
	return true
}

func buildSSHSingboxDeployScript(serverConfig, clientConfig []byte, replaceExisting bool) string {
	replace := "0"
	if replaceExisting {
		replace = "1"
	}
	serverBase64 := base64.StdEncoding.EncodeToString(serverConfig)
	clientBase64 := base64.StdEncoding.EncodeToString(clientConfig)
	return fmt.Sprintf(`set -u
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
fail() { printf 'ACKWRAP_DEPLOY_ERROR\t%%s\n' "$1"; exit 1; }
config_path='%s'
marker_path='%s'
replace_existing='%s'
singbox_bin='/usr/bin/sing-box'
test -x "$singbox_bin" || fail singbox_not_installed
dpkg-query -W sing-box >/dev/null 2>&1 || fail singbox_not_installed
getent group sing-box >/dev/null 2>&1 || fail singbox_not_installed
systemctl cat sing-box >/dev/null 2>&1 || fail singbox_not_installed
had_config=0
had_marker=0
managed_unchanged=0
initial_hash=''
marker_hash=''
if test -L "$config_path" || test -L "$marker_path"; then fail unsafe_config_path; fi
if test -e "$config_path" || test -L "$config_path"; then had_config=1; fi
if test -f "$marker_path"; then had_marker=1; fi
if test "$had_config" = 1 && test "$had_marker" = 1 && command -v sha256sum >/dev/null 2>&1; then
  initial_hash="$(sha256sum "$config_path" 2>/dev/null | awk 'NR == 1 { print $1 }')"
  marker_hash="$(sed -n 's/^sha256=//p' "$marker_path" 2>/dev/null | head -n 1)"
  if test -n "$initial_hash" && test "$initial_hash" = "$marker_hash"; then managed_unchanged=1; fi
fi
if test "$had_config" = 1 && test "$managed_unchanged" = 0 && test "$replace_existing" != 1; then
  printf 'ACKWRAP_DEPLOY_CONFLICT\n'
  exit 42
fi
test -r /etc/os-release || fail unsupported_os
. /etc/os-release
case "${ID:-}" in debian|ubuntu) ;; *) fail unsupported_os ;; esac
command -v dpkg-query >/dev/null 2>&1 || fail dpkg_unavailable
command -v systemctl >/dev/null 2>&1 || fail systemd_unavailable
command -v flock >/dev/null 2>&1 || fail flock_unavailable
exec 9>/var/lock/ackwrap-singbox-deploy.lock || fail create_deploy_lock
flock -n 9 || fail deploy_locked
was_enabled=0
was_active=0
systemctl is-enabled --quiet sing-box >/dev/null 2>&1 && was_enabled=1
systemctl is-active --quiet sing-box >/dev/null 2>&1 && was_active=1
install -d -m 0755 /etc/sing-box || fail create_config_directory
umask 077
server_tmp="$(mktemp /etc/sing-box/.ackwrap-server.XXXXXX)" || fail create_server_temp
client_tmp="$(mktemp /etc/sing-box/.ackwrap-client.XXXXXX)" || { rm -f "$server_tmp"; fail create_client_temp; }
marker_tmp=''
marker_new=''
if test "$had_marker" = 1; then
  marker_tmp="$(mktemp /tmp/.ackwrap-marker.XXXXXX)" || { rm -f "$server_tmp" "$client_tmp"; fail create_marker_temp; }
  cp -pL "$marker_path" "$marker_tmp" || { rm -f "$server_tmp" "$client_tmp" "$marker_tmp"; fail backup_marker; }
fi
cleanup() { rm -f "$server_tmp" "$client_tmp" "$marker_tmp" "$marker_new"; }
trap cleanup EXIT
trap 'exit 130' HUP INT TERM
printf '%%s' '%s' | base64 -d > "$server_tmp" || fail decode_server_config
printf '%%s' '%s' | base64 -d > "$client_tmp" || fail decode_client_config
"$singbox_bin" check -c "$server_tmp" >/dev/null 2>&1 || fail server_config_invalid
"$singbox_bin" check -c "$client_tmp" >/dev/null 2>&1 || fail client_config_invalid
latest_had_config=0
latest_had_marker=0
if test -L "$config_path" || test -L "$marker_path"; then fail unsafe_config_path; fi
if test -e "$config_path"; then latest_had_config=1; fi
if test -f "$marker_path"; then latest_had_marker=1; fi
if test "$replace_existing" != 1; then
  if test "$latest_had_marker" != "$had_marker"; then fail config_changed_during_deploy; fi
  if test "$had_config" = 1; then
    latest_hash="$(sha256sum "$config_path" 2>/dev/null | awk 'NR == 1 { print $1 }')"
    latest_marker_hash="$(sed -n 's/^sha256=//p' "$marker_path" 2>/dev/null | head -n 1)"
    if test "$latest_had_config" != 1 || test -z "$latest_hash" || test "$latest_hash" != "$initial_hash" || test "$latest_marker_hash" != "$marker_hash"; then fail config_changed_during_deploy; fi
  elif test "$latest_had_config" = 1; then
    package_md5=''
    actual_md5=''
    if command -v dpkg-query >/dev/null 2>&1 && command -v md5sum >/dev/null 2>&1; then
      package_md5="$(dpkg-query -W -f='${Conffiles}\n' sing-box 2>/dev/null | awk -v path="$config_path" '$1 == path { print $2; exit }')"
      actual_md5="$(md5sum "$config_path" 2>/dev/null | awk 'NR == 1 { print $1 }')"
    fi
    if test -z "$package_md5" || test "$actual_md5" != "$package_md5"; then fail config_changed_during_deploy; fi
  fi
fi
backup_path=''
if test "$had_config" = 1; then
  backup_path="${config_path}.ackwrap-backup-$(date +%%Y%%m%%d%%H%%M%%S)-$$"
  cp -pL "$config_path" "$backup_path" || fail backup_existing_config
fi
rollback() {
  rollback_ok=1
  if test -n "$backup_path" && test -f "$backup_path"; then cp -pL "$backup_path" "$config_path" >/dev/null 2>&1 || rollback_ok=0; else rm -f "$config_path" >/dev/null 2>&1 || rollback_ok=0; fi
  if test "$had_marker" = 1 && test -n "$marker_tmp"; then cp -pL "$marker_tmp" "$marker_path" >/dev/null 2>&1 || rollback_ok=0; else rm -f "$marker_path" >/dev/null 2>&1 || rollback_ok=0; fi
  if test "$was_enabled" = 1; then systemctl enable sing-box >/dev/null 2>&1 || rollback_ok=0; else systemctl disable sing-box >/dev/null 2>&1 || rollback_ok=0; fi
  if test "$was_active" = 1; then systemctl restart sing-box >/dev/null 2>&1 || rollback_ok=0; else systemctl stop sing-box >/dev/null 2>&1 || rollback_ok=0; fi
  test "$rollback_ok" = 1
}
deployment_fail() {
  failed_step="$1"
  if rollback; then fail "$failed_step"; else fail rollback_failed; fi
}
transaction_started=0
cancel_deployment() {
  trap - HUP INT TERM
  if test "$transaction_started" = 1; then
    if rollback; then printf 'ACKWRAP_DEPLOY_ERROR\tinterrupted\n'; else printf 'ACKWRAP_DEPLOY_ERROR\trollback_failed\n'; fi
  fi
  exit 130
}
trap cancel_deployment HUP INT TERM
chown root:sing-box "$server_tmp" || fail config_ownership
chmod 0640 "$server_tmp" || fail config_permissions
transaction_started=1
mv -f "$server_tmp" "$config_path" || fail apply_config
new_hash="$(sha256sum "$config_path" 2>/dev/null | awk 'NR == 1 { print $1 }')"
test -n "$new_hash" || deployment_fail fingerprint_applied_config
marker_new="$(mktemp /etc/sing-box/.ackwrap-marker.XXXXXX)" || deployment_fail create_marker_temp
printf 'sha256=%%s\n' "$new_hash" > "$marker_new" || deployment_fail write_marker
chmod 0600 "$marker_new" || deployment_fail marker_permissions
mv -f "$marker_new" "$marker_path" || deployment_fail apply_marker
systemctl enable sing-box >/dev/null 2>&1 || deployment_fail enable_service
systemctl restart sing-box >/dev/null 2>&1 || deployment_fail restart_service
sleep 1
systemctl is-active --quiet sing-box || deployment_fail service_inactive
version="$("$singbox_bin" version 2>/dev/null | head -n 1 | tr '\t\r\n' '   ')"
printf 'ACKWRAP_DEPLOY_OK\t%%s\t%%s\n' "$version" "$backup_path"
transaction_started=0
trap - HUP INT TERM
`, sshSingboxConfigPath, sshSingboxManagedMarkerPath, replace, serverBase64, clientBase64)
}

func runSSHSingboxCommand(ctx context.Context, client *ssh.Client, command string, input io.Reader) ([]byte, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	// Deployment owns this connection, including the channel-opening phase.
	stopOpen := context.AfterFunc(ctx, func() { _ = client.Close() })
	session, err := client.NewSession()
	if !stopOpen() {
		return nil, ctx.Err()
	}
	if err != nil {
		return nil, err
	}
	defer session.Close()
	output := &sshSingboxCommandOutput{}
	session.Stdout, session.Stderr = output, output
	if input != nil {
		session.Stdin = input
	}
	completed := make(chan error, 1)
	go func() { completed <- session.Run(command) }()
	select {
	case runErr := <-completed:
		return output.result(runErr)
	case <-ctx.Done():
		// Signal itself can block when the peer stops reading. Bound the
		// entire rollback grace period, including the signal write.
		forceClose := time.AfterFunc(sshSingboxRollbackGrace, func() { _ = client.Close() })
		defer forceClose.Stop()
		if signalErr := session.Signal(ssh.SIGTERM); signalErr != nil {
			_ = client.Close()
		}
		<-completed
		return output.result(ctx.Err())
	}
}

func parseSSHSingboxPrivilege(output []byte) string {
	for _, line := range strings.Split(string(output), "\n") {
		fields := strings.Split(strings.TrimSpace(line), "\t")
		if len(fields) == 2 && fields[0] == "ACKWRAP_PRIVILEGE" && (fields[1] == "root" || fields[1] == "sudo" || fields[1] == "unsupported") {
			return fields[1]
		}
	}
	return ""
}

func parseSSHSingboxDeployOutput(output []byte, runErr error) (string, string, error) {
	lines := strings.Split(string(output), "\n")
	for _, line := range lines {
		fields := strings.Split(strings.TrimRight(line, "\r"), "\t")
		if len(fields) == 2 && fields[0] == "ACKWRAP_DEPLOY_ERROR" && fields[1] == "rollback_failed" {
			return "", "", sshSingboxStepError(fields[1], runErr)
		}
	}
	if errors.Is(runErr, context.DeadlineExceeded) {
		return "", "", sshError("SSH_SINGBOX_DEPLOY_TIMEOUT", "Remote sing-box deployment timed out", runErr)
	}
	var successVersion, successBackup string
	for _, line := range lines {
		fields := strings.Split(strings.TrimRight(line, "\r"), "\t")
		if len(fields) == 1 && fields[0] == "ACKWRAP_DEPLOY_CONFLICT" {
			return "", "", &SSHServiceError{Code: "SSH_SINGBOX_CONFIG_CONFLICT", Message: "A remote is already not Ackwrap managed sing-box configuration; backup confirmed and overwhelmed before continuing", Details: map[string]interface{}{"config_path": sshSingboxConfigPath}, Cause: runErr}
		}
		if len(fields) == 2 && fields[0] == "ACKWRAP_DEPLOY_ERROR" {
			return "", "", sshSingboxStepError(fields[1], runErr)
		}
		if len(fields) == 3 && fields[0] == "ACKWRAP_DEPLOY_OK" && fields[1] != "" {
			successVersion, successBackup = monitorText(fields[1]), monitorText(fields[2])
		}
	}
	if successVersion != "" {
		return successVersion, successBackup, nil
	}
	return "", "", sshError("SSH_SINGBOX_DEPLOY_FAILED", "Remote sing-box deployment failed, no valid results received", runErr)
}

func sshSingboxStepError(step string, cause error) error {
	if step == "deploy_locked" {
		return &SSHServiceError{Code: "SSH_SINGBOX_DEPLOY_BUSY", Message: "Remote host is in the process of deploying another sing-box", Details: map[string]interface{}{"step": step}, Cause: cause}
	}
	if step == "config_changed_during_deploy" {
		return &SSHServiceError{Code: "SSH_SINGBOX_CONFIG_CONFLICT", Message: "Remote sing-box configuration changed during deployment, not covered this time", Details: map[string]interface{}{"config_path": sshSingboxConfigPath}, Cause: cause}
	}
	if step == "singbox_not_installed" {
		return &SSHServiceError{Code: "SSH_SINGBOX_NOT_INSTALLED", Message: "sing-box is not yet installed at a remote end, please complete the installation first", Details: map[string]interface{}{"step": step}, Cause: cause}
	}
	messages := map[string]string{
		"unsupported_os":                "Only Debian or Ubuntu remote hosts are supported",
		"unsafe_config_path":            "Remote sing-box Configuration or Management Tag cannot be a symbol link",
		"apt_unavailable":               "Remote host missing APT package manager",
		"dpkg_unavailable":              "Remote host missing dpkg package status tool",
		"systemd_unavailable":           "Remote host missing systemd server manager",
		"flock_unavailable":             "Remote host missing deployment lock tool",
		"create_deploy_lock":            "Failed to create remote sing-box deployment lock",
		"apt_update":                    "Failed to update remote APT index",
		"install_dependencies":          "Installation of remote base dependence failed",
		"create_keyring":                "Failed to create remote APT key directory",
		"download_repository_key":       "Failed to download sing-box official repository key",
		"repository_key_permissions":    "Failed to set the sing-box official repository key permission",
		"unsafe_repository_path":        "Remote sing-box APT repository file cannot be a symbol link",
		"repository_config_conflict":    "Remotely has different sing-box APT sources or priority configurations, overwrited",
		"create_repository_temp":        "Failed to create remote sing-box APT repository temporary file",
		"write_repository":              "Failed to write sing-box official APT software source",
		"write_repository_pin":          "Failed to write to official software source priority",
		"repository_update":             "Failed to update sing-box official software source",
		"install_singbox":               "Failed to install sing-box package",
		"singbox_downgrade_refused":     "The official source candidate version is lower than the installed version and the automatic downgrading has been refused",
		"singbox_binary_missing":        "The official sing-box package does not provide the expected core document",
		"singbox_group_missing":         "The official sing-box package did not create a service user group",
		"singbox_service_missing":       "The official sing-box package does not provide systemd services",
		"read_installed_version":        "Failed to read installed sing-box version",
		"stop_service_after_install":    "Installation completed but stopped unconfigured sing-box service failed",
		"disable_service_after_install": "Installed but disabled unconfigured sing-box service failed",
		"restore_service_state":         "Installation completed but restored to original sing-box service failed",
		"create_config_directory":       "Failed to create remote sing-box configuration directory",
		"create_server_temp":            "Failed to create a remote server temporary configuration",
		"create_client_temp":            "Failed to create remote client temporary configuration",
		"create_marker_temp":            "Failed to create remote Ackwrap management tag",
		"backup_marker":                 "Backup of remote Ackwrap management tag failed",
		"decode_server_config":          "Failed to write to remote server temporary configuration",
		"decode_client_config":          "Writing to remote client temporary configuration failed",
		"server_config_invalid":         "The generated service-end configuration was not verified by sing-box",
		"client_config_invalid":         "The generated client configuration was not verified by sing-box",
		"backup_existing_config":        "Backup Remote Configuration Failed",
		"config_ownership":              "Failed to set remote sing-box configuration owner",
		"config_permissions":            "Failed to set remote sing-box configuration privileges",
		"apply_config":                  "Writing to remote sing-box configuration failed",
		"fingerprint_applied_config":    "Calculating remote sing-box configuration failed, original configuration restored",
		"write_marker":                  "Writing to remote Ackwrap management tag failed, original configuration restored",
		"marker_permissions":            "Failed to set remote Ackwrap administration tag privileges, original configuration restored",
		"apply_marker":                  "Application of remote Ackwrap management tag failed, original configuration restored",
		"enable_service":                "Setup sing-box startup failed, original configuration restored",
		"restart_service":               "Starting sing-box service failed, original configuration restored",
		"service_inactive":              "sing-box not kept running after startup, original configuration restored",
		"interrupted":                   "sing-box deployment cancelled, remote configuration and service status restored",
		"rollback_failed":               "sing-box deployment failed and automatic rollback was incomplete. Check the remote configuration and service status manually now",
	}
	message := messages[step]
	if message == "" {
		message = "Remote sing-box deployment step failed"
	}
	return &SSHServiceError{Code: "SSH_SINGBOX_DEPLOY_FAILED", Message: message, Details: map[string]interface{}{"step": monitorText(step)}, Cause: cause}
}
