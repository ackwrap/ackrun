package service

import (
	"context"
	"errors"
	"testing"
)

func TestNodeTracerouteValidationAndCancel(t *testing.T) {
	svc := NewNodeService(openTestStore(t))

	if _, err := svc.StartTraceroute("missing", "12345678", "ipapi.is"); !errors.Is(err, ErrNodeNotFound) {
		t.Fatalf("expected ErrNodeNotFound, got %v", err)
	}
	if _, err := svc.StartTraceroute("missing", "bad", "ipapi.is"); !errors.Is(err, ErrTracerouteInvalid) {
		t.Fatalf("expected ErrTracerouteInvalid for trace ID, got %v", err)
	}
	if _, err := svc.StartTraceroute("missing", "12345678", "unknown"); !errors.Is(err, ErrTracerouteInvalid) {
		t.Fatalf("expected ErrTracerouteInvalid for geo provider, got %v", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	svc.traces["12345678"] = nodeTracerouteTask{uid: "node-uid", cancel: cancel}
	resp, err := svc.CancelTraceroute("node-uid", "12345678")
	if err != nil || resp == nil || !resp.Success {
		t.Fatalf("cancel traceroute: resp=%+v err=%v", resp, err)
	}
	select {
	case <-ctx.Done():
	default:
		t.Fatal("traceroute context was not canceled")
	}
}
