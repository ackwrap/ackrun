package service

import (
	"context"
	"fmt"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/store"
)

// TrafficUsageService records independently of any open administration page.
type TrafficUsageService struct {
	store     *store.Store
	core      *SingboxService
	location  *time.Location
	sampleMu  sync.Mutex
	mu        sync.Mutex
	cancel    context.CancelFunc
	done      chan struct{}
	lastError string
}

func NewTrafficUsageService(db *store.Store, core *SingboxService) *TrafficUsageService {
	location, _ := schedulerLocation()
	return &TrafficUsageService{store: db, core: core, location: location}
}

func (svc *TrafficUsageService) Start() {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.cancel != nil {
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	svc.cancel, svc.done = cancel, make(chan struct{})
	go func() {
		defer close(svc.done)
		svc.sample(ctx)
		ticker := time.NewTicker(30 * time.Minute)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				svc.sample(ctx)
			}
		}
	}()
	logging.Info("traffic.recording", "本月流量后台统计已启动，采样间隔 30 分钟")
}

func (svc *TrafficUsageService) Close() {
	svc.mu.Lock()
	cancel, done := svc.cancel, svc.done
	svc.mu.Unlock()
	if cancel != nil {
		cancel()
		<-done
	}
}

func (svc *TrafficUsageService) Sample() { svc.sample(context.Background()) }

func (svc *TrafficUsageService) Error() string {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	return svc.lastError
}

func (svc *TrafficUsageService) sample(ctx context.Context) {
	svc.sampleMu.Lock()
	defer svc.sampleMu.Unlock()
	if ctx.Err() != nil {
		return
	}
	err := svc.collect(ctx)
	if ctx.Err() != nil {
		return
	}
	svc.mu.Lock()
	previous := svc.lastError
	svc.lastError = ""
	if err != nil {
		svc.lastError = err.Error()
	}
	current := svc.lastError
	svc.mu.Unlock()
	if current != "" && current != previous {
		logging.Error("traffic.recording", "本月流量记录失败: %s", current)
	} else if current == "" && previous != "" {
		logging.Info("traffic.recording", "本月流量记录已恢复")
	}
}

func (svc *TrafficUsageService) collect(ctx context.Context) error {
	now := time.Now().In(svc.location)
	if err := svc.store.EnsureTrafficMonth(now); err != nil {
		return fmt.Errorf("初始化本月统计失败: %w", err)
	}
	if svc.core == nil || ctx.Err() != nil {
		return nil
	}
	sample, err := svc.core.sampleCoreTraffic()
	if err != nil {
		return err
	}
	if sample.Session == "" || ctx.Err() != nil {
		return nil
	}
	if err := svc.store.RecordTrafficSample(sample, time.Now().In(svc.location)); err != nil {
		return fmt.Errorf("保存本月流量失败: %w", err)
	}
	return nil
}
