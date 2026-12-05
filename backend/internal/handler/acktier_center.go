package handler

import (
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"unicode/utf8"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/ackwrap/acktier/pkg/types"
	"github.com/gin-gonic/gin"
)

type AckTierCenterHandler struct {
	center   *service.AckTierCenterService
	setupErr error
}

func NewAckTierCenterHandler(center *service.AckTierCenterService, setupErr error) *AckTierCenterHandler {
	return &AckTierCenterHandler{center: center, setupErr: setupErr}
}

func (h *AckTierCenterHandler) RequireConfigured(c *gin.Context) {
	switch {
	case h.setupErr != nil:
		writeAckTierError(c, http.StatusServiceUnavailable, "ACKTIER_CENTER_CONFIG", h.setupErr.Error())
		c.Abort()
	case h.center == nil:
		writeAckTierError(c, http.StatusForbidden, "ACKTIER_CENTER_UNCONFIGURED", "AckTier center access has not been configured on this device")
		c.Abort()
	}
}

func (h *AckTierCenterHandler) Status(c *gin.Context) {
	if h.center == nil && h.setupErr == nil {
		c.JSON(http.StatusOK, gin.H{"status": "unconfigured"})
		return
	}
	h.RequireConfigured(c)
	if c.IsAborted() {
		return
	}
	nodes, err := h.center.Nodes(c.Request.Context())
	if err != nil {
		writeAckTierCenterFailure(c, "nodes", err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"status": "available", "nodes": nodes})
}

func (h *AckTierCenterHandler) JoinRequests(c *gin.Context) {
	items, err := h.center.JoinRequests(c.Request.Context())
	if err != nil {
		writeAckTierCenterFailure(c, "requests", err)
		return
	}
	c.JSON(http.StatusOK, items)
}

func (h *AckTierCenterHandler) Keys(c *gin.Context) {
	items, err := h.center.Keys(c.Request.Context())
	if err != nil {
		writeAckTierCenterFailure(c, "keys", err)
		return
	}
	c.JSON(http.StatusOK, items)
}

func (h *AckTierCenterHandler) CreateKey(c *gin.Context) {
	var req struct {
		Label    string `json:"label"`
		TTLHours int    `json:"ttl_hours"`
		Reusable bool   `json:"reusable"`
	}
	if !readAckTierCenterJSON(c, 8<<10, &req) {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "The join key request must contain valid JSON")
		return
	}
	req.Label = strings.TrimSpace(req.Label)
	if req.Label == "" || utf8.RuneCountInString(req.Label) > 64 || req.TTLHours < 1 || req.TTLHours > 720 {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "Enter a 1 to 64 character label and a lifetime of 1 to 720 hours")
		return
	}
	item, err := h.center.CreateKey(c.Request.Context(), req.Label, req.Reusable, req.TTLHours)
	if err != nil {
		writeAckTierCenterFailure(c, "key.create", err)
		return
	}
	c.JSON(http.StatusCreated, item)
}

func (h *AckTierCenterHandler) RevokeKey(c *gin.Context) {
	id := c.Param("id")
	if len(id) > 128 || id == "." || id == ".." || strings.ContainsAny(id, "/\\") {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "Invalid join key ID")
		return
	}
	if err := h.center.RevokeKey(c.Request.Context(), id); err != nil {
		writeAckTierCenterFailure(c, "key.revoke", err)
		return
	}
	apiresponse.JSON(c, http.StatusOK, model.ActionResponse{Success: true, Message: "Join key revoked"})
}

func (h *AckTierCenterHandler) Publication(c *gin.Context) {
	meta, err := h.center.Publication(c.Request.Context())
	if err != nil {
		writeAckTierCenterFailure(c, "authorization", err)
		return
	}
	c.JSON(http.StatusOK, meta)
}

func (h *AckTierCenterHandler) Publish(c *gin.Context) {
	env, ok := readAckTierCenterAuthorization(c)
	if !ok {
		return
	}
	version, err := h.center.Publish(c.Request.Context(), env)
	if err != nil {
		writeAckTierCenterFailure(c, "authorization.publish", err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"version": version})
}

func readAckTierCenterAuthorization(c *gin.Context) (types.OwnerAuthorization, bool) {
	var env types.OwnerAuthorization
	if !readAckTierCenterJSON(c, 1<<20, &env) ||
		len(env.Payload) == 0 || len(env.Payload) > 512<<10 || len(env.Signature) != ed25519.SignatureSize {
		writeAckTierError(c, http.StatusBadRequest, "INVALID_REQUEST", "Select a valid owner-signed authorization JSON file of at most 1 MiB")
		return types.OwnerAuthorization{}, false
	}
	return env, true
}

func readAckTierCenterJSON(c *gin.Context, limit int64, out any) bool {
	if c.ContentType() != "application/json" {
		return false
	}
	decoder := json.NewDecoder(http.MaxBytesReader(c.Writer, c.Request.Body, limit))
	decoder.DisallowUnknownFields()
	return decoder.Decode(out) == nil && decoder.Decode(new(any)) == io.EOF
}

func writeAckTierCenterFailure(c *gin.Context, action string, err error) {
	status := http.StatusBadGateway
	code := "ACKTIER_CENTER_UNAVAILABLE"
	message := "If you cannot complete the centre operation, check the management address, certificate and central services"
	var upstream service.AckTierCenterHTTPError
	if errors.As(err, &upstream) {
		switch upstream {
		case http.StatusUnauthorized, http.StatusForbidden:
			status, code, message = http.StatusForbidden, "ACKTIER_CENTER_FORBIDDEN", "Center does not authorize the current control end, please check the Center 's API commission"
		case http.StatusNotFound:
			status, code, message = http.StatusNotFound, "ACKTIER_CENTER_NOT_FOUND", "The center can't find the resource. Please refresh it and try again."
			switch action {
			case "policy.active", "policy.list_drafts", "policy.preview_publication", "policy.publication_history":
				code, message = "ACKTIER_CENTER_POLICY_UNSUPPORTED", "The Center does not provide a strategic commission interface. Please update the AckTier Center and check the management address."
			}
		case http.StatusConflict:
			status, code, message = http.StatusConflict, "ACKTIER_CENTER_CONFLICT", "Request to conflict with the Centre's current status. Check the authorized version and try again"
		case http.StatusBadRequest, http.StatusUnprocessableEntity:
			status, code, message = http.StatusBadRequest, "ACKTIER_CENTER_REJECTED", "The center denied the request. Check for submission."
			if action == "authorization.publish" {
				message = "The Center has denied the authorization. Check the network, sign, validity and content of the authorization."
			}
		}
	}
	logging.Error("acktier.center."+action, "AckTier center operation failed (%s)", code)
	writeAckTierError(c, status, code, message)
}
