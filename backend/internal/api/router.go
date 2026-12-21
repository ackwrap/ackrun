package api

import (
	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/handler"
	"github.com/ackwrap/ackrun/internal/service"
)

func RegisterRoutes(
	r *gin.Engine,
	runtimeSvc *service.RuntimeService,
	singboxSvc *service.SingboxService,
	configSvc *service.ConfigService,
	settingsSvc *service.SettingsService,
	subscriptionSvc *service.SubscriptionService,
	nodeSvc *service.NodeService,
	nodeExposureSvc *service.NodeExposureService,
	routeRuleSvc *service.RouteRuleService,
	proxyCollectionSvc *service.ProxyCollectionService,
	configGenSvc *service.ConfigGeneratorService,
	realtimeSvc *service.RealtimeService,
	coreLogSvc *service.CoreLogService,
	dnsSvc *service.DNSService,
	nodeGroupSvc *service.NodeGroupService,
	reconcileSvc *service.ConfigReconcileService,
	coreRestartSvc *service.CoreRestartScheduler,
	appUpdateSvc *service.AppUpdateService,
	sshHostSvc *service.SSHHostService,
	ackTierTrustedNode *service.AckTierTrustedNodeService,
	ai *service.AIGateway,
) {
	runtimeH := handler.NewRuntimeHandler(runtimeSvc)
	installerH := &handler.InstallerHandler{}
	coreH := handler.NewCoreHandler(singboxSvc)
	coreH.SetConfigReconciler(reconcileSvc)
	configH := handler.NewConfigHandler(configSvc)
	settingsH := handler.NewSettingsHandler(settingsSvc)
	settingsH.SetConfigReconciler(reconcileSvc)
	subscriptionH := handler.NewSubscriptionHandler(subscriptionSvc)
	nodeH := handler.NewNodeHandler(nodeSvc)
	nodeExposureH := handler.NewNodeExposureHandler(nodeExposureSvc)
	routeRuleH := handler.NewRouteRuleHandler(routeRuleSvc)
	proxyCollectionH := handler.NewProxyCollectionHandler(proxyCollectionSvc)
	configGenH := handler.NewConfigGeneratorHandler(configGenSvc)
	realtimeH := handler.NewRealtimeHandler(realtimeSvc, runtimeSvc, configSvc)
	realtimeH.SetConfigReconciler(reconcileSvc)
	logH := handler.NewLogHandler(coreLogSvc)
	dnsH := handler.NewDNSHandler(dnsSvc)
	nodeGroupH := handler.NewNodeGroupHandler(nodeGroupSvc)
	coreRestartH := handler.NewCoreRestartHandler(coreRestartSvc)
	appUpdateH := handler.NewAppUpdateHandler(appUpdateSvc)
	sshHostH := handler.NewSSHHostHandler(sshHostSvc)

	clashProxyH := handler.NewClashProxyHandler(singboxSvc)
	clashProxyH.SetDefaultProbeURL(func() string {
		settings, err := settingsSvc.GetConnectivitySettings()
		if err != nil || settings == nil {
			return ""
		}
		return settings.TestURL
	})

	v1 := r.Group("/api/v1")
	v1.Use(configMutationMiddleware(reconcileSvc))
	{
		aiH := &handler.AIHandler{Gateway: ai}
		v1.GET("/ai/status", requireLocalAI, aiH.Status)
		v1.POST("/ai/workspace", requireLocalAI, aiH.Edit)
		v1.POST("/ai/gateway/switch", requireLocalAI, aiH.Switch)
		v1.GET("/ai/history", requireLocalAI, aiH.History)
		v1.GET("/ai/quotas", requireLocalAI, aiH.Quotas)
		v1.GET("/ai/models", requireLocalAI, aiH.Models)
		v1.POST("/ai/providers/test", requireLocalAI, aiH.TestProvider)
		v1.POST("/ai/gateway/start", requireLocalAI, aiH.Start)
		v1.POST("/ai/gateway/stop", requireLocalAI, aiH.Stop)
		v1.GET("/runtime", runtimeH.GetStatus)
		v1.GET("/runtime/summary", runtimeH.GetSummary)
		v1.GET("/runtime/network", runtimeH.GetNetworkStatus)
		v1.POST("/runtime/network-checkup", runtimeH.NetworkCheckup)
		v1.GET("/runtime/traffic-insights", runtimeH.GetTrafficInsights)
		v1.DELETE("/runtime/traffic-insights", runtimeH.ResetTrafficInsights)

		v1.GET("/installer/sing-box", installerH.GetStatus)
		v1.POST("/installer/sing-box/install", installerH.Install)

		v1.GET("/config/status", configH.GetStatus)
		v1.GET("/config/files", configH.ListFiles)
		v1.GET("/config/backups", configH.ListBackups)
		v1.PUT("/config/active", configH.SetActive)
		v1.POST("/config/default", configH.GenerateDefault)
		v1.POST("/config/rules/update", configH.UpdateRules)
		v1.POST("/config/backup", configH.Backup)
		v1.POST("/config/restore", configH.Restore)

		v1.POST("/core/start", coreH.Start)
		v1.POST("/core/stop", coreH.Stop)
		v1.POST("/core/restart", coreH.Restart)
		v1.POST("/core/reload-config", coreH.ReloadConfig)
		v1.GET("/settings/local-traffic-protection", coreH.GetLocalTrafficProtection)
		v1.PUT("/settings/local-traffic-protection", coreH.SetLocalTrafficProtection)
		v1.GET("/acktier", coreH.AckTierStatus)
		v1.POST("/acktier/start", coreH.StartAckTier)
		v1.POST("/acktier/stop", coreH.StopAckTier)
		v1.GET("/acktier/overview", coreH.AckTierOverview)
		v1.GET("/acktier/preferences", coreH.AckTierPreferences)
		v1.PUT("/acktier/preferences", coreH.SaveAckTierPreferences)
		v1.PUT("/acktier/transport-listeners", coreH.SaveAckTierTransportListeners)
		v1.DELETE("/acktier/enrollment", ackTierEnrollmentDeleteHandlers(singboxSvc, ackTierTrustedNode)...)
		v1.POST("/acktier/restart", coreH.RestartAckTier)
		p2pAccess := requireAckTierSignerAccess(true)
		v1.POST("/acktier/p2p/init", p2pAccess, coreH.InitAckTierP2P)
		v1.POST("/acktier/p2p/join", p2pAccess, coreH.JoinAckTierP2P)
		v1.POST("/acktier/p2p/resume", p2pAccess, coreH.ResumeAckTierP2P)
		v1.POST("/acktier/p2p/invite", p2pAccess, coreH.InviteAckTierP2P)
		v1.POST("/acktier/p2p/approve", p2pAccess, coreH.ApproveAckTierP2P)
		v1.POST("/acktier/p2p/revoke", p2pAccess, coreH.RevokeAckTierP2P)
		v1.POST("/acktier/p2p/recovery/export", p2pAccess, coreH.ExportAckTierP2P)
		v1.POST("/acktier/p2p/recovery/import", p2pAccess, coreH.ImportAckTierP2P)
		v1.GET("/acktier/p2p/policy", p2pAccess, coreH.GetAckTierP2PPolicy)
		v1.PUT("/acktier/p2p/policy", p2pAccess, coreH.PublishAckTierP2PPolicy)
		v1.DELETE("/acktier/p2p/enrollment", p2pAccess, coreH.DeleteAckTierP2P)
		v1.PUT("/acktier/peer-transport", coreH.SetAckTierPeerTransport)
		v1.PUT("/acktier/peer-relay", coreH.SetAckTierPeerRelay)
		v1.PUT("/acktier/trust", coreH.SaveAckTierOwnerTrust)
		v1.POST("/acktier/ping", coreH.AckTierPing)
		v1.POST("/acktier/netcheck", coreH.AckTierNetCheck)
		v1.GET("/acktier/dns", coreH.AckTierLookupDNS)
		v1.POST("/acktier/network-change", coreH.AckTierRefreshNetwork)
		v1.GET("/acktier/logs", coreH.AckTierLogs)
		v1.GET("/settings/core-restart", coreRestartH.GetSettings)
		v1.PUT("/settings/core-restart", coreRestartH.UpdateSettings)
		v1.GET("/logs/core", logH.ListCore)
		v1.DELETE("/logs/core", logH.ClearCore)
		v1.GET("/logs/tool", logH.ListTool)
		v1.DELETE("/logs/tool", logH.ClearTool)

		v1.GET("/settings/update", settingsH.GetUpdateSettings)
		v1.PUT("/settings/update", settingsH.SetUpdateSettings)
		v1.GET("/settings/language", settingsH.GetLanguage)
		v1.PUT("/settings/language", settingsH.SetLanguage)
		v1.GET("/app/update", appUpdateH.Check)
		v1.GET("/app/update/status", appUpdateH.Status)
		v1.POST("/app/update", appUpdateH.Install)
		v1.GET("/settings/traffic-bypass", settingsH.GetTrafficBypassSettings)
		v1.PUT("/settings/traffic-bypass", settingsH.SetTrafficBypassSettings)
		v1.GET("/settings/log", settingsH.GetLogSettings)
		v1.PUT("/settings/log", settingsH.SetLogSettings)
		v1.GET("/settings/connectivity", settingsH.GetConnectivitySettings)
		v1.PUT("/settings/connectivity", settingsH.SetConnectivitySettings)
		v1.GET("/settings/connectivity-targets", settingsH.ListConnectivityTargets)
		v1.POST("/settings/connectivity-targets", settingsH.CreateConnectivityTarget)
		v1.PUT("/settings/connectivity-targets/:id", settingsH.UpdateConnectivityTarget)
		v1.DELETE("/settings/connectivity-targets/:id", settingsH.DeleteConnectivityTarget)
		v1.GET("/settings/geoip-providers", settingsH.ListGeoIPProviders)
		v1.POST("/settings/geoip-providers", settingsH.CreateGeoIPProvider)
		v1.PUT("/settings/geoip-providers/:id", settingsH.UpdateGeoIPProvider)
		v1.DELETE("/settings/geoip-providers/:id", settingsH.DeleteGeoIPProvider)
		v1.GET("/settings/ntp", settingsH.GetNTPSettings)
		v1.PUT("/settings/ntp", settingsH.SetNTPSettings)
		v1.GET("/settings/general", settingsH.GetGeneralSettings)
		v1.PUT("/settings/general", settingsH.SetGeneralSettings)
		v1.GET("/settings/mixed-inbound", settingsH.GetMixedInboundSettings)
		v1.PUT("/settings/mixed-inbound", settingsH.SetMixedInboundSettings)
		v1.GET("/settings/dns", settingsH.GetDNSSettings)
		v1.PUT("/settings/dns", settingsH.SetDNSSettings)
		v1.GET("/settings/inbound-mode", settingsH.GetInboundMode)
		v1.PUT("/settings/inbound-mode", settingsH.SetInboundMode)
		v1.GET("/settings/proxy-mode", settingsH.GetProxyMode)
		v1.PUT("/settings/proxy-mode", settingsH.SetProxyMode)
		v1.GET("/settings/experimental", settingsH.GetExperimentalSettings)
		v1.PUT("/settings/experimental", settingsH.SetExperimentalSettings)
		v1.GET("/settings/node-filters", settingsH.ListNodeFilters)
		v1.POST("/settings/node-filters", settingsH.CreateNodeFilter)
		v1.PUT("/settings/node-filters/:id", settingsH.UpdateNodeFilter)
		v1.DELETE("/settings/node-filters/:id", settingsH.DeleteNodeFilter)

		v1.GET("/subscriptions", subscriptionH.List)
		v1.GET("/subscriptions/user-agents", subscriptionH.UserAgentOptions)
		v1.POST("/subscriptions", subscriptionH.Create)
		v1.POST("/subscriptions/sync", subscriptionH.SyncAll)
		v1.PUT("/subscriptions/:id", subscriptionH.Update)
		v1.DELETE("/subscriptions/:id", subscriptionH.Delete)
		v1.POST("/subscriptions/:id/sync", subscriptionH.Sync)

		v1.GET("/nodes/facets", nodeH.Facets)
		v1.GET("/nodes", nodeH.List)
		v1.GET("/nodes/:id/share", nodeH.Share)
		v1.POST("/nodes/import/preview", nodeH.ImportPreview)
		v1.POST("/nodes/import", nodeH.Import)
		v1.POST("/nodes/tcping", nodeH.TCPing)
		v1.POST("/nodes/:uid/exit-ip", nodeH.ExitIP)
		v1.POST("/nodes/:uid/traceroute", nodeH.Traceroute)
		v1.DELETE("/nodes/:uid/traceroute/:traceID", nodeH.CancelTraceroute)
		v1.POST("/nodes/add-emoji", nodeH.AddEmoji)
		v1.POST("/nodes/flag", nodeH.InferFlag)
		v1.POST("/nodes/flags", nodeH.InferFlags)
		v1.POST("/nodes/batch-rename", nodeH.BatchRename)
		v1.POST("/nodes/batch-delete", nodeH.BatchDelete)
		v1.PUT("/nodes/:uid/enabled", nodeH.SetEnabled)
		v1.PUT("/nodes/:uid/preferred", nodeH.SetPreferred)

		registerNodeExposureRoutes(v1, nodeExposureH)
		registerSSHHostRoutes(v1, sshHostH)

		v1.GET("/collections", proxyCollectionH.List)
		v1.POST("/collections", proxyCollectionH.Create)
		v1.POST("/collections/reorder", proxyCollectionH.Reorder)
		v1.GET("/collections/:id", proxyCollectionH.Get)
		v1.PUT("/collections/:id", proxyCollectionH.Update)
		v1.DELETE("/collections/:id", proxyCollectionH.Delete)
		v1.PUT("/collections/:id/enabled", proxyCollectionH.ToggleEnabled)
		v1.POST("/collections/:id/test", proxyCollectionH.Test)

		v1.GET("/config/reconcile", coreH.ConfigReconcile)
		v1.POST("/config/reconcile", coreH.ResolveConfig)
		v1.GET("/config/generate", configGenH.GetGenerateRequest)
		v1.POST("/config/generate", configGenH.Generate)
		v1.GET("/config/preview", configGenH.Preview)
		v1.POST("/config/apply", configGenH.Apply)

		v1.GET("/rules", routeRuleH.List)
		v1.GET("/rules/strategies", routeRuleH.Strategies)
		v1.GET("/rules/share", routeRuleH.Share)
		v1.POST("/rules/import", routeRuleH.Import)
		v1.POST("/rules", routeRuleH.Create)
		v1.GET("/rules/subscriptions", routeRuleH.ListSubscriptions)
		v1.POST("/rules/subscriptions", routeRuleH.CreateSubscription)
		v1.POST("/rules/subscriptions/sync", routeRuleH.SyncAllSubscriptions)
		v1.GET("/rules/subscriptions/:id/content", routeRuleH.SubscriptionContent)
		v1.POST("/rules/subscriptions/:id/sync", routeRuleH.SyncSubscription)
		v1.PUT("/rules/subscriptions/:id", routeRuleH.UpdateSubscription)
		v1.DELETE("/rules/subscriptions/:id", routeRuleH.DeleteSubscription)
		v1.GET("/rules/geo", routeRuleH.ListGeoAssets)
		v1.GET("/rules/geo/tags", routeRuleH.GeoTags)
		v1.GET("/rules/geo/domains", routeRuleH.GeoDomains)
		v1.GET("/rules/geo/lookup", routeRuleH.GeoLookup)
		v1.GET("/rules/geo/rule-sets/:tag/content", routeRuleH.GeneratedGeoRuleSetContent)
		v1.POST("/rules/geo/sync", routeRuleH.SyncAllGeoAssets)
		v1.PUT("/rules/geo/:id", routeRuleH.UpdateGeoAsset)
		v1.POST("/rules/geo/:id/sync", routeRuleH.SyncGeoAsset)
		v1.POST("/rules/reorder", routeRuleH.Reorder)
		v1.GET("/rules/preview", routeRuleH.Preview)
		v1.PUT("/rules/:id", routeRuleH.Update)
		v1.DELETE("/rules/:id", routeRuleH.Delete)

		v1.GET("/dns/servers", dnsH.ListDNSServers)
		v1.POST("/dns/servers", dnsH.CreateDNSServer)
		v1.POST("/dns/servers/reorder", dnsH.ReorderDNSServers)
		v1.GET("/dns/servers/:id", dnsH.GetDNSServer)
		v1.PUT("/dns/servers/:id", dnsH.UpdateDNSServer)
		v1.DELETE("/dns/servers/:id", dnsH.DeleteDNSServer)

		v1.GET("/dns/hosts", dnsH.ListDNSHosts)
		v1.POST("/dns/hosts", dnsH.CreateDNSHost)
		v1.GET("/dns/hosts/:id", dnsH.GetDNSHost)
		v1.PUT("/dns/hosts/:id", dnsH.UpdateDNSHost)
		v1.DELETE("/dns/hosts/:id", dnsH.DeleteDNSHost)

		v1.GET("/dns/rules", dnsH.ListDNSRules)
		v1.POST("/dns/rules", dnsH.CreateDNSRule)
		v1.POST("/dns/rules/reorder", dnsH.ReorderDNSRules)
		v1.GET("/dns/rules/:id", dnsH.GetDNSRule)
		v1.PUT("/dns/rules/:id", dnsH.UpdateDNSRule)
		v1.DELETE("/dns/rules/:id", dnsH.DeleteDNSRule)

		v1.GET("/dns/global", dnsH.GetDNSGlobalSettings)
		v1.PUT("/dns/global", dnsH.SetDNSGlobalSettings)

		v1.GET("/node-groups", nodeGroupH.List)
		v1.POST("/node-groups", nodeGroupH.Create)
		v1.POST("/node-groups/reorder", nodeGroupH.Reorder)
		v1.POST("/node-groups/batch-delete", nodeGroupH.BatchDelete)
		v1.GET("/node-groups/preview", nodeGroupH.PreviewMatches)
		v1.POST("/node-groups/quick-setup", nodeGroupH.QuickSetup)
		v1.GET("/node-groups/:id", nodeGroupH.Get)
		v1.PUT("/node-groups/:id", nodeGroupH.Update)
		v1.DELETE("/node-groups/:id", nodeGroupH.Delete)

		v1.GET("/realtime/ws", realtimeH.HandleWS)

		// 控制面板统计与策略组测速使用的 Clash API。
		v1.GET("/clash/traffic", clashProxyH.Read)
		v1.GET("/clash/connections", clashProxyH.Read)
		v1.GET("/clash/proxies", clashProxyH.Read)
		v1.GET("/clash/proxies/*name", clashProxyH.ProxySubroute)
		v1.PUT("/clash/proxies/*name", clashProxyH.SelectProxy)
		v1.GET("/clash/group/*name", clashProxyH.GroupSubroute)
	}
}

