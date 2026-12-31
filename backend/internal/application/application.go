package application

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"sync"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/api"
	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/ackwrap/ackrun/internal/store"
)

var ErrClosed = errors.New("application is shutting down")

type accessTokenRedactingWriter struct {
	io.Writer
}

func (writer accessTokenRedactingWriter) Write(value []byte) (int, error) {
	if _, err := writer.Writer.Write([]byte(logging.RedactAccessToken(string(value)))); err != nil {
		return 0, err
	}
	return len(value), nil
}

type Options struct {
	Paths      *paths.Paths
	APIToken   string
	ListenAddr string
	MobileVPN  service.MobileVPN
}

// Application owns the shared backend services and their lifecycle.
type Application struct {
	ai                     *service.AIGateway
	paths                  *paths.Paths
	handler                http.Handler
	store                  *store.Store
	realtime               *service.RealtimeService
	singbox                *service.SingboxService
	configGen              *service.ConfigGeneratorService
	runtime                *service.RuntimeService
	appUpdate              *service.AppUpdateService
	reconcile              *service.ConfigReconcileService
	coreRestart            *service.CoreRestartScheduler
	subscription           *service.SubscriptionService
	routeRule              *service.RouteRuleService
	proxyCollection        *service.ProxyCollectionService
	sshHost                *service.SSHHostService
	nodes                  *service.NodeService
	ackTierTrustedNode     *service.AckTierTrustedNodeService
	stopToolLogEvents      func()
	toolLogEventsCompleted chan struct{}
	stopProcdWatchdog      func()
	bgCtx                  context.Context
	cancelBg               context.CancelFunc

	// Core startup may hold lifecycleMu while loading a configuration.
	// Scheduling or cancelling mesh recovery must never wait on that lock.
	resumeMu     sync.Mutex
	resumeCtx    context.Context
	cancelResume context.CancelFunc

	lifecycleMu sync.Mutex
	started     bool
	closed      bool
	shutdownErr error
	closeOnce   sync.Once
	closeErr    error
}

