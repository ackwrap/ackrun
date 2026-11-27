package handler

import (
	"bytes"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/ackwrap/acktier/pkg/client"
	"github.com/gin-gonic/gin"
)

func (h *AckTierCenterHandler) Policy(op client.ControllerPolicyOperation, params ...string) gin.HandlerFunc {
	return func(c *gin.Context) {
		var body json.RawMessage
		switch {
		case op == client.PolicyPreviewPublication || op == client.PolicyPublish:
			env, ok := readAckTierCenterAuthorization(c)
			if !ok {
				return
			}
			body, _ = json.Marshal(env)
		case c.Request.Method == http.MethodPost || c.Request.Method == http.MethodPut:
			if !readAckTierCenterJSON(c, 512<<10, &body) {
				writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "Provide a policy JSON document within the size limit")
				return
			}
		}
		keys := make([]string, len(params))
		for i, param := range params {
			key := c.Param(param)
			if key == "" || len(key) > 128 || key == "." || key == ".." || strings.ContainsAny(key, "/\\") {
				writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "Invalid policy resource identifier")
				return
			}
			keys[i] = key
		}
		revision := c.Query("revision")
		if revision != "" {
			if _, err := time.Parse(time.RFC3339Nano, revision); err != nil {
				writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "Invalid draft version. Refresh and try again")
				return
			}
		}
		result, err := h.center.Policy(c.Request.Context(), op, body, revision, keys...)
		action := "policy." + string(op)
		var upstream *service.AckTierCenterPolicyError
		switch {
		case errors.As(err, &upstream):
			logging.Error("acktier.center."+action, "AckTier center policy operation failed (%d)", upstream.Status)
			c.JSON(int(upstream.Status), upstream.Response)
		case err != nil:
			writeAckTierCenterFailure(c, action, err)
		default:
			writeAckTierPolicy(c, op, result)
		}
	}
}

func writeAckTierPolicy(c *gin.Context, op client.ControllerPolicyOperation, result json.RawMessage) {
	status := http.StatusOK
	switch op {
	case client.PolicyCreateDraft:
		status = http.StatusCreated
		fallthrough
	case client.PolicyGetDraft, client.PolicyUpdateDraft, client.PolicySaveACL, client.PolicyAddMember, client.PolicyRemoveMember:
		raw, err := ackTierDraftWithSource(result)
		if err != nil {
			writeAckTierCenterFailure(c, "policy."+string(op), err)
			return
		}
		result = raw
	case client.PolicyExportDraft:
		c.Header("Content-Disposition", `attachment; filename="policy.json"`)
	case client.PolicyActive, client.PolicyPreviewPublication, client.PolicyPublish,
		client.PolicyPublicationHistory, client.PolicyGetPublication:
		raw, err := ackTierPolicyVersionStrings(op, result)
		if err != nil {
			writeAckTierCenterFailure(c, "policy."+string(op), err)
			return
		}
		result = raw
	}
	c.Data(status, "application/json; charset=utf-8", result)
}

func ackTierPolicyVersionStrings(op client.ControllerPolicyOperation, raw json.RawMessage) (json.RawMessage, error) {
	if op == client.PolicyPublicationHistory {
		var history []map[string]json.RawMessage
		if err := json.Unmarshal(raw, &history); err != nil {
			return nil, err
		}
		for _, entry := range history {
			ackTierVersionString(entry)
		}
		return json.Marshal(history)
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(raw, &fields); err != nil {
		return nil, err
	}
	ackTierVersionString(fields)
	if meta := fields["authorization"]; len(meta) != 0 && string(meta) != "null" {
		var authorization map[string]json.RawMessage
		if err := json.Unmarshal(meta, &authorization); err != nil {
			return nil, err
		}
		ackTierVersionString(authorization)
		fields["authorization"], _ = json.Marshal(authorization)
	}
	return json.Marshal(fields)
}

func ackTierVersionString(obj map[string]json.RawMessage) {
	if n, err := strconv.ParseUint(string(obj["version"]), 10, 64); err == nil {
		obj["version"], _ = json.Marshal(strconv.FormatUint(n, 10))
	}
}

// Supply the editable source as text so JavaScript can retain full uint64 IDs.
func ackTierDraftWithSource(raw json.RawMessage) (json.RawMessage, error) {
	var response map[string]json.RawMessage
	var draft struct {
		Policy json.RawMessage `json:"policy"`
	}
	if json.Unmarshal(raw, &response) != nil || json.Unmarshal(response["draft"], &draft) != nil {
		return nil, errors.New("invalid draft from center")
	}
	var source bytes.Buffer
	if err := json.Indent(&source, draft.Policy, "", "  "); err != nil {
		return nil, err
	}
	response["policyJSON"], _ = json.Marshal(source.String())
	return json.Marshal(response)
}
