//go:build !with_ai

package service

import (
	"context"
	"errors"
	"io"
	"net/http"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

func (*AIGateway) Models(context.Context) (model.AIModels, string) {
	return model.AIModels{}, "AI_UNAVAILABLE"
}

type AIGateway struct{}

func (*AIGateway) Status() model.AIStatus { return model.AIStatus{} }

func (*AIGateway) Start(model.AIStart) (model.AIStatus, string) {
	return model.AIStatus{}, "AI_UNAVAILABLE"
}

func (*AIGateway) Stop() {}

func (*AIGateway) Close() {}

func (*AIGateway) Configure(*store.Store, *paths.Paths)                {}
func (*AIGateway) ConfigureNetwork(*SingboxService, http.RoundTripper) {}
func (*AIGateway) SetRealtime(*RealtimeService)                        {}
func (*AIGateway) Edit(model.AIEdit) string                            { return "AI_UNAVAILABLE" }
func (*AIGateway) EditWithResult(model.AIEdit) (string, string) {
	return "", "AI_UNAVAILABLE"
}
func (*AIGateway) Backup(model.AIBackupRequest) (model.AIBackupResult, string) {
	return model.AIBackupResult{}, "AI_UNAVAILABLE"
}
func (*AIGateway) SwitchChecked(model.AIStart) string            { return "AI_UNAVAILABLE" }
func (*AIGateway) Switch(string, string) string                  { return "AI_UNAVAILABLE" }
func (*AIGateway) Preview(model.AIEdit) (map[string]any, string) { return nil, "AI_UNAVAILABLE" }
func (*AIGateway) ProbeNetwork(context.Context, string) (map[string]any, string) {
	return nil, "AI_UNAVAILABLE"
}
func (*AIGateway) PreviewCatalogSync(context.Context, string, string) (map[string]any, string) {
	return nil, "AI_UNAVAILABLE"
}
func (*AIGateway) RunWarmup(context.Context, string) (map[string]any, string) {
	return nil, "AI_UNAVAILABLE"
}
func (*AIGateway) History(int, ...model.AIHistoryFilter) (model.AIHistory, string) {
	return model.AIHistory{}, "AI_UNAVAILABLE"
}
func (*AIGateway) Authorize(context.Context, model.AIAuthorization) (map[string]any, string) {
	return nil, "AI_UNAVAILABLE"
}

func (*AIGateway) Quotas(context.Context) (model.AIQuotas, string) {
	return model.AIQuotas{}, "AI_UNAVAILABLE"
}
func (*AIGateway) TestProvider(context.Context, string, ...bool) (model.AIProviderTestResult, string) {
	return model.AIProviderTestResult{}, "AI_UNAVAILABLE"
}
func (*AIGateway) ProbeDraftProvider(context.Context, model.AIProviderTestRequest) (model.AIProviderTestResult, string) {
	return model.AIProviderTestResult{}, "AI_UNAVAILABLE"
}
func (*AIGateway) ScanLocalAgents(context.Context) (map[string]any, string) {
	return nil, "AI_UNAVAILABLE"
}
func (*AIGateway) PreviewLocalAgentSession(context.Context, string, string) (map[string]any, string) {
	return nil, "AI_UNAVAILABLE"
}

func WriteLocalAgentReport(io.Writer, io.Reader, bool) error {
	return errors.New("local agents unavailable")
}
