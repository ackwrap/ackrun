package service

import (
	"errors"
	"fmt"
	"sync"
	"time"

	"github.com/robfig/cron/v3"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
)

var ErrInvalidCoreRestartSettings = errors.New("Reset settings on time are invalid")

type scheduledCore interface {
	IsRunning() bool
}

type scheduledConfigGenerator interface {
	CoreRestartGeneration() uint64
	ReconcileCurrentForScheduledRestart(uint64) (*model.ConfigGenerateResponse, error)
}

type CoreRestartScheduler struct {
	store    *store.Store
	core     scheduledCore
	config   scheduledConfigGenerator
	realtime *RealtimeService
	cron     *cron.Cron

	mu      sync.Mutex
	entryID cron.EntryID
	started bool
}

func NewCoreRestartScheduler(db *store.Store, core scheduledCore, config scheduledConfigGenerator, realtime *RealtimeService) *CoreRestartScheduler {
	return &CoreRestartScheduler{
		store:    db,
		core:     core,
		config:   config,
		realtime: realtime,
		cron:     newSchedulerCron(),
	}
}

func (svc *CoreRestartScheduler) StartScheduler() error {
	settings, err := svc.store.GetCoreRestartSettings()
	if err != nil {
		return err
	}
	if err := validateCoreRestartSettings(settings); err != nil {
		return err
	}
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.started {
		return nil
	}
	if err := svc.scheduleLocked(settings); err != nil {
		return err
	}
	svc.cron.Start()
	svc.started = true
	logging.Info("core.restart_scheduler", "Timed to restart scheduler started: Mode=%s time=%s weekday=%d", settings.Mode, settings.Time, settings.Weekday)
	return nil
}

func (svc *CoreRestartScheduler) StopScheduler() {
	svc.mu.Lock()
	if !svc.started {
		svc.mu.Unlock()
		return
	}
	svc.started = false
	svc.mu.Unlock()
	ctx := svc.cron.Stop()
	select {
	case <-ctx.Done():
	case <-time.After(15 * time.Second):
		logging.Error("core.restart_scheduler", "Waiting for the scheduled restart to stop timeout")
	}
	logging.Info("core.restart_scheduler", "Timed to restart scheduler stopped")
}

func (svc *CoreRestartScheduler) GetSettings() (*model.CoreRestartSettings, error) {
	return svc.store.GetCoreRestartSettings()
}

func (svc *CoreRestartScheduler) UpdateSettings(settings *model.CoreRestartSettings) (*model.CoreRestartSettings, error) {
	if err := validateCoreRestartSettings(settings); err != nil {
		return nil, err
	}
	minute, hour, _ := parseSyncTime(settings.Time)
	settings.Time = fmt.Sprintf("%02d:%02d:00", hour, minute)
	if err := svc.store.SetCoreRestartSettings(settings); err != nil {
		return nil, err
	}
	svc.mu.Lock()
	err := svc.scheduleLocked(settings)
	svc.mu.Unlock()
	if err != nil {
		return nil, err
	}
	logging.Info("core.restart_scheduler", "Timed to restart settings updated: Mode=%s time=%s weekday=%d", settings.Mode, settings.Time, settings.Weekday)
	return settings, nil
}

func (svc *CoreRestartScheduler) scheduleLocked(settings *model.CoreRestartSettings) error {
	if svc.entryID != 0 {
		svc.cron.Remove(svc.entryID)
		svc.entryID = 0
	}
	spec, enabled, err := coreRestartCronSpec(settings)
	if err != nil || !enabled {
		return err
	}
	entryID, err := svc.cron.AddFunc(spec, svc.runScheduledRestart)
	if err != nil {
		return err
	}
	svc.entryID = entryID
	logging.Info("core.restart_scheduler", "Scheduled to restart at core time: cron=%s", spec)
	return nil
}

func (svc *CoreRestartScheduler) runScheduledRestart() {
	if svc.core == nil || !svc.core.IsRunning() {
		logging.Info("core.restart_scheduler", "Core not running, skip this time restart")
		svc.broadcast("skipped", "")
		return
	}
	logging.Info("core.restart_scheduler", "Start core time restart")
	svc.broadcast("started", "")
	observedRestartGeneration := svc.config.CoreRestartGeneration()
	result, err := svc.config.ReconcileCurrentForScheduledRestart(observedRestartGeneration)
	if err != nil {
		logging.Error("core.restart_scheduler", "Re-launching at the core has failed: %v", err)
		svc.broadcast("failed", err.Error())
		return
	}
	if result == nil || !result.Valid {
		errorMessage := "Failed to configure verification before restarting time"
		if result != nil && result.Error != "" {
			errorMessage += ": " + result.Error
		}
		logging.Error("core.restart_scheduler", "%s", errorMessage)
		svc.broadcast("failed", errorMessage)
		return
	}
	logging.Info("core.restart_scheduler", "Core time resume complete.")
	svc.broadcast("succeeded", "")
}

func (svc *CoreRestartScheduler) broadcast(status, errorMessage string) {
	if svc.realtime == nil {
		return
	}
	data := map[string]any{"status": status}
	if errorMessage != "" {
		data["error"] = errorMessage
	}
	svc.realtime.Broadcast("core.restart_schedule", data)
}

func validateCoreRestartSettings(settings *model.CoreRestartSettings) error {
	if settings == nil {
		return fmt.Errorf("%w: Settings cannot be empty", ErrInvalidCoreRestartSettings)
	}
	if settings.Mode != "off" && settings.Mode != "daily" && settings.Mode != "weekly" {
		return fmt.Errorf("%w: Mode only supports off/ Daily/weekly", ErrInvalidCoreRestartSettings)
	}
	if _, _, ok := parseSyncTime(settings.Time); !ok {
		return fmt.Errorf("%w: time must be valid HH:mm time", ErrInvalidCoreRestartSettings)
	}
	if settings.Weekday < 0 || settings.Weekday > 6 {
		return fmt.Errorf("%w: weekday must be between 0-6", ErrInvalidCoreRestartSettings)
	}
	return nil
}

func coreRestartCronSpec(settings *model.CoreRestartSettings) (string, bool, error) {
	if err := validateCoreRestartSettings(settings); err != nil {
		return "", false, err
	}
	if settings.Mode == "off" {
		return "", false, nil
	}
	minute, hour, _ := parseSyncTime(settings.Time)
	if settings.Mode == "weekly" {
		return fmt.Sprintf("0 %d %d * * %d", minute, hour, settings.Weekday), true, nil
	}
	return fmt.Sprintf("0 %d %d * * *", minute, hour), true, nil
}
