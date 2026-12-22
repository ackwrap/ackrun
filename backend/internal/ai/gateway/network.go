//go:build with_ai

package gateway

import (
	"context"
	"errors"

	"github.com/ackwrap/ackrun/internal/model"
)

type networkTraceKey struct{}

// The transport fills the trace synchronously for this attempt. Neither
// client callbacks nor goroutines retain the record after the response closes.
func WithNetworkTrace(ctx context.Context, trace *model.AINetworkTrace) context.Context {
	return context.WithValue(ctx, networkTraceKey{}, trace)
}

func NetworkTrace(ctx context.Context) *model.AINetworkTrace {
	t, _ := ctx.Value(networkTraceKey{}).(*model.AINetworkTrace)
	return t
}

// NetworkError exposes a stable category, never the address in the dial error.
type NetworkError string

func (e NetworkError) Error() string { return string(e) }

func NetworkErrorCode(err error) string {
	var e NetworkError
	switch {
	case errors.Is(err, ErrExitUnavailable):
		return "AI_EXIT_UNAVAILABLE"
	case errors.Is(err, context.DeadlineExceeded):
		return "AI_NETWORK_TIMEOUT"
	case errors.Is(err, context.Canceled):
		return "AI_NETWORK_CANCELLED"
	case errors.As(err, &e):
		return string(e)
	}
	return ""
}
