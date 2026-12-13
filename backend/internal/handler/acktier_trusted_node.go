package handler

import (
	"bytes"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/service"
	"github.com/ackwrap/acktier/pkg/trustednode"
	"github.com/ackwrap/acktier/pkg/types"
	"github.com/gin-gonic/gin"
)

const trustedNodePolicyRequestLimit = 512*1024 + 4096

type AckTierTrustedNodeHandler struct {
	node *service.AckTierTrustedNodeService
}

func NewAckTierTrustedNodeHandler(node *service.AckTierTrustedNodeService) *AckTierTrustedNodeHandler {
	return &AckTierTrustedNodeHandler{node: node}
}

func (h *AckTierTrustedNodeHandler) Status(c *gin.Context) {
	if h.node == nil {
		c.JSON(http.StatusOK, gin.H{"supported": false, "paired": false})
		return
	}
	status, err := h.node.Status()
	if err != nil {
		writeAckTierError(c, http.StatusInternalServerError, "ACKTIER_TRUSTED_NODE_FAILED", "Could not read the local trusted node state")
		return
	}
	var trust json.RawMessage
	if status.TrustJSON != "" {
		trust = json.RawMessage(status.TrustJSON)
	}
	c.JSON(http.StatusOK, gin.H{
		"supported": true, "paired": status.Paired,
		"versionText": status.VersionText, "expiresAt": status.ExpiresAt,
		"serverUrl": status.CenterURL, "policy": status.Policy,
		"trust": trust,
	})
}

func (h *AckTierTrustedNodeHandler) Pair(c *gin.Context) {
	var req struct {
		ServerURL string `json:"serverUrl"`
		Code      string `json:"code"`
	}
	if !bindTrustedNodeJSON(c, 4096, &req) {
		return
	}
	err := h.node.Pair(c.Request.Context(), req.ServerURL, req.Code)
	writeTrustedNodeAction(c, err, "Could not pair this trusted node. Check the center address, trust settings, and pairing code.")
}

func (h *AckTierTrustedNodeHandler) Publish(c *gin.Context) {
	var req struct {
		Policy          json.RawMessage `json:"policy"`
		ValidFor        string          `json:"validFor"`
		ExpectedVersion string          `json:"expectedVersion"`
	}
	if !bindTrustedNodeJSON(c, trustedNodePolicyRequestLimit, &req) {
		return
	}
	ttl, validTTL := trustedNodeTTL(req.ValidFor)
	version, err := strconv.ParseUint(req.ExpectedVersion, 10, 64)
	if err != nil || version == 0 || !validTTL || !isPolicyObject(req.Policy) {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "A policy object, active version, and valid duration are required")
		return
	}
	err = h.node.Publish(c.Request.Context(), req.Policy, ttl, version)
	writeTrustedNodeAction(c, err, "Could not publish the signed policy. Refresh the active version and check the policy before retrying.")
}

func (h *AckTierTrustedNodeHandler) PrepareMember(c *gin.Context) {
	var req struct {
		NodeKey types.PublicKey `json:"nodeKey"`
		Name    string          `json:"name"`
		Policy  json.RawMessage `json:"policy"`
	}
	if !bindTrustedNodeJSON(c, trustedNodePolicyRequestLimit, &req) {
		return
	}
	if req.NodeKey.IsZero() || !isPolicyObject(req.Policy) {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "A device key and current policy object are required")
		return
	}
	member, err := h.node.PrepareMember(c.Request.Context(), req.NodeKey.String(), req.Name, req.Policy)
	if err != nil {
		writeTrustedNodeAction(c, err, "Could not allocate member addresses. Check that the request is still pending and reload the policy.")
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true, "member": member})
}

func (h *AckTierTrustedNodeHandler) Renew(c *gin.Context) {
	var req struct {
		ValidFor string `json:"validFor"`
	}
	if !bindTrustedNodeJSON(c, 1024, &req) {
		return
	}
	ttl, valid := trustedNodeTTL(req.ValidFor)
	if !valid {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "A valid policy duration is required")
		return
	}
	writeTrustedNodeAction(c, h.node.Renew(c.Request.Context(), ttl), "Could not renew the signed policy")
}

