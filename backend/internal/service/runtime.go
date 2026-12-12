package service

import (
	"encoding/json"
	"os"
	"runtime"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

type RuntimeService struct {
	paths     *paths.Paths
	store     *store.Store
	singbox   *SingboxService
	startedAt time.Time
	traffic   *TrafficUsageService
}

func NewRuntimeService(p *paths.Paths, s *store.Store, sb *SingboxService) *RuntimeService {
	return &RuntimeService{paths: p, store: s, singbox: sb, startedAt: time.Now(), traffic: NewTrafficUsageService(s, sb)}
}

func (svc *RuntimeService) StartTrafficRecording() { svc.traffic.Start() }
func (svc *RuntimeService) StopTrafficRecording()  { svc.traffic.Close() }
func (svc *RuntimeService) SampleTraffic()         { svc.traffic.Sample() }

func (svc *RuntimeService) GetTrafficInsights(query model.TrafficInsightsQuery) model.TrafficInsightsResponse {
	return svc.singbox.TrafficInsights(query)
}

func (svc *RuntimeService) ResetTrafficInsights() *model.ActionResponse {
	svc.singbox.ResetTrafficInsights()
	return &model.ActionResponse{Success: true, Message: "traffic insights cleared"}
}

func (svc *RuntimeService) GetSummary() (*model.ControlSummary, error) {
	now := time.Now().In(svc.traffic.location)
	traffic, err := svc.store.GetMonthlyTraffic(now)
	if err != nil {
		return nil, err
	}
	subscriptions, err := svc.store.ListSubscriptions()
	if err != nil {
		return nil, err
	}
	result := summarizeSubscriptions(subscriptions, now)
	result.MonthlyTraffic = traffic
	result.TrafficError = svc.traffic.Error()
	return result, nil
}

func summarizeSubscriptions(subscriptions []model.Subscription, now time.Time) *model.ControlSummary {
	result := &model.ControlSummary{}
	for _, item := range subscriptions {
		if strings.TrimSpace(item.URL) == "manual://local" {
			continue
		}
		result.SubscriptionCount++
		if item.TrafficTotalBytes > 0 {
			result.SubscriptionTotalBytes += item.TrafficTotalBytes
			result.TrafficReportedCount++
		}
		if item.ExpireAt <= 0 {
			continue
		}
		if item.ExpireAt <= now.UnixMilli() {
			result.ExpiredSubscriptionCount++
			continue
		}
		if result.NextExpiry == nil || item.ExpireAt < result.NextExpiry.ExpireAt {
			result.NextExpiry = &model.SubscriptionExpiry{Name: item.Name, ExpireAt: item.ExpireAt}
		}
	}
	return result
}

func (svc *RuntimeService) GetStatus() (*model.RuntimeResponse, error) {
	logging.Info("runtime.check", "checking runtime status")

	uptimeSeconds := int64(time.Since(svc.startedAt).Seconds())
	status, coreUptime, port := svc.singbox.embeddedRuntimeStatus()
	resp := &model.RuntimeResponse{
		Platform: runtime.GOOS, UptimeSeconds: &uptimeSeconds,
		CoreMode: "embedded", Version: svc.singbox.getVersion(),
		Status: status, ProxyPort: port,
	}
	if status == model.RuntimeRunning {
		resp.CoreUptimeSeconds = &coreUptime
	} else if status == model.RuntimeStopped {
		if path, ok, err := svc.paths.ActiveConfigPath(); err != nil {
			return nil, err
		} else if !ok {
			resp.Status = model.RuntimeNoConfig
		} else if data, err := os.ReadFile(path); err == nil {
			resp.ProxyPort = mixedInboundPort(data)
		}
	}
	return resp, nil
}

func mixedInboundPort(data []byte) int {
	var config struct {
		Inbounds []struct {
			Type       string `json:"type"`
			ListenPort int    `json:"listen_port"`
		} `json:"inbounds"`
	}
	if err := json.Unmarshal(data, &config); err != nil {
		return 0
	}
	for _, inbound := range config.Inbounds {
		if inbound.Type == "mixed" && inbound.ListenPort > 0 {
			return inbound.ListenPort
		}
	}
	return 0
}