func New(options Options) (*Application, error) {
	if options.Paths == nil {
		return nil, errors.New("application paths are required")
	}
	if err := options.Paths.EnsureDirs(); err != nil {
		return nil, fmt.Errorf("ensure dirs: %w", err)
	}
	coreAPIToken, err := service.LoadOrCreateCoreAPIToken(options.Paths)
	if err != nil {
		return nil, fmt.Errorf("initialize core API token: %w", err)
	}
	logging.Info("application.start", "data dir: %s", options.Paths.DataDir)

	db, err := store.OpenApplication(options.Paths.DBPath)
	if err != nil {
		return nil, fmt.Errorf("open store: %w", err)
	}
	if options.MobileVPN != nil {
		db.UseVPNDefaultInboundMode()
	}

	realtimeSvc := service.NewRealtimeService()
	toolLogEvents, stopToolLogEvents := logging.SubscribeToolLogs(256)
	toolLogEventsCompleted := make(chan struct{})
	go func() {
		defer close(toolLogEventsCompleted)
		for entry := range toolLogEvents {
			realtimeSvc.Broadcast("tool.log", entry)
		}
	}()

	coreLogSvc := service.NewCoreLogService()
	routeRuleSvc := service.NewRouteRuleService(db, options.Paths, realtimeSvc)
	singboxSvc := service.NewSingboxService(options.Paths, realtimeSvc, coreLogSvc, db)
	singboxSvc.SetMobileVPN(options.MobileVPN)
	singboxSvc.SetRuleSetContentService(routeRuleSvc)
	sshHostSvc, err := service.NewSSHHostService(db, options.Paths, singboxSvc)
	if err != nil {
		stopToolLogEvents()
		<-toolLogEventsCompleted
		_ = db.Close()
		return nil, fmt.Errorf("initialize SSH host service: %w", err)
	}
	sshHostSvc.SetRealtimeService(realtimeSvc)
	if err := singboxSvc.RecoverStaleState(); err != nil {
		logging.Error("core.cleanup", "Could not clean up stale sing-box network state on startup: %v", err)
	}
	runtimeSvc := service.NewRuntimeService(options.Paths, db, singboxSvc)
	singboxSvc.SetBeforeStopHook(runtimeSvc.SampleTraffic)
	configSvc := service.NewConfigService(options.Paths, db, realtimeSvc)
	dnsSvc := service.NewDNSService(db, options.Paths)
	dnsSvc.SetRuleSetContentService(routeRuleSvc)
	if migrated, migrateErr := configSvc.MigrateCompatibility(""); migrateErr != nil {
		logging.Error("config.migrate", "Configuration compatibility migration failed on startup: %v", migrateErr)
	} else if migrated {
		logging.Info("config.migrate", "Configuration compatibility migration completed on startup")
	}
	if _, migrateErr := dnsSvc.MigrateIndependentCache(""); migrateErr != nil {
		logging.Error("dns.global.migrate", "DNS cache configuration migration failed on startup: %v", migrateErr)
	}
	if err := singboxSvc.PreserveSelectedCoreConfig(); err != nil {
		logging.Error("core.config", "Could not preserve the previous configuration snapshot: %v", err)
	}
	if _, backupErr := configSvc.ListBackups(); backupErr != nil {
		logging.Error("config.backup", "Could not organize configuration backups on startup: %v", backupErr)
	}
	if count, cleanupErr := options.Paths.CleanLegacyDashboardFiles(); cleanupErr != nil {
		logging.Error("application.start", "Legacy dashboard cleanup incomplete after removing %d entries: %v", count, cleanupErr)
	} else if count > 0 {
		logging.Info("application.start", "Removed %d legacy dashboard entries", count)
	}

	settingsSvc := service.NewSettingsService(db)
	experimentalSettings, _ := settingsSvc.GetExperimentalSettings()
	if experimentalSettings == nil || experimentalSettings.ClashAPIPort == "" {
		logging.Info("application.start", "Initializing default experimental settings")
		defaultSettings := &model.ExperimentalSettings{
			ClashAPIEnabled:   true,
			ClashAPIPort:      "9090",
			CacheFileEnabled:  true,
			CacheFileStoreDNS: true,
		}
		if settingsErr := settingsSvc.SetExperimentalSettings(defaultSettings); settingsErr != nil {
			logging.Info("application.start", "Could not initialize default experimental settings: %v", settingsErr)
		}
	}

	subscriptionSvc := service.NewSubscriptionService(db, realtimeSvc)
	nodeSvc := service.NewNodeService(db)
	nodeSvc.SetRealtimeService(realtimeSvc)
	nodeSvc.SetCoreDelayProbe(singboxSvc.ProbeOutboundDelay)
	nodeSvc.SetCoreExitIPProbe(singboxSvc.ProbeNodeExitIP)
	settingsSvc.SetGeoSourcePreparer(routeRuleSvc)
	proxyCollectionSvc := service.NewProxyCollectionService(db, realtimeSvc)
	proxyCollectionSvc.SetCoreDelayProbe(singboxSvc.ProbeProxyDelay)
	routeRuleSvc.SetProxyCollectionService(proxyCollectionSvc)
	configGenSvc := service.NewConfigGeneratorService(db, options.Paths, singboxSvc)
	configGenSvc.SetRuntimeAPISecret(coreAPIToken)
	configSvc.SetDefaultGenerator(configGenSvc)
	nodeExposureSvc := service.NewNodeExposureService(db)
	nodeExposureSvc.SetManagementListenAddr(options.ListenAddr)
	nodeExposureRuntime := service.NewEmbeddedNodeExposureRuntime(singboxSvc)
	nodeExposureSvc.SetRuntimeDependencies(nodeExposureRuntime, singboxSvc)
	singboxSvc.SetRuntimeAPISecret(coreAPIToken)
	singboxSvc.SetStartHooks(configGenSvc.EnsureInitialConfig, nodeExposureSvc.SyncRuntime)
	settingsSvc.SetModeDependencies(singboxSvc, configGenSvc)
	settingsSvc.SetConnectivitySettingsHook(proxyCollectionSvc.RefreshHealthCheckJobs)
	reconcileSvc := service.NewConfigReconcileService(configGenSvc, realtimeSvc)
	coreRestartSvc := service.NewCoreRestartScheduler(db, singboxSvc, configGenSvc, realtimeSvc)
	appUpdateSvc := service.NewAppUpdateService(db, options.Paths, singboxSvc, realtimeSvc)
	if updater, ok := options.MobileVPN.(service.MobileAppUpdater); ok {
		appUpdateSvc.SetMobileUpdater(updater)
	}
	nodeGroupSvc := service.NewNodeGroupService(db)
	if _, err := nodeGroupSvc.AutoGroup(); err != nil {
		logging.Error("node_group.auto_group", "Automatic grouping by region failed on startup: %v", err)
	}
	subscriptionSvc.SetConfigReconciler(reconcileSvc)
	routeRuleSvc.SetConfigReconciler(reconcileSvc)

	gin.SetMode(gin.ReleaseMode)
	router := gin.New()
	router.Use(
		gin.LoggerWithWriter(accessTokenRedactingWriter{Writer: gin.DefaultWriter}),
		gin.RecoveryWithWriter(accessTokenRedactingWriter{Writer: gin.DefaultErrorWriter}),
	)
	router.Use(apiresponse.UseLanguage(settingsSvc.GetLanguage), api.SecurityMiddleware(options.APIToken))
	api.RegisterSSHMCPRoutes(router, service.NewSSHMCPService(db), sshHostSvc)
	ackTierTrustedNode := service.NewAckTierTrustedNodeService(singboxSvc)
	var ai service.AIGateway
	ai.Configure(db, options.Paths)
	ai.ConfigureNetwork(singboxSvc, nil)
	ai.SetRealtime(realtimeSvc)
	api.RegisterRoutes(router, runtimeSvc, singboxSvc, configSvc, settingsSvc, subscriptionSvc, nodeSvc, nodeExposureSvc, routeRuleSvc, proxyCollectionSvc, configGenSvc, realtimeSvc, coreLogSvc, dnsSvc, nodeGroupSvc, reconcileSvc, coreRestartSvc, appUpdateSvc, sshHostSvc, ackTierTrustedNode, &ai)
	ackTierCenter, centerErr := service.NewAckTierCenterService(service.AckTierCenterConfigFromEnv())
	if centerErr != nil {
		logging.Error("acktier.center.config", "Could not configure center management: %v", centerErr)
	}
	api.RegisterAckTierCenterRoutes(router, ackTierCenter, centerErr, options.APIToken == "")
	api.RegisterAckTierTrustedNodeRoutes(router, ackTierTrustedNode)
	api.RegisterMCPRoutes(router, service.NewMCPService(db), options.APIToken)
	if err := registerWebUI(router); err != nil {
		if ackTierTrustedNode != nil {
			ackTierTrustedNode.Close()
		}
		reconcileSvc.Close()
		stopToolLogEvents()
		<-toolLogEventsCompleted
		_ = db.Close()
		return nil, err
	}

	bgCtx, cancelBg := context.WithCancel(context.Background())
	return &Application{
		paths:                  options.Paths,
		handler:                router,
		store:                  db,
		realtime:               realtimeSvc,
		singbox:                singboxSvc,
		configGen:              configGenSvc,
		runtime:                runtimeSvc,
		appUpdate:              appUpdateSvc,
		reconcile:              reconcileSvc,
		coreRestart:            coreRestartSvc,
		subscription:           subscriptionSvc,
		routeRule:              routeRuleSvc,
		proxyCollection:        proxyCollectionSvc,
		sshHost:                sshHostSvc,
		nodes:                  nodeSvc,
		ai:                     &ai,
		ackTierTrustedNode:     ackTierTrustedNode,
		stopToolLogEvents:      stopToolLogEvents,
		toolLogEventsCompleted: toolLogEventsCompleted,
		bgCtx:                  bgCtx,
		cancelBg:               cancelBg,
	}, nil
}