func registerNodeExposureRoutes(group *gin.RouterGroup, nodeExposureH *handler.NodeExposureHandler) {
	group.GET("/advanced/node-exposures", nodeExposureH.List)
	group.GET("/advanced/node-exposures/:id/share", nodeExposureH.Share)
	group.POST("/advanced/node-exposures", nodeExposureH.Create)
	group.PUT("/advanced/node-exposures/:id", nodeExposureH.Update)
	group.DELETE("/advanced/node-exposures/:id", nodeExposureH.Delete)
}

func registerSSHHostRoutes(group *gin.RouterGroup, sshHostH *handler.SSHHostHandler) {
	group.GET("/advanced/ssh/settings", sshHostH.GetPrivacySettings)
	group.PUT("/advanced/ssh/settings", sshHostH.UpdatePrivacySettings)
	group.GET("/advanced/ssh/hosts", sshHostH.ListHosts)
	group.POST("/advanced/ssh/hosts", sshHostH.CreateHost)
	group.POST("/advanced/ssh/hosts/import", sshHostH.ImportHost)
	group.POST("/advanced/ssh/hosts/share", sshHostH.ShareHosts)
	group.GET("/advanced/ssh/hosts/:id", sshHostH.GetHost)
	group.PUT("/advanced/ssh/hosts/:id", sshHostH.UpdateHost)
	group.DELETE("/advanced/ssh/hosts/:id", sshHostH.DeleteHost)
	group.POST("/advanced/ssh/hosts/:id/share", sshHostH.ShareHost)
	group.POST("/advanced/ssh/hosts/:id/test", sshHostH.TestHost)
	group.POST("/advanced/ssh/hosts/:id/sing-box/install", sshHostH.InstallSingbox)
	group.POST("/advanced/ssh/hosts/:id/sing-box/deploy", sshHostH.DeploySingbox)
	group.POST("/advanced/ssh/hosts/:id/sessions", sshHostH.CreateSession)
	group.DELETE("/advanced/ssh/sessions/:sessionID", sshHostH.DeleteSession)
	group.GET("/advanced/ssh/sessions/:sessionID/monitor", sshHostH.GetSessionMonitor)
	group.GET("/advanced/ssh/sessions/:sessionID/details", sshHostH.GetSessionDetails)
	group.GET("/advanced/ssh/sessions/:sessionID/sftp", sshHostH.ListSFTP)
	group.POST("/advanced/ssh/sessions/:sessionID/sftp/mkdir", sshHostH.CreateSFTPDirectory)
	group.POST("/advanced/ssh/sessions/:sessionID/sftp/touch", sshHostH.CreateSFTPFile)
	group.POST("/advanced/ssh/sessions/:sessionID/sftp/rename", sshHostH.RenameSFTP)
	group.POST("/advanced/ssh/sessions/:sessionID/sftp/copy", sshHostH.CopySFTP)
	group.GET("/advanced/ssh/sessions/:sessionID/sftp/text", sshHostH.ReadSFTPText)
	group.PUT("/advanced/ssh/sessions/:sessionID/sftp/text", sshHostH.WriteSFTPText)
	group.DELETE("/advanced/ssh/sessions/:sessionID/sftp", sshHostH.DeleteSFTP)
	group.POST("/advanced/ssh/sessions/:sessionID/sftp/upload", sshHostH.UploadSFTP)
	group.GET("/advanced/ssh/sessions/:sessionID/sftp/download", sshHostH.DownloadSFTP)
	group.GET("/advanced/ssh/hosts/:id/host-key", sshHostH.GetHostKey)
	group.POST("/advanced/ssh/hosts/:id/host-key/trust", sshHostH.TrustHostKey)
	group.POST("/advanced/ssh/hosts/:id/host-key/rotate", sshHostH.RotateHostKey)
	group.DELETE("/advanced/ssh/hosts/:id/host-key", sshHostH.DeleteHostKey)
	group.GET("/advanced/ssh/credentials", sshHostH.ListCredentials)
	group.POST("/advanced/ssh/credentials", sshHostH.CreateCredential)
	group.POST("/advanced/ssh/credentials/:id/reveal-password", requireSSHPasswordAccess, sshHostH.RevealCredentialPassword)
	group.PUT("/advanced/ssh/credentials/:id", sshHostH.UpdateCredential)
	group.DELETE("/advanced/ssh/credentials/:id", sshHostH.DeleteCredential)
}
