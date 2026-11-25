package service

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/netip"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/geoquery"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/traceroute"
)

var ErrNodeExitIPInvalid = errors.New("invalid node exit IP request")

type nodeExitIPProbe func(ctx context.Context, expectedTag, uid string, ipv6 bool) (net.IP, error)

func (svc *NodeService) SetCoreExitIPProbe(probe nodeExitIPProbe) {
	svc.probeExitIP = probe
}

type nodeExitIPFailure struct {
	details model.NodeExitIPErrorDetails
	message string
	cause   error
}

func (e *nodeExitIPFailure) Error() string {
	return e.message
}

func (e *nodeExitIPFailure) Unwrap() error {
	return e.cause
}

func newNodeExitIPFailure(stage string, reason string, message string, coreStatus int, upstreamStatus int, cause error) error {
	return &nodeExitIPFailure{
		details: model.NodeExitIPErrorDetails{
			Stage: stage, Reason: reason, CoreStatus: coreStatus, UpstreamStatus: upstreamStatus,
		},
		message: message,
		cause:   cause,
	}
}

func ExitIPFailureDetails(err error) *model.NodeExitIPErrorDetails {
	var failure *nodeExitIPFailure
	if !errors.As(err, &failure) {
		return nil
	}
	details := failure.details
	return &details
}

func (svc *NodeService) ExitIP(ctx context.Context, uid string, geoProvider string) (result *model.NodeExitIPResponse, returnErr error) {
	logUID := "unknown"
	defer func() {
		if returnErr == nil {
			return
		}
		details := ExitIPFailureDetails(returnErr)
		if details == nil {
			logging.Error("node.exit_ip", "exit IP check failed uid=%s reason=unclassified", logUID)
			return
		}
		logging.Error(
			"node.exit_ip",
			"exit IP check failed uid=%s stage=%s reason=%s core_status=%d upstream_status=%d",
			logUID, details.Stage, details.Reason, details.CoreStatus, details.UpstreamStatus,
		)
	}()
	resolvedProvider, err := svc.resolveNodeGeoProvider(geoProvider)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrNodeExitIPInvalid, err)
	}
	nodes, err := svc.store.ListNodesByUIDs([]string{uid})
	if err != nil {
		return nil, err
	}
	if len(nodes) == 0 {
		return nil, ErrNodeNotFound
	}
	node := nodes[0]
	logUID = node.UID
	logging.Info("node.exit_ip", "checking exit IP uid=%s", logUID)
	if !node.Enabled {
		return nil, errors.New("节点未启用，无法载入活动配置")
	}
	lookupCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	nodeIP, err := traceroute.ResolveTarget(lookupCtx, node.Server)
	if err != nil {
		reason := "dns_resolution"
		message := "节点地址解析失败，请检查节点域名和 DNS 设置"
		if isNodeExitIPTimeout(err) {
			reason = "timeout"
			message = "节点地址解析超时，请检查 DNS 和网络连接"
		}
		return nil, newNodeExitIPFailure("node_resolution", reason, message, 0, 0, err)
	}
	resolution := "literal"
	if net.ParseIP(strings.TrimSpace(node.Server)) == nil {
		resolution = "alidns_doh"
	}

	enabledNodes, err := svc.store.ListEnabledNodes()
	if err != nil {
		return nil, err
	}
	selectedTag := buildNodeOutboundTags(enabledNodes)[node.UID]
	if selectedTag == "" {
		return nil, errors.New("节点未载入活动配置")
	}
	if svc.probeExitIP == nil {
		return nil, nodeExitIPCoreUnavailable(errCoreRuntimeUnavailable)
	}

	exitIP, err := svc.probeExitIP(lookupCtx, selectedTag, node.UID, nodeIP.To4() == nil)
	if err != nil {
		return nil, fmt.Errorf("通过节点查询出口 IP 失败: %w", err)
	}
	matched := nodeIP.Equal(exitIP)
	response := &model.NodeExitIPResponse{
		UID: node.UID, NodeName: node.Name, NodeIP: nodeIP.String(), ExitIP: exitIP.String(),
		Matched: matched, Resolution: resolution, GeoProvider: resolvedProvider.Key,
	}
	if resolvedProvider.Key != traceroute.DefaultGeoProvider {
		geoCtx, geoCancel := context.WithTimeout(ctx, 10*time.Second)
		geo, geoErr := resolvedProvider.lookup(geoCtx, exitIP)
		geoCancel()
		if geoErr != nil {
			logging.Info("node.exit_ip", "online Geo lookup failed, trying local fallback uid=%s provider=%s", node.UID, resolvedProvider.Key)
			localGeo, localErr := svc.lookupLocalExitGeo(exitIP)
			if localErr != nil {
				response.GeoError = fmt.Sprintf("%s；%v", onlineGeoErrorMessage(geoErr), localErr)
			} else {
				response.Geo = convertTracerouteGeo(localGeo)
				logging.Info("node.exit_ip", "local Geo fallback succeeded uid=%s provider=%s", node.UID, resolvedProvider.Key)
			}
		} else {
			response.Geo = convertTracerouteGeo(geo)
		}
	}
	logging.Info("node.exit_ip", "exit IP check completed uid=%s matched=%v geo_provider=%s geo_success=%v", node.UID, matched, resolvedProvider.Key, response.Geo != nil)
	return response, nil
}

