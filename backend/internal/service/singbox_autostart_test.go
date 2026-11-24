package service

import (
	"errors"
	"testing"
)

func TestStartIfConfigured(t *testing.T) {
	tests := []struct {
		name          string
		isRunning     bool
		configured    bool
		activeErr     error
		startErr      error
		wantErr       bool
		wantStartCall int
	}{
		{name: "already running", isRunning: true},
		{name: "config missing"},
		{name: "active config lookup failed", activeErr: errors.New("read config"), wantErr: true},
		{name: "core start failed", configured: true, startErr: errors.New("start core"), wantErr: true, wantStartCall: 1},
		{name: "starts configured core", configured: true, wantStartCall: 1},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			startCalls := 0
			err := startIfConfigured(
				func() bool { return tt.isRunning },
				func() (string, bool, error) { return "config.json", tt.configured, tt.activeErr },
				func() error {
					startCalls++
					return tt.startErr
				},
			)
			if (err != nil) != tt.wantErr {
				t.Fatalf("error = %v, want error = %t", err, tt.wantErr)
			}
			if startCalls != tt.wantStartCall {
				t.Fatalf("start calls = %d, want %d", startCalls, tt.wantStartCall)
			}
		})
	}
}
