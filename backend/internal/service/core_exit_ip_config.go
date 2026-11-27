package service

import (
	"encoding/json"
	"fmt"
	"strings"

	"github.com/ackwrap/ackrun/internal/model"
)

func (s *ConfigGeneratorService) exitIPProbeConfig(target model.Node) ([]byte, string, error) {
	release := s.store.HoldConfigSnapshot()
	defer release()

	nodes, err := s.exitIPProbeNodes(target)
	if err != nil {
		return nil, "", err
	}
	tags := buildNodeOutboundTags(nodes)
	explicitResolvers := make([]string, 0, len(nodes))
	outbounds := []any{
		map[string]any{"type": "direct", "tag": "direct"},
		map[string]any{"type": "block", "tag": "block"},
	}
	var endpoints []any
	for _, node := range nodes {
		tag := tags[node.UID]
		var config map[string]any
		if node.Type == "wireguard" {
			config, err = s.generateWireGuardEndpoint(&node, tag, nil)
			if err != nil {
				return nil, "", err
			}
			// Probe in user space and let WireGuard pick its own UDP port.
			delete(config, "system")
			delete(config, "listen_port")
			endpoints = append(endpoints, config)
		} else {
			config, err = s.generateNodeOutbound(&node, tag, nil)
			if err != nil {
				return nil, "", err
			}
			outbounds = append(outbounds, config)
		}
		switch resolver := config["domain_resolver"].(type) {
		case string:
			explicitResolvers = append(explicitResolvers, resolver)
		case map[string]any:
			explicitResolvers = append(explicitResolvers, firstStringValue(resolver, "server"))
		}
	}
	outbounds, err = applySubscriptionNodeChains(nodes, tags, outbounds, endpoints)
	if err != nil {
		return nil, "", err
	}
	for _, entries := range [][]any{outbounds, endpoints} {
		for _, entry := range entries {
			options := entry.(map[string]any)
			if options["detour"] == "direct" {
				// sing-box expects no detour for an unconfigured direct dial.
				delete(options, "detour")
			}
		}
	}
	dns, resolver, err := s.exitIPProbeDNS(explicitResolvers)
	if err != nil {
		return nil, "", err
	}
	config := map[string]any{
		"outbounds": outbounds,
		"dns":       dns,
		"route":     map[string]any{"final": "block", "default_domain_resolver": resolver},
	}
	if len(endpoints) > 0 {
		config["endpoints"] = endpoints
	}
	encoded, err := json.Marshal(config)
	return encoded, tags[target.UID], err
}

func (s *ConfigGeneratorService) exitIPProbeNodes(target model.Node) ([]model.Node, error) {
	nodes := []model.Node{target}
	included := map[string]bool{target.UID: true}
	var subscriptionNodes map[string]model.Node
	for index := 0; index < len(nodes); index++ {
		var options map[string]any
		if err := json.Unmarshal([]byte(nodes[index].RawJSON), &options); err != nil || options == nil {
			return nil, fmt.Errorf("The detection node configuration is invalid")
		}
		chain, err := model.DecodeNodeChain(options)
		if err != nil {
			return nil, err
		}
		if chain == nil {
			continue
		}
		refs := []string{chain.Detour}
		for _, group := range chain.Groups {
			refs = append(refs, group.Outbounds...)
		}
		for _, ref := range refs {
			uid, isNode := strings.CutPrefix(ref, model.NodeChainNodePrefix)
			if !isNode || included[uid] {
				continue
			}
			if subscriptionNodes == nil {
				siblings, err := s.store.ListNodesBySubscription(target.SubscriptionID)
				if err != nil {
					return nil, err
				}
				subscriptionNodes = make(map[string]model.Node, len(siblings))
				for _, node := range siblings {
					subscriptionNodes[node.UID] = node
				}
			}
			node, ok := subscriptionNodes[uid]
			if !ok {
				return nil, fmt.Errorf("The upstream proxy for the probe node does not exist")
			}
			included[uid] = true
			nodes = append(nodes, node)
		}
	}
	return nodes, nil
}

func (s *ConfigGeneratorService) exitIPProbeDNS(explicitResolvers []string) (map[string]any, map[string]any, error) {
	settings, err := s.effectiveDNSGlobalSettings()
	if err != nil {
		return nil, nil, err
	}
	servers, err := s.store.ListDNSServers()
	if err != nil {
		return nil, nil, err
	}
	available := make(map[string]model.DNSServer, len(servers)+1)
	tags := make(map[string]bool, len(servers))
	for _, server := range servers {
		tags[server.Tag] = true
		if server.Enabled && server.ServerType != "fakeip" {
			available[server.Tag] = server
		}
	}
	bootstrap := ""
	if settings.Enabled {
		bootstrap = selectDNSBootstrapTag(servers)
	}
	if bootstrap == "" {
		bootstrap = uniqueDNSServerTag("ackwrap-bootstrap-local", tags)
		available[bootstrap] = model.DNSServer{Tag: bootstrap, ServerType: "local"}
	}
	var probeServers []map[string]any
	selected := make(map[string]bool, len(explicitResolvers)+1)
	var addServer func(string) error
	addServer = func(tag string) error {
		if tag == "" || selected[tag] {
			return nil
		}
		server, ok := available[tag]
		if !ok {
			return fmt.Errorf("The DNS server specified by the detection node is not available")
		}
		config, err := generateDNSServerConfig(server, bootstrap, servers)
		if err != nil {
			return err
		}
		selected[tag] = true
		if resolver, ok := config["domain_resolver"].(string); ok {
			if err := addServer(resolver); err != nil {
				return err
			}
		}
		probeServers = append(probeServers, config)
		return nil
	}
	if err := addServer(bootstrap); err != nil {
		return nil, nil, err
	}
	for _, tag := range explicitResolvers {
		if err := addServer(tag); err != nil {
			return nil, nil, err
		}
	}
	resolver := map[string]any{"server": bootstrap}
	if settings.Enabled && settings.ClientSubnet != "" {
		resolver["client_subnet"] = settings.ClientSubnet
	}
	dns := map[string]any{"servers": probeServers, "final": bootstrap, "disable_cache": true}
	return dns, resolver, nil
}
