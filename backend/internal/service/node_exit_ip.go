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

type nodeExitIPProbe func(ctx context.Context, node model.Node, ipv6 bool) (net.IP, error)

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
	lookupCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	nodeIP, err := traceroute.ResolveTarget(lookupCtx, node.Server)
	if err != nil {
		reason := "dns_resolution"
		message := "The node address resolution failed. Check the node domain name and DNS settings"
		if isNodeExitIPTimeout(err) {
			reason = "timeout"
			message = "Node Address Parsing Timeout, check DNS and Network Connection"
		}
		return nil, newNodeExitIPFailure("node_resolution", reason, message, 0, 0, err)
	}
	resolution := "literal"
	if net.ParseIP(strings.TrimSpace(node.Server)) == nil {
		resolution = "alidns_doh"
	}

	if svc.probeExitIP == nil {
		return nil, nodeExitIPCoreUnavailable(errCoreRuntimeUnavailable)
	}

	exitIP, err := svc.probeExitIP(lookupCtx, node, nodeIP.To4() == nil)
	if err != nil {
		return nil, fmt.Errorf("Could not look up the exit IP through the node: %w", err)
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
		return traceroute.GeoData{}, errors.New("Failed to read local GeoIP status")
	}
	for _, asset := range assets {
		if asset.Type != "geoip" || strings.TrimSpace(asset.LocalPath) == "" {
			continue
		}
		reader, err := geoquery.OpenGeoIP(asset.LocalPath)
		if err != nil {
			return traceroute.GeoData{}, errors.New("Local GeoIP database not readable, please resynchronise")
		}
		address, parseErr := netip.ParseAddr(ip.String())
		if parseErr != nil {
			reader.Close()
			return traceroute.GeoData{}, errors.New("Invalid local GeoIP query address")
		}
		countryCode := reader.Lookup(address.Unmap())
		reader.Close()
		if countryCode == "unknown" {
			return traceroute.GeoData{}, errors.New("Local GeoIP database does not match attribution")
		}
		source := "(local retreat)"
		if asset.Source == model.GeoSourceLoyalsoldier {
			source = "Loyalsoldier GeoIP (local fallback)"
		}
		return traceroute.GeoDataFromCountryCode(countryCode, source), nil
	}
	return traceroute.GeoData{}, errors.New("Local GeoIP database is not available, please sync it with the rule management")
}

func onlineGeoErrorMessage(err error) string {
	if errors.Is(err, context.DeadlineExceeded) {
		return "Online Geo queries timed out"
	}
	var networkError net.Error
	if errors.As(err, &networkError) && networkError.Timeout() {
		return "Online Geo queries timed out"
	}
	return "Online Geo query failed"
}

func describeCoreExitIPFailure(stage string, reason string, coreStatus int, upstreamStatus int) error {
	if coreStatus == http.StatusGatewayTimeout {
		return newNodeExitIPFailure("timeout", "timeout", "sing-box exit IP check timed out", coreStatus, 0, nil)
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
		return reason, "The target node cannot resolve the required domain name. Please check the node DNS and the network settings"
	case "tls_certificate":
		return reason, "Check system time and certificate chain when target node connects to export IP service"
	case "tls_handshake":
		return reason, "TLS handshake failed when the node connected to the exit IP service. Check for protocol interference or TLS incompatibility"
	case "connection_refused":
		return reason, "The connection to the target node was rejected at a remote end"
	case "network_unreachable":
		return reason, "Target node returned to network unreachable or no available route"
	case "connection_reset":
		return reason, "The connection to the target node has been reset at a remote end"
	case "connection_closed":
		return reason, "The connection to the target node was unexpectedly closed"
	case "outbound_authentication":
		return reason, "Target node authentication failed, check the node certificate and protocol parameters"
	case "protocol_handshake":
		return reason, "Target node protocol handshake failed. Check the node protocol parameters"
	case "timeout":
		return reason, "The node exit IP check timed out"
	case "upstream_http_status":
		if upstreamStatus >= 100 && upstreamStatus <= 599 {
			return reason, fmt.Sprintf("The exit IP service returned HTTP %d through this node", upstreamStatus)
		}
		return reason, "Export IP service returns abnormal HTTP status by this node"
	case "read_response":
		return reason, "Failed to read export IP service response"
	case "response_too_large":
		return reason, "Export IP service response exceeding size limit"
	case "invalid_response":
		return reason, "The exit IP service returned an invalid response format without a valid IP address"
	case "address_family":
		return reason, "The exit IP service returned an address family that differs from the node's requested family"
	case "connection_failed":
		return reason, "The target node cannot connect to the export IP service, the core does not recognize more specific network errors"
	}
	switch stage {
	case "http_status":
		return "upstream_http_status", "Export IP service returns abnormal HTTP status by this node"
	case "read_response", "response_too_large", "invalid_response", "address_family":
		return describeNodeExitIPReason(stage, stage, upstreamStatus)
	case "timeout":
		return "timeout", "The node exit IP check timed out"
	default:
		return "connection_failed", "sing-box cannot access export IP services via target node, the current core does not return for specific reasons"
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
