package service

import (
	"context"
	"encoding/json"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/acktier/pkg/client"
)

type AckTierCenterPolicyError struct {
	Status   AckTierCenterHTTPError
	Response model.ErrorResponse
}

func (e *AckTierCenterPolicyError) Error() string { return e.Status.Error() }

func (e *AckTierCenterPolicyError) Unwrap() error { return e.Status }

func (s *AckTierCenterService) Policy(ctx context.Context, op client.ControllerPolicyOperation, body json.RawMessage, revision string, params ...string) (json.RawMessage, error) {
	result, err := s.client.Policy(ctx, op, body, revision, params...)
	if err != nil {
		return nil, err
	}
	switch op {
	case client.PolicyCreateDraft, client.PolicyUpdateDraft, client.PolicyDeleteDraft, client.PolicySaveACL,
		client.PolicyAddMember, client.PolicyRemoveMember, client.PolicyExportDraft, client.PolicyPublish:
		logging.Info("acktier.center.policy."+string(op), "Center policy operation complete")
	}
	return result, nil
}