func (svc *NodeService) lookupLocalExitGeo(ip net.IP) (traceroute.GeoData, error) {
	if svc.localGeoLookup != nil {
		return svc.localGeoLookup(ip)
	}
	assets, err := svc.store.ListGeoAssets()
	if err != nil {
		return traceroute.GeoData{}, errors.New("读取本地 GeoIP 状态失败")
	}
	for _, asset := range assets {
		if asset.Type != "geoip" || strings.TrimSpace(asset.LocalPath) == "" {
			continue
		}
		reader, err := geoquery.OpenGeoIP(asset.LocalPath)
		if err != nil {
			return traceroute.GeoData{}, errors.New("本地 GeoIP 数据库无法读取，请重新同步")
		}
		address, parseErr := netip.ParseAddr(ip.String())
		if parseErr != nil {
			reader.Close()
			return traceroute.GeoData{}, errors.New("本地 GeoIP 查询地址无效")
		}
		countryCode := reader.Lookup(address.Unmap())
		reader.Close()
		if countryCode == "unknown" {
			return traceroute.GeoData{}, errors.New("本地 GeoIP 数据库未匹配到归属")
		}
		source := "geoip.db（本地回退）"
		if asset.Source == model.GeoSourceLoyalsoldier {
			source = "Loyalsoldier GeoIP（本地回退）"
		}
		return traceroute.GeoDataFromCountryCode(countryCode, source), nil
	}
	return traceroute.GeoData{}, errors.New("本地 GeoIP 数据库不可用，请先在规则管理中同步 GeoIP")
}

func onlineGeoErrorMessage(err error) string {
	if errors.Is(err, context.DeadlineExceeded) {
		return "在线 Geo 查询超时"
	}
	var networkError net.Error
	if errors.As(err, &networkError) && networkError.Timeout() {
		return "在线 Geo 查询超时"
	}
	return "在线 Geo 查询失败"
}

func describeCoreExitIPFailure(stage string, reason string, coreStatus int, upstreamStatus int) error {
	if coreStatus == http.StatusGatewayTimeout {
		return newNodeExitIPFailure("timeout", "timeout", "sing-box 出口 IP 检测超时", coreStatus, 0, nil)
	}
	stage = normalizeNodeExitIPStage(stage)
	reason, message := describeNodeExitIPReason(stage, reason, upstreamStatus)
	return newNodeExitIPFailure(stage, reason, message, coreStatus, upstreamStatus, nil)
}

func normalizeNodeExitIPStage(stage string) string {
	switch stage {
	case "outbound_connect", "http_status", "read_response", "response_too_large", "invalid_response", "address_family", "timeout":
		return stage
	default:
		return "unknown"
	}
}

func describeNodeExitIPReason(stage string, reason string, upstreamStatus int) (string, string) {
	switch reason {
	case "dns_resolution":
		return reason, "目标节点无法解析所需域名，请检查节点 DNS 和网络设置"
	case "tls_certificate":
		return reason, "目标节点连接出口 IP 服务时 TLS 证书校验失败，请检查系统时间和证书链"
	case "tls_handshake":
		return reason, "目标节点连接出口 IP 服务时 TLS 握手失败，可能存在协议干扰或 TLS 不兼容"
	case "connection_refused":
		return reason, "目标节点的连接被远端拒绝"
	case "network_unreachable":
		return reason, "目标节点返回网络不可达或无可用路由"
	case "connection_reset":
		return reason, "目标节点的连接被远端重置"
	case "connection_closed":
		return reason, "目标节点的连接被意外关闭"
	case "outbound_authentication":
		return reason, "目标节点认证失败，请检查节点凭据和协议参数"
	case "protocol_handshake":
		return reason, "目标节点协议握手失败，请检查节点协议参数"
	case "timeout":
		return reason, "目标节点出口 IP 检测超时"
	case "upstream_http_status":
		if upstreamStatus >= 100 && upstreamStatus <= 599 {
			return reason, fmt.Sprintf("出口 IP 服务通过该节点返回 HTTP %d", upstreamStatus)
		}
		return reason, "出口 IP 服务通过该节点返回异常 HTTP 状态"
	case "read_response":
		return reason, "读取出口 IP 服务响应失败"
	case "response_too_large":
		return reason, "出口 IP 服务响应超过大小限制"
	case "invalid_response":
		return reason, "出口 IP 服务响应格式无效，未找到有效 IP"
	case "address_family":
		return reason, "出口 IP 服务返回的 IPv4/IPv6 地址族与节点不一致"
	case "connection_failed":
		return reason, "目标节点无法连接出口 IP 服务，核心未识别出更具体的网络错误"
	}
	switch stage {
	case "http_status":
		return "upstream_http_status", "出口 IP 服务通过该节点返回异常 HTTP 状态"
	case "read_response", "response_too_large", "invalid_response", "address_family":
		return describeNodeExitIPReason(stage, stage, upstreamStatus)
	case "timeout":
		return "timeout", "目标节点出口 IP 检测超时"
	default:
		return "connection_failed", "sing-box 无法通过目标节点访问出口 IP 服务，当前核心未返回具体原因"
	}
}

func nodeExitIPCoreUnavailable(cause error) error {
	return newNodeExitIPFailure("core_api", "core_unavailable", cause.Error(), 0, 0, cause)
}

func isNodeExitIPTimeout(err error) bool {
	if errors.Is(err, context.DeadlineExceeded) {
		return true
	}
	var networkError net.Error
	return errors.As(err, &networkError) && networkError.Timeout()
}
