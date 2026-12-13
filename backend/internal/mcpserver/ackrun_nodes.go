package mcpserver

import (
	"errors"
	"net/http"
	"strings"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/ackwrap/ackrun/internal/model"
)

func registerNodeTools(s *mcp.Server, api *apiExecutor) {
	fixedTool(s, api, "list_subscriptions", "Lists subscriptions, nodes, quantities and synchronised results; subscription links are sensitive data.", http.MethodGet, "/subscriptions")
	fixedTool(s, api, "list_subscription_user_agents", "List supported subscriptions", http.MethodGet, "/subscriptions/user-agents")
	bodyTool[model.SubscriptionRequest](s, api, "create_subscription", "Add new subscriptions and step-syncs, and automatically create nodes by geographical location after completion.", http.MethodPost, "/subscriptions")
	addAPITool(s, api, "update_subscription", "Omit url to preserve the redacted source and unspecified metadata. Only full access can submit a URL with the complete configuration. A changed URL triggers sync.", http.MethodPut, false, func(input struct {
		ID     int64                           `json:"id"`
		Config model.SubscriptionUpdateRequest `json:"config"`
	}) (apiCall, error) {
		if input.Config.URL != nil && api.policy.AccessMode != model.MCPAccessModeFull {
			return apiCall{}, errors.New("updating a subscription URL requires full access; omit url to edit metadata")
		}
		path, err := idPath("/subscriptions/:id", input.ID)
		return apiCall{path: path, body: input.Config}, err
	})
	idTool(s, api, "delete_subscription", "Delete Subscriptions and Associated Nodes.", http.MethodDelete, "/subscriptions/:id")
	idTool(s, api, "sync_subscription", "Synchronise Subscriptions; returns the Subscriptions are started without synchronizing finished; search results are used with list_subscriptions.", http.MethodPost, "/subscriptions/:id/sync")
	fixedTool(s, api, "sync_all_subscriptions", "Sync all external subscriptions, skip local manual nodes.", http.MethodPost, "/subscriptions/sync")
	queryTool[struct {
		SubscriptionID int64  `json:"subscription_id,omitempty"`
		Keyword        string `json:"keyword,omitempty"`
		Type           string `json:"type,omitempty"`
		Status         string `json:"status,omitempty"`
		Enabled        *bool  `json:"enabled,omitempty"`
		Preferred      *bool  `json:"preferred,omitempty"`
		Limit          int    `json:"limit,omitempty"`
		Offset         int    `json:"offset,omitempty"`
	}](s, api, "list_nodes", "Page break query node, default 50; does not return raw/ Raw_json evidence.", "/nodes")
	fixedTool(s, api, "get_node_facets", "Number of protocols and subscriptions to read all nodes.", http.MethodGet, "/nodes/facets")
	addAPITool(s, api, "preview_node_import", "Preview URI, Clash YamL or sing-box JSON import, no node saved.", http.MethodPost, true, func(input model.NodeImportRequest) (apiCall, error) {
		return apiCall{path: "/nodes/import/preview", body: input}, nil
	})
	bodyTool[model.NodeImportRequest](s, api, "import_nodes", "Import local nodes, add or update them by stable UID; apply node filtering and auto-geographical grouping.", http.MethodPost, "/nodes/import")
	idTool(s, api, "share_node", "Export the full connection of the specified node, URI, which contains a certificate and is called only when the user requests sharing.", http.MethodGet, "/nodes/:id/share")
	for _, field := range []string{"enabled", "preferred"} {
		addAPITool(s, api, "set_node_"+field, "Set node "+field+" by UID. Include id to distinguish subscriptions.", http.MethodPut, false, func(input struct {
			ID    int64  `json:"id,omitempty"`
			UID   string `json:"uid"`
			Value bool   `json:"value"`
		}) (apiCall, error) {
			if input.UID == "" || strings.IndexFunc(input.UID, func(r rune) bool {
				return !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '_' || r == '-')
			}) >= 0 {
				return apiCall{}, errors.New("Invalid Node UID")
			}
			return apiCall{path: "/nodes/" + input.UID + "/" + field, body: model.NodeToggleRequest{ID: input.ID, Value: input.Value}}, nil
		})
	}
	bodyTool[model.NodeUIDsRequest](s, api, "test_nodes", "Execute the existing speed measurement process and save the results for the specified UID node.", http.MethodPost, "/nodes/tcping")
	bodyTool[model.NodeWriteRequest](s, api, "delete_nodes", "Delete nodes by ids or unambiguous uids.", http.MethodPost, "/nodes/batch-delete")
	bodyTool[model.NodeWriteRequest](s, api, "add_node_emoji", "Add geographical emoji to nodes by ids or unambiguous uids.", http.MethodPost, "/nodes/add-emoji")
	bodyTool[model.NodeBatchRenameRequest](s, api, "rename_nodes", "Rename nodes in the supplied order of ids or unambiguous uids.", http.MethodPost, "/nodes/batch-rename")

	fixedTool(s, api, "list_node_groups", "List the nodes grouping and matching nodes.", http.MethodGet, "/node-groups")
	idTool(s, api, "get_node_group", "Read Node Group Configuration.", http.MethodGet, "/node-groups/:id")
	bodyTool[model.NodeGroupRequest](s, api, "create_node_group", "Create nodes grouping; common groups filter nodes using keywords.", http.MethodPost, "/node-groups")
	updateTool[model.NodeGroupRequest](s, api, "update_node_group", "Modify Nodes Grouping.", "/node-groups/:id")
	idTool(s, api, "delete_node_group", "Remove Node Grouping, with Internal Group Protected.", http.MethodDelete, "/node-groups/:id")
	orderTool(s, api, "reorder_node_groups", "Group the nodes in the order of given full IDs.", "/node-groups/reorder")
	bodyTool[model.NodeGroupQuickSetupRequest](s, api, "group_nodes_by_region", "Call existing smart rapid configurations and create geographical nodes.", http.MethodPost, "/node-groups/quick-setup")

	fixedTool(s, api, "list_node_entries", "Lists the proxy entry to the fixed point, without returning the password.", http.MethodGet, "/advanced/node-exposures")
	bodyTool[model.NodeExposureRequest](s, api, "create_node_entry", "Create node entrance, allocate Mixed port to node.", http.MethodPost, "/advanced/node-exposures")
	updateTool[model.NodeExposureRequest](s, api, "update_node_entry", "Modify node entrance.", "/advanced/node-exposures/:id")
	idTool(s, api, "delete_node_entry", "Remove the node entrance.", http.MethodDelete, "/advanced/node-exposures/:id")
	idTool(s, api, "share_node_entry", "Export-entry proxy links, including authentication documents, only call when the user requests copying or sharing.", http.MethodGet, "/advanced/node-exposures/:id/share")
}
