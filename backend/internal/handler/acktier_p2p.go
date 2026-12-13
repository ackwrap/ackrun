package handler

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"
	"github.com/gin-gonic/gin"
	"github.com/gin-gonic/gin/binding"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/service"
)

func writeAckTierP2PError(c *gin.Context, err error) {
	switch {
	case errors.Is(err, acktier.ErrUnsupported):
		writeAckTierError(c, http.StatusNotImplemented, "ACKTIER_UNSUPPORTED", acktier.ErrUnsupported.Error())
	case errors.Is(err, service.ErrAckTierShuttingDown):
		writeAckTierError(c, http.StatusConflict, "ACKTIER_CORE_CONFLICT", service.ErrAckTierShuttingDown.Error())
	case errors.Is(err, acktier.ErrP2PConflict):
		writeAckTierError(c, http.StatusConflict, "ACKTIER_P2P_CONFLICT", acktier.ErrP2PConflict.Error())
	case errors.Is(err, acktier.ErrP2PAdmin):
		writeAckTierError(c, http.StatusForbidden, "ACKTIER_P2P_ADMIN", acktier.ErrP2PAdmin.Error())
	case errors.Is(err, acktier.ErrP2PPending):
		writeAckTierError(c, http.StatusConflict, "ACKTIER_P2P_PENDING", acktier.ErrP2PPending.Error())
	case errors.Is(err, client.ErrDecentralizedPolicyConflict):
		writeAckTierError(c, http.StatusConflict, "ACKTIER_P2P_POLICY_CONFLICT", "AckTier P2P policy version or network changed; reload before publishing")
	case errors.Is(err, service.ErrInvalidAckTierConfig):
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "Invalid AckTier P2P request")
	case errors.Is(err, acktier.ErrP2PStart):
		writeAckTierError(c, http.StatusBadGateway, "ACKTIER_P2P_START_FAILED", acktier.ErrP2PStart.Error())
	default:
		// Never forward raw SDK diagnostics or user-supplied recovery data.
		writeAckTierError(c, http.StatusInternalServerError, "ACKTIER_P2P_FAILED", "AckTier P2P operation failed")
	}
}

func bindP2P(c *gin.Context, dest any) bool {
	raw, err := io.ReadAll(http.MaxBytesReader(c.Writer, c.Request.Body, 128<<10))
	if err != nil || !bytes.HasPrefix(bytes.TrimSpace(raw), []byte("{")) ||
		json.Unmarshal(raw, dest) != nil || binding.Validator.ValidateStruct(dest) != nil {
		writeAckTierP2PError(c, service.ErrInvalidAckTierConfig)
		return false
	}
	return true
}

func finishP2P(c *gin.Context, value any, err error) {
	c.Set(ConfigReconcileContextKey, false)
	if err != nil {
		writeAckTierP2PError(c, err)
		return
	}
	c.JSON(http.StatusOK, value)
}

func (h *CoreHandler) startP2P(c *gin.Context, req acktier.P2PStart, hostname string, replace bool) {
	if len(hostname) > 253 || strings.ContainsAny(hostname, "\r\n\x00") {
		writeAckTierP2PError(c, service.ErrInvalidAckTierConfig)
		return
	}
	status, err := h.singbox.StartAckTierP2P(c.Request.Context(), req, hostname, replace)
	finishP2P(c, status.P2P, err)
}

func (h *CoreHandler) InitAckTierP2P(c *gin.Context) {
	var body struct {
		client.DecentralizedInitRequest
		Replace bool `json:"replaceExisting"`
	}
	if bindP2P(c, &body) {
		h.startP2P(c, acktier.P2PStart{Init: &body.DecentralizedInitRequest}, body.Hostname, body.Replace)
	}
}

func (h *CoreHandler) JoinAckTierP2P(c *gin.Context) {
	var body struct {
		client.DecentralizedJoinRequest
		Replace bool `json:"replaceExisting"`
	}
	if !bindP2P(c, &body) {
		return
	}
	body.Invite = strings.TrimSpace(body.Invite)
	if !strings.HasPrefix(body.Invite, "acktier-p2p://v1/") {
		writeAckTierP2PError(c, service.ErrInvalidAckTierConfig)
		return
	}
	h.startP2P(c, acktier.P2PStart{Join: &body.DecentralizedJoinRequest}, body.Hostname, body.Replace)
}

func (h *CoreHandler) ResumeAckTierP2P(c *gin.Context) {
	h.startP2P(c, acktier.P2PStart{}, "", false)
}

func (h *CoreHandler) InviteAckTierP2P(c *gin.Context) {
	var body struct {
		TTL  int  `json:"ttlSeconds" binding:"min=0,max=86400"`
		Auto bool `json:"autoApprove"`
	}
	if bindP2P(c, &body) {
		invite, err := h.singbox.InviteAckTierP2P(time.Duration(body.TTL)*time.Second, body.Auto)
		finishP2P(c, invite, err)
	}
}