func (app *Application) Handler() http.Handler {
	return app.handler
}

func (app *Application) Start() error {
	app.lifecycleMu.Lock()
	defer app.lifecycleMu.Unlock()
	if app.closed {
		return ErrClosed
	}
	if app.started {
		return nil
	}
	if err := app.coreRestart.StartScheduler(); err != nil {
		logging.Error("core.restart_scheduler", "Failed to restart scheduler start core time: %v", err)
	}
	app.subscription.StartScheduler()
	app.routeRule.StartScheduler()
	app.proxyCollection.StartScheduler()
	app.runtime.StartTrafficRecording()
	app.stopProcdWatchdog = app.singbox.StartProcdWatchdog()
	if app.ackTierTrustedNode != nil {
		app.ackTierTrustedNode.Start()
	}
	app.started = true
	logging.Info("application.start", "backend schedulers started")
	return nil
}

// RestoreCoreAfterUpdate clears the obsolete update hint before normal core startup.
func (app *Application) RestoreCoreAfterUpdate() {
	app.lifecycleMu.Lock()
	defer app.lifecycleMu.Unlock()
	if app.closed {
		return
	}
	app.appUpdate.DiscardLegacyCoreRestoreMarker()
}

func (app *Application) StartCoreIfConfigured() error {
	app.lifecycleMu.Lock()
	defer app.lifecycleMu.Unlock()
	if app.closed {
		return ErrClosed
	}
	settings, err := app.store.GetGeneralSettings()
	if err != nil {
		return fmt.Errorf("load general settings: %w", err)
	}
	return app.singbox.StartIfConfigured(settings.AutoStartCore)
}

