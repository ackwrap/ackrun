package mcpserver

import (
	"net/http"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/ackwrap/ackrun/internal/model"
)

func registerDNSTools(s *mcp.Server, api *apiExecutor) {
	fixedTool(s, api, "list_dns_servers", "Listing DNS Servers.", http.MethodGet, "/dns/servers")
	idTool(s, api, "get_dns_server", "Read DNS server configuration.", http.MethodGet, "/dns/servers/:id")
	bodyTool[model.DNSServerRequest](s, api, "create_dns_server", "Add DNS server.", http.MethodPost, "/dns/servers")
	updateTool[model.DNSServerRequest](s, api, "update_dns_server", "Modify DNS server.", "/dns/servers/:id")
	idTool(s, api, "delete_dns_server", "Delete the DNS server.", http.MethodDelete, "/dns/servers/:id")
	orderTool(s, api, "reorder_dns_servers", "Sort DNS servers in full ID order.", "/dns/servers/reorder")
	fixedTool(s, api, "list_dns_hosts", "Lists the fixed domain name resolution.", http.MethodGet, "/dns/hosts")
	idTool(s, api, "get_dns_host", "Read fixed domain parsing configuration.", http.MethodGet, "/dns/hosts/:id")
	bodyTool[model.DNSHostRequest](s, api, "create_dns_host", "Add a fixed domain parsing.", http.MethodPost, "/dns/hosts")
	updateTool[model.DNSHostRequest](s, api, "update_dns_host", "Modify fixed domain name resolution.", "/dns/hosts/:id")
	idTool(s, api, "delete_dns_host", "Delete fixed domain parsing.", http.MethodDelete, "/dns/hosts/:id")
	fixedTool(s, api, "list_dns_rules", "Listing DNS diversion rules.", http.MethodGet, "/dns/rules")
	idTool(s, api, "get_dns_rule", "Read the DNS diversion rule.", http.MethodGet, "/dns/rules/:id")
	bodyTool[model.DNSRuleRequest](s, api, "create_dns_rule", "Add DNS Diversion Rule.", http.MethodPost, "/dns/rules")
	updateTool[model.DNSRuleRequest](s, api, "update_dns_rule", "Modify DNS Diversion Rule.", "/dns/rules/:id")
	idTool(s, api, "delete_dns_rule", "Delete DNS Shunt.", http.MethodDelete, "/dns/rules/:id")
	orderTool(s, api, "reorder_dns_rules", "Order DNS diversion in full ID order.", "/dns/rules/reorder")
	fixedTool(s, api, "get_dns_global", "Read DNS global configuration.", http.MethodGet, "/dns/global")
	bodyTool[model.DNSGlobalSettings](s, api, "set_dns_global", "Save DNS global configuration; read existing values and keep irrelevant fields first.", http.MethodPut, "/dns/global")
}