func (h *CoreHandler) ApproveAckTierP2P(c *gin.Context) { h.updateP2PMember(c, true) }
func (h *CoreHandler) RevokeAckTierP2P(c *gin.Context)  { h.updateP2PMember(c, false) }

func (h *CoreHandler) updateP2PMember(c *gin.Context, approve bool) {
	var body struct {
		NodeKey string `json:"nodeKey" binding:"required"`
	}
	if !bindP2P(c, &body) {
		return
	}
	key, err := types.ParsePublicKey(strings.TrimSpace(body.NodeKey))
	if err != nil || key.IsZero() {
		writeAckTierP2PError(c, service.ErrInvalidAckTierConfig)
		return
	}
	status, err := h.singbox.UpdateAckTierP2PMember(key, approve)
	finishP2P(c, status, err)
}

func (h *CoreHandler) ExportAckTierP2P(c *gin.Context) {
	var body struct {
		Passphrase string `json:"passphrase" binding:"required"`
	}
	if bindP2P(c, &body) {
		recovery, err := h.singbox.ExportAckTierP2P(body.Passphrase)
		finishP2P(c, gin.H{"recovery": recovery}, err)
	}
}

func (h *CoreHandler) ImportAckTierP2P(c *gin.Context) {
	// Flutter sends an object, while the SDK accepts the original JSON bytes.
	var body struct {
		client.DecentralizedInitRequest
		Passphrase string          `json:"passphrase" binding:"required"`
		Recovery   json.RawMessage `json:"recovery" binding:"required"`
		MinVersion uint64          `json:"minVersion"`
		Replace    bool            `json:"replaceExisting"`
	}
	if !bindP2P(c, &body) {
		return
	}
	if !bytes.HasPrefix(bytes.TrimSpace(body.Recovery), []byte("{")) {
		writeAckTierP2PError(c, service.ErrInvalidAckTierConfig)
		return
	}
	req := client.DecentralizedRecoveryImportRequest{
		Passphrase: body.Passphrase, Recovery: body.Recovery, MinVersion: body.MinVersion,
		AutoIPv6: body.AutoIPv6, Relays: body.Relays,
	}
	h.startP2P(c, acktier.P2PStart{Recovery: &req}, body.Hostname, body.Replace)
}

func (h *CoreHandler) DeleteAckTierP2P(c *gin.Context) {
	var body struct {
		Confirm bool `json:"confirm" binding:"required"`
	}
	if bindP2P(c, &body) {
		finishP2P(c, gin.H{"ok": true}, h.singbox.DeleteAckTierP2P())
	}
}

func (h *CoreHandler) GetAckTierP2PPolicy(c *gin.Context) {
	policy, err := h.singbox.AckTierP2PPolicy()
	finishP2P(c, policy, err)
}

func (h *CoreHandler) PublishAckTierP2PPolicy(c *gin.Context) {
	raw, err := io.ReadAll(http.MaxBytesReader(c.Writer, c.Request.Body, trustedNodePolicyRequestLimit))
	if err != nil || !bytes.HasPrefix(bytes.TrimSpace(raw), []byte("{")) {
		writeAckTierP2PError(c, service.ErrInvalidAckTierConfig)
		return
	}
	var body struct {
		Policy          json.RawMessage `json:"policy"`
		NetworkID       string          `json:"networkId"`
		ExpectedVersion json.RawMessage `json:"expectedVersion"`
	}
	dec := json.NewDecoder(bytes.NewReader(raw))
	if dec.Decode(&body) != nil || dec.Decode(&struct{}{}) != io.EOF {
		writeAckTierP2PError(c, service.ErrInvalidAckTierConfig)
		return
	}
	networkID := strings.TrimSpace(body.NetworkID)
	expectedVersion, ok := parseP2PExpectedVersion(body.ExpectedVersion)
	if networkID == "" || !ok || !isNonEmptyPolicyObject(body.Policy) {
		writeAckTierP2PError(c, service.ErrInvalidAckTierConfig)
		return
	}
	status, err := h.singbox.PublishAckTierP2PPolicy(body.Policy, networkID, expectedVersion)
	finishP2P(c, status, err)
}

func parseP2PExpectedVersion(raw json.RawMessage) (uint64, bool) {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 {
		return 0, false
	}
	var text string
	if trimmed[0] == '"' {
		if err := json.Unmarshal(trimmed, &text); err != nil {
			return 0, false
		}
		text = strings.TrimSpace(text)
	} else {
		text = string(trimmed)
	}
	if text == "" {
		return 0, false
	}
	v, err := strconv.ParseUint(text, 10, 64)
	return v, err == nil && v > 0
}

func isNonEmptyPolicyObject(raw json.RawMessage) bool {
	trimmed := bytes.TrimSpace(raw)
	if !bytes.HasPrefix(trimmed, []byte("{")) {
		return false
	}
	var obj map[string]json.RawMessage
	return json.Unmarshal(trimmed, &obj) == nil && len(obj) > 0
}