func (h *AckTierTrustedNodeHandler) Requests(c *gin.Context) {
	items, err := h.node.Requests(c.Request.Context())
	if err != nil {
		writeTrustedNodeAction(c, err, "Could not load join requests")
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true, "items": items})
}

func (h *AckTierTrustedNodeHandler) Nodes(c *gin.Context) {
	items, err := h.node.Nodes(c.Request.Context())
	if err != nil {
		writeTrustedNodeAction(c, err, "Could not load enrolled nodes")
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true, "items": items})
}

func (h *AckTierTrustedNodeHandler) Keys(c *gin.Context) {
	items, err := h.node.Keys(c.Request.Context())
	if err != nil {
		writeTrustedNodeAction(c, err, "Could not load enrollment keys")
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true, "items": items})
}

func (h *AckTierTrustedNodeHandler) RejectRequest(c *gin.Context) {
	key, err := types.ParsePublicKey(c.Param("key"))
	if err != nil || key.IsZero() {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "A valid node public key is required")
		return
	}
	writeTrustedNodeAction(c, h.node.RejectRequest(c.Request.Context(), key), "Could not reject the join request")
}

func (h *AckTierTrustedNodeHandler) CreateKey(c *gin.Context) {
	var req struct {
		Label    string `json:"label"`
		Reusable bool   `json:"reusable"`
		TTLHours int    `json:"ttlHours"`
	}
	if !bindTrustedNodeJSON(c, 2048, &req) {
		return
	}
	label := strings.TrimSpace(req.Label)
	if label == "" || len(label) > 128 || req.TTLHours <= 0 {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "A key label and positive lifetime are required")
		return
	}
	key, err := h.node.CreateKey(c.Request.Context(), label, req.Reusable, req.TTLHours)
	if err != nil {
		writeTrustedNodeAction(c, err, "Could not create the enrollment key")
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true, "key": key})
}

func (h *AckTierTrustedNodeHandler) RevokeKey(c *gin.Context) {
	var req struct {
		ID string `json:"id"`
	}
	if !bindTrustedNodeJSON(c, 1024, &req) {
		return
	}
	id := strings.TrimSpace(req.ID)
	if id == "" || len(id) > 128 || id == "." || id == ".." || strings.ContainsAny(id, "/\\\r\n\x00") {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "A valid enrollment key ID is required")
		return
	}
	writeTrustedNodeAction(c, h.node.RevokeKey(c.Request.Context(), id), "Could not revoke the enrollment key")
}

func bindTrustedNodeJSON(c *gin.Context, limit int64, dst any) bool {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, limit)
	if err := c.ShouldBindJSON(dst); err != nil {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "Invalid trusted node request")
		return false
	}
	return true
}

func isPolicyObject(raw json.RawMessage) bool {
	return bytes.HasPrefix(bytes.TrimSpace(raw), []byte("{"))
}

func trustedNodeTTL(value string) (time.Duration, bool) {
	if value == "" {
		return trustednode.DefaultSignedTTL, true
	}
	ttl, err := time.ParseDuration(value)
	return ttl, err == nil && ttl > 0
}

func writeTrustedNodeAction(c *gin.Context, err error, message string) {
	switch {
	case err == nil:
		c.JSON(http.StatusOK, gin.H{"ok": true})
	case errors.Is(err, service.ErrAckTierTrustedInput):
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", err.Error())
	case errors.Is(err, service.ErrAckTierTrustedNotPaired), errors.Is(err, service.ErrAckTierTrustedPaired):
		writeAckTierError(c, http.StatusConflict, "ACKTIER_TRUSTED_NODE_STATE", err.Error())
	default:
		writeAckTierError(c, http.StatusBadGateway, "ACKTIER_TRUSTED_NODE_FAILED", message)
	}
}
