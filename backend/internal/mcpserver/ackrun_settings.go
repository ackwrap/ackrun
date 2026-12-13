package mcpserver

import (
	"net/http"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/ackwrap/ackrun/internal/model"
)

func registerSettingsTools(s *mcp.Server, api *apiExecutor) {
	fixedTool(s, api, "get_general_settings", "Read General Settings.", http.MethodGet, "/settings/general")
	bodyTool[model.GeneralSettingsRequest](s, api, "set_general_settings", "Only send changed general settings. Omit device_protection_enabled. Protection changes require confirmation in the management panel.", http.MethodPut, "/settings/general")
	fixedTool(s, api, "get_inbound_mode", "Read TUN/Mixed run mode.", http.MethodGet, "/settings/inbound-mode")
	bodyTool[struct {
		Mode string `json:"mode" jsonschema:"tun, mixed, or tun_mixed"`
	}](s, api, "set_inbound_mode", "Sets the running mode; rejecting an impermissible switch while running according to the existing rules.", http.MethodPut, "/settings/inbound-mode")
	fixedTool(s, api, "get_proxy_mode", "Read the rules, global or direct agency mode.", http.MethodGet, "/settings/proxy-mode")
	bodyTool[struct {
		Mode string `json:"mode" jsonschema:"rule, global, or direct"`
	}](s, api, "set_proxy_mode", "Set proxy mode.", http.MethodPut, "/settings/proxy-mode")
	fixedTool(s, api, "get_mixed_auth", "Read Mixed authentication username, password hidden.", http.MethodGet, "/settings/mixed-inbound")
	bodyTool[model.MixedInboundSettings](s, api, "set_mixed_auth", "Sets the Mixed authentication, both usernames and passwords to close the authentication.", http.MethodPut, "/settings/mixed-inbound")
	fixedTool(s, api, "get_log_settings", "Read core log settings.", http.MethodGet, "/settings/log")
	bodyTool[model.LogSettings](s, api, "set_log_settings", "Modify Core Log Settings.", http.MethodPut, "/settings/log")
	fixedTool(s, api, "get_ntp_settings", "Read NTP settings.", http.MethodGet, "/settings/ntp")
	bodyTool[model.NTPSettings](s, api, "set_ntp_settings", "Modify NTP Settings.", http.MethodPut, "/settings/ntp")
	fixedTool(s, api, "get_connectivity_settings", "Read automatic velocity URLs and cycles.", http.MethodGet, "/settings/connectivity")
	bodyTool[model.ConnectivitySettings](s, api, "set_connectivity_settings", "Modify auto-speed settings.", http.MethodPut, "/settings/connectivity")
	fixedTool(s, api, "get_traffic_bypass", "Read the traffic exclusion rules.", http.MethodGet, "/settings/traffic-bypass")
	bodyTool[struct {
		Rules []model.TrafficBypassRule `json:"rules"`
	}](s, api, "set_traffic_bypass", "Save all traffic exclusions. Protected interface changes must be confirmed in the management panel.", http.MethodPut, "/settings/traffic-bypass")
	fixedTool(s, api, "get_experimental_settings", "Read experimental settings, Clash API hides.", http.MethodGet, "/settings/experimental")
	bodyTool[model.ExperimentalSettings](s, api, "set_experimental_settings", "Save complete experimental settings; read and keep the remaining fields first. Read results do not contain Clash API Secret, save external panel authentications by providing explicitly existing secret, empty values clear.", http.MethodPut, "/settings/experimental")
	fixedTool(s, api, "get_update_settings", "Read updated download settings.", http.MethodGet, "/settings/update")
	bodyTool[model.UpdateSettings](s, api, "set_update_settings", "Modify Update Download Settings.", http.MethodPut, "/settings/update")
	fixedTool(s, api, "list_node_filters", "Lists the nodal filter rules used for subscriptions and local imports.", http.MethodGet, "/settings/node-filters")
	bodyTool[model.NodeFilterRequest](s, api, "create_node_filter", "Add node filter rules, use Go regular expression.", http.MethodPost, "/settings/node-filters")
	updateTool[model.NodeFilterRequest](s, api, "update_node_filter", "Modify node filtering rules.", "/settings/node-filters/:id")
	idTool(s, api, "delete_node_filter", "Remove node filtering rules.", http.MethodDelete, "/settings/node-filters/:id")
}
