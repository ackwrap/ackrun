//go:build (linux && !android) || windows || (darwin && !ios)

package acktier

import (
	"errors"
	"testing"
)

func TestAuthorizationWaitIsStoppedAndRetryable(t *testing.T) {
	manager := &Manager{}
	manager.recordErrorLocked(ErrAwaitingAuthorization)
	if got := manager.Status(); got.Status != "stopped" || !got.AwaitingAuthorization || got.Error != "" {
		t.Fatalf("unexpected status while awaiting authorization: %+v", got)
	}
	if err := manager.Stop(); err != nil {
		t.Fatal(err)
	}
	if got := manager.Status(); got.Status != "stopped" || got.AwaitingAuthorization {
		t.Fatalf("unexpected status after stopping: %+v", got)
	}

	manager.recordErrorLocked(errors.New("test startup failure"))
	if got := manager.Status(); got.Status != "error" || got.AwaitingAuthorization || got.Error == "" {
		t.Fatalf("startup failure was treated as an authorization wait: %+v", got)
	}
}