// ResumeAckTierAsync coalesces backend startup and an immediate VPN connect.
// Explicit VPN disconnect cancels pending retries without forgetting the profile.
func (app *Application) ResumeAckTierAsync() {
	app.resumeMu.Lock()
	defer app.resumeMu.Unlock()
	if app.bgCtx == nil || app.bgCtx.Err() != nil || (app.resumeCtx != nil && app.resumeCtx.Err() == nil) {
		return
	}
	ctx, cancel := context.WithCancel(app.bgCtx)
	app.resumeCtx, app.cancelResume = ctx, cancel
	go func() {
		defer cancel()
		app.singbox.ResumeAckTier(ctx)
	}()
}

// AckTierResumePending lets Android retain its foreground service during
// recovery without blocking the VPN worker that also handles disconnect.
func (app *Application) AckTierResumePending() bool {
	app.resumeMu.Lock()
	defer app.resumeMu.Unlock()
	return app.resumeCtx != nil && app.resumeCtx.Err() == nil
}

// WaitForAckTierResume lets a native VPN host defer teardown on a failed
// proxy start. It never starts a new attempt or holds a lock while waiting.
func (app *Application) WaitForAckTierResume(ctx context.Context) {
	app.resumeMu.Lock()
	resume := app.resumeCtx
	app.resumeMu.Unlock()
	if resume != nil {
		select {
		case <-resume.Done():
		case <-ctx.Done():
		}
	}
}

func (app *Application) cancelAckTierResume() {
	app.resumeMu.Lock()
	defer app.resumeMu.Unlock()
	if app.cancelResume != nil {
		app.cancelResume()
	}
}

// ConnectVPN starts the configured core after the OS has authorized the host.
func (app *Application) ConnectVPN() error {
	app.lifecycleMu.Lock()
	defer app.lifecycleMu.Unlock()
	if app.closed {
		return ErrClosed
	}
	app.ResumeAckTierAsync()
	if !app.singbox.IsRunning() {
		if !app.paths.HasActiveConfigFile() {
			if err := app.configGen.EnsureInitialConfig(); err != nil {
				logging.Error("mobile.vpn", "initial managed configuration failed")
				return fmt.Errorf("prepare VPN configuration: %w", err)
			}
		}
		if _, err := app.reconcile.Start(app.singbox); err != nil {
			return err
		}
	}
	if err := app.singbox.CheckMobileProxyTunnel(); err != nil {
		// DisconnectVPN would also cancel a pending or active mesh session.
		_, stopErr := app.singbox.Stop()
		return errors.Join(err, stopErr)
	}
	return nil
}

func (app *Application) DisconnectVPN() error {
	app.lifecycleMu.Lock()
	defer app.lifecycleMu.Unlock()
	if app.closed {
		return nil
	}
	app.cancelAckTierResume()
	meshErr := app.singbox.SuspendAckTier()
	if !app.singbox.IsRunning() {
		return meshErr
	}
	_, stopErr := app.singbox.Stop()
	return errors.Join(stopErr, meshErr)
}

// PrepareShutdown stops background work and the managed core without closing the store.
// The HTTP server can then drain in-flight requests before Close releases shared resources.
func (app *Application) PrepareShutdown() {
	if app.ai != nil {
		app.ai.Close()
	}
	if app.cancelBg != nil {
		app.cancelBg()
	}
	// Automatic recovery holds lifecycleMu while waiting for a legacy
	// installer. Signal it before waiting on that same lock.
	app.singbox.BeginShutdown()
	app.lifecycleMu.Lock()
	defer app.lifecycleMu.Unlock()
	if app.closed {
		return
	}
	app.closed = true
	if app.appUpdate != nil {
		app.appUpdate.StopMobileUpdates()
	}
	if app.ackTierTrustedNode != nil {
		app.ackTierTrustedNode.Close()
	}
	if app.nodes != nil {
		app.nodes.StopTraceroutes()
	}
	app.sshHost.Close()
	if app.started {
		app.stopProcdWatchdog()
		app.coreRestart.StopScheduler()
		app.proxyCollection.StopScheduler()
		app.routeRule.StopScheduler()
		app.subscription.StopScheduler()
		app.started = false
	}
	if _, err := app.singbox.Shutdown(); err != nil {
		app.shutdownErr = err
		logging.Error("application.shutdown", "stop sing-box during shutdown: %v", err)
	}
	app.runtime.StopTrafficRecording()
	logging.Info("application.shutdown", "backend background work stopped")
}

func (app *Application) Close() error {
	app.closeOnce.Do(func() {
		app.PrepareShutdown()
		app.reconcile.Close()
		app.stopToolLogEvents()
		<-app.toolLogEventsCompleted
		app.closeErr = errors.Join(app.shutdownErr, app.store.Close())
		if app.closeErr != nil {
			logging.Error("application.shutdown", "close application failed: %v", app.closeErr)
		}
	})
	return app.closeErr
}
