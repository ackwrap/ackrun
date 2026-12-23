package service

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/buildinfo"
	"github.com/ackwrap/ackrun/internal/httpclient"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

const (
	ackwrapLatestReleaseURL  = "https://api.github.com/repos/ackwrap/ackrun/releases/latest"
	appUpdateMaxSize         = 128 << 20
	appUpdateLogMaxSize      = 64 << 10
	appUpdateDownloadTimeout = 10 * time.Minute
	appUpdateLockMaxAge      = 30 * time.Minute
)

var (
	ErrAppUpdateUnavailable    = errors.New("No Ackwrap update to install")
	ErrAppUpdateUnsupported    = errors.New("The current platform does not support automatic updates")
	ErrAppUpdateInProgress     = errors.New("Ackwrap update is in progress")
	ErrAppUpdateVersionChanged = errors.New("The available version changed. Check for updates again")
)

type appUpdateCore interface {
	updateOutbounds() (*updateOutbounds, error)
	withAppUpdateProtection(launch func() error) error
}

type appReleaseAsset struct {
	Name        string `json:"name"`
	Digest      string `json:"digest"`
	Size        int64  `json:"size"`
	DownloadURL string `json:"browser_download_url"`
}

type appRelease struct {
	Version     string
	ReleaseURL  string
	PublishedAt string
	Assets      []appReleaseAsset
}

type AppUpdateService struct {
	store    *store.Store
	paths    *paths.Paths
	core     appUpdateCore
	realtime *RealtimeService

	mu       sync.Mutex
	updating bool

	releaseAPIURL      string
	goos               string
	goarch             string
	managedService     bool
	openWrtReleasePath string
	lookPath           func(string) (string, error)
	runCommand         func(context.Context, string, ...string) error
	launchInstaller    func(string) error
	mobileUpdater      MobileAppUpdater
	mobileClosing      bool
	mobileCancel       context.CancelFunc
	mobileDone         chan struct{}
}

func NewAppUpdateService(db *store.Store, p *paths.Paths, core appUpdateCore, realtime *RealtimeService) *AppUpdateService {
	service := &AppUpdateService{
		store:              db,
		paths:              p,
		core:               core,
		realtime:           realtime,
		releaseAPIURL:      ackwrapLatestReleaseURL,
		goos:               runtime.GOOS,
		goarch:             runtime.GOARCH,
		managedService:     os.Getenv("ACKWRAP_MANAGED_SERVICE") == "1",
		openWrtReleasePath: "/etc/openwrt_release",
		lookPath:           exec.LookPath,
	}
	service.runCommand = service.runLoggedCommand
	service.launchInstaller = service.launchOpenWrtInstaller
	return service
}

func (svc *AppUpdateService) Check(ctx context.Context) (*model.AppUpdateStatus, error) {
	logging.Info("app_update.check", "checking Ackwrap release")
	status, _, err := svc.check(ctx)
	if err != nil {
		logging.Error("app_update.check", "check failed: %v", err)
		return nil, err
	}
	svc.applyInstallState(status)
	logging.Info("app_update.check", "current=%s latest=%s update_available=%t", status.CurrentVersion, status.LatestVersion, status.UpdateAvailable)
	return status, nil
}

func (svc *AppUpdateService) packageType() string {
	switch {
	case svc.isMobileTarget():
		return "mobile"
	case svc.isOpenWrt():
		return "openwrt"
	case svc.managedService || svc.goos == "windows" || svc.goos == "darwin":
		return "desktop"
	default:
		return "service"
	}
}

func (svc *AppUpdateService) InstallStatus() *model.AppUpdateInstallStatus {
	status := &model.AppUpdateInstallStatus{
		PackageType:    svc.packageType(),
		Platform:       svc.goos,
		Architecture:   svc.goarch,
		CurrentVersion: strings.TrimPrefix(strings.TrimSpace(buildinfo.Version), "v"),
		InstallLog:     svc.readInstallLog(),
	}
	if svc.installInProgress() {
		status.Updating = true
		status.Message = "An update is being installed. Please wait"
		return status
	}
	result, err := os.ReadFile(svc.paths.AppUpdateResultPath())
	if err == nil && strings.TrimSpace(string(result)) != "" {
		status.UpdateError = strings.TrimSpace(string(result))
		status.Message = "The previous update failed to install"
	}
	return status
}

func (svc *AppUpdateService) isMobileTarget() bool {
	return svc.goos == "android" || svc.goos == "ios" || (svc.goos == "" && mobileOS())
}

func (svc *AppUpdateService) Install(ctx context.Context) (*model.AppUpdateInstallResponse, error) {
	return svc.InstallVersion(ctx, "")
}

func (svc *AppUpdateService) InstallVersion(ctx context.Context, expected string) (response *model.AppUpdateInstallResponse, returnErr error) {
	mobileInstall := svc.canInstallMobile()
	if svc.isMobileTarget() && !mobileInstall {
		return nil, fmt.Errorf("%w: %s", ErrAppUpdateUnsupported, mobileManualUpdateGuidance)
	}
	openWrt := svc.isOpenWrt()
	if !mobileInstall && !openWrt && !svc.managedService {
		return nil, ErrAppUpdateUnsupported
	}
	if err := svc.beginUpdate(); err != nil {
		return nil, err
	}
	svc.appendInstallLog("Start checking for updates")
	launched := false
	defer func() {
		if returnErr != nil && !launched {
			svc.recordUpdateFailure(returnErr)
		}
		svc.mu.Lock()
		if !launched {
			os.Remove(svc.paths.AppUpdateLockPath())
		}
		svc.updating = false
		svc.mu.Unlock()
	}()

	status, release, err := svc.check(ctx)
	if err != nil {
		return nil, err
	}
	if expected != "" && expected != release.Version {
		return nil, ErrAppUpdateVersionChanged
	}
	if !status.UpdateAvailable {
		return nil, ErrAppUpdateUnavailable
	}
	if !status.CanInstall {
		return nil, fmt.Errorf("%w: %s", ErrAppUpdateUnsupported, status.Message)
	}
	asset := findAppUpdateAsset(release, status.AssetName)
	if asset == nil {
		return nil, fmt.Errorf("%w: release asset %s not found", ErrAppUpdateUnsupported, status.AssetName)
	}
	svc.appendInstallLog("Preparing to install v" + release.Version)

	settings, err := svc.store.GetUpdateSettings()
	if err != nil {
		return nil, fmt.Errorf("Could not read the update proxy settings: %w", err)
	}
	attempts, err := buildAppUpdateDownloadAttempts(settings, asset.DownloadURL)
	if err != nil {
		return nil, err
	}
	attempts, err = svc.routeUpdateRequests(attempts, asset.DownloadURL)
	if err != nil {
		return nil, err
	}
	if mobileInstall {
		if err := svc.startAndroidUpdate(attempts, *asset, release.Version); err != nil {
			return nil, err
		}
		launched = true
		return &model.AppUpdateInstallResponse{
			Success: true,
			Message: "The system update is being prepared",
			Version: release.Version,
		}, nil
	}
	if !openWrt {
		launched = true
		// The download routinely outlives the HTTP request. The worker
		// inherits ownership of both the update lock and the staged files.
		go svc.prepareDesktopUpdate(attempts, *asset, release.Version)
		return &model.AppUpdateInstallResponse{
			Success: true,
			Message: "The system update is being prepared",
			Version: release.Version,
		}, nil
	}
	staged, err := os.CreateTemp("", "ackwrap-update-*.ipk")
	if err != nil {
		return nil, fmt.Errorf("Could not create a temporary update file: %w", err)
	}
	stagedPath := staged.Name()
	if err := staged.Close(); err != nil {
		os.Remove(stagedPath)
		return nil, fmt.Errorf("Could not close the temporary update file: %w", err)
	}
	defer func() {
		if !launched {
			os.Remove(stagedPath)
		}
	}()

	svc.broadcast("downloading", 0, "")
	svc.appendInstallLog("Downloading " + asset.Name)
	logging.Info("app_update.download", "downloading %s via %s", asset.Name, attempts[0].name)
	if err := downloadAppUpdateAsset(ctx, attempts, stagedPath, *asset); err != nil {
		return nil, err
	}
	if err := verifyEmbeddedUpdatePackage(stagedPath, release.Version, appUpdateArchitecture(svc.goos, svc.goarch)); err != nil {
		return nil, fmt.Errorf("%w: %v", ErrAppUpdateUnsupported, err)
	}
	svc.appendInstallLog("Update package download complete, size, SHA-256 and embedded core package tag check")
	if err := svc.ensureNohup(ctx); err != nil {
		return nil, err
	}
	scriptPath, err := svc.writeOpenWrtInstallerScript(stagedPath, release.Version)
	if err != nil {
		return nil, err
	}
	if err := svc.launchProtectedInstaller(func() error { return svc.launchInstaller(scriptPath) }); err != nil {
		os.Remove(scriptPath)
		return nil, fmt.Errorf("Starting OpenWrt update installation failed: %w", err)
	}
	launched = true
	svc.appendInstallLog("Backstage installation process initiated")
	svc.broadcast("installing", 100, "")
	logging.Info("app_update.install", "update scheduled: platform=%s version=%s", svc.goos, release.Version)
	return &model.AppUpdateInstallResponse{
		Success: true,
		Message: "The update package has been verified. Ackwrap will restart after installation",
		Version: release.Version,
	}, nil
}

func (svc *AppUpdateService) recordUpdateFailure(err error) {
	svc.appendInstallLog("Could not prepare the update: " + err.Error())
	if writeErr := os.WriteFile(svc.paths.AppUpdateResultPath(), []byte(err.Error()+"\n"), 0600); writeErr != nil {
		logging.Error("app_update.install", "write update failure result failed: %v", writeErr)
	}
	logging.Error("app_update.install", "update preparation failed: %v", err)
	svc.broadcast("failed", 0, err.Error())
}

func (svc *AppUpdateService) launchProtectedInstaller(launch func() error) error {
	if svc.core == nil {
		return launch()
	}
	return svc.core.withAppUpdateProtection(launch)
}

func (svc *AppUpdateService) beginUpdate() error {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.updating || svc.installInProgress() {
		return ErrAppUpdateInProgress
	}
	lock, err := os.OpenFile(svc.paths.AppUpdateLockPath(), os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if errors.Is(err, os.ErrExist) {
		return ErrAppUpdateInProgress
	}
	if err != nil {
		return fmt.Errorf("Could not create the update lock: %w", err)
	}
	if _, err := fmt.Fprintf(lock, "%d\n", time.Now().Unix()); err != nil {
		lock.Close()
		os.Remove(svc.paths.AppUpdateLockPath())
		return fmt.Errorf("Writing to update lock failed: %w", err)
	}
	if err := lock.Close(); err != nil {
		os.Remove(svc.paths.AppUpdateLockPath())
		return fmt.Errorf("Could not close the update lock: %w", err)
	}
	os.Remove(svc.paths.AppUpdateResultPath())
	os.Remove(svc.paths.AppUpdateLogPath())
	svc.updating = true
	return nil
}

func (svc *AppUpdateService) installInProgress() bool {
	info, err := os.Stat(svc.paths.AppUpdateLockPath())
	if err != nil {
		return false
	}
	if time.Since(info.ModTime()) <= appUpdateLockMaxAge {
		return true
	}
	logging.Info("app_update.install", "removing stale update lock")
	return os.Remove(svc.paths.AppUpdateLockPath()) != nil
}

func (svc *AppUpdateService) applyInstallState(status *model.AppUpdateStatus) {
	installStatus := svc.InstallStatus()
	status.InstallLog = installStatus.InstallLog
	status.Updating = installStatus.Updating
	status.UpdateError = installStatus.UpdateError
	if installStatus.Updating {
		status.CanInstall = false
		status.Message = installStatus.Message
		return
	}
	if installStatus.UpdateError != "" && status.CanInstall {
		status.Message = installStatus.Message
	}
}

func (svc *AppUpdateService) DiscardLegacyCoreRestoreMarker() {
	// The old marker has no boot ID. It cannot override a manual stop or
	// turn on a core at cold boot. Daemon startup uses the durable intent.
	err := os.Remove(svc.paths.AppUpdateRestoreMarkerPath())
	if err != nil && !os.IsNotExist(err) {
		logging.Error("app_update.restore", "remove core restore marker failed: %v", err)
	} else if err == nil {
		logging.Info("app_update.restore", "The old version of the update recovery mark was cleared and the core recovery intent and startup settings were activated")
	}
}

func (svc *AppUpdateService) check(ctx context.Context) (*model.AppUpdateStatus, *appRelease, error) {
	attempts := []updateRequestAttempt{{
		name: "official_direct",
		url:  svc.releaseAPIURL,
		client: &http.Client{
			Timeout: 60 * time.Second,
			// Never delegate release metadata or package digests to a mirror.
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
	}}
	attempts, err := svc.routeUpdateRequests(attempts, svc.releaseAPIURL)
	if err != nil {
		return nil, nil, err
	}
	release, err := fetchLatestAppRelease(ctx, attempts)
	if err != nil {
		return nil, nil, err
	}
	status := svc.statusForRelease(release)
	return status, release, nil
}

func (svc *AppUpdateService) statusForRelease(release *appRelease) *model.AppUpdateStatus {
	current := strings.TrimPrefix(strings.TrimSpace(buildinfo.Version), "v")
	status := &model.AppUpdateStatus{
		PackageType:    svc.packageType(),
		CurrentVersion: current,
		LatestVersion:  release.Version,
		Platform:       svc.goos,
		Architecture:   svc.goarch,
		ReleaseURL:     release.ReleaseURL,
		PublishedAt:    release.PublishedAt,
	}
	if !isSingboxVersion(current) {
		status.Message = "Version comparison is unavailable for development builds"
		return status
	}
	status.UpdateAvailable = compareSingboxVersions(current, release.Version) < 0
	if !status.UpdateAvailable {
		status.Message = "You are running the latest version"
		return status
	}
	if !svc.isOpenWrt() {
		svc.addDesktopPackage(status, release)
		return status
	}
	arch := appUpdateArchitecture(svc.goos, svc.goarch)
	if arch == "" {
		status.Message = "No update package is available for this platform or architecture"
		return status
	}
	assetName := fmt.Sprintf("ackwrap_%s-1_%s.ipk", release.Version, arch)
	status.AssetName = assetName
	if _, err := svc.lookPath("opkg"); err != nil {
		status.Message = "Automatic installation requires opkg"
		return status
	}
	asset := findAppUpdateAsset(release, assetName)
	if asset == nil {
		status.Message = "The latest release has no OpenWrt IPK for this architecture"
		return status
	}
	if _, err := appUpdateSHA256(asset.Digest); err != nil {
		status.Message = "The update requires a valid SHA-256 checksum"
		return status
	}
	if asset.Size <= 0 || asset.Size > appUpdateMaxSize || asset.DownloadURL == "" {
		status.Message = "The update package has an invalid size or download URL"
		return status
	}
	status.CanInstall = true
	status.Message = "A new version is available for automatic installation"
	return status
}

func (svc *AppUpdateService) isOpenWrt() bool {
	if svc.goos != "linux" {
		return false
	}
	_, err := os.Stat(svc.openWrtReleasePath)
	return err == nil
}

func appUpdateArchitecture(goos, goarch string) string {
	if goos != "linux" {
		return ""
	}
	switch goarch {
	case "amd64":
		return "x86_64"
	case "arm64":
		return "aarch64_generic"
	default:
		return ""
	}
}

func findAppUpdateAsset(release *appRelease, name string) *appReleaseAsset {
	for i := range release.Assets {
		if release.Assets[i].Name == name {
			return &release.Assets[i]
		}
	}
	return nil
}

func buildAppUpdateRequestAttempts(settings *model.UpdateSettingsResponse, rawURL string) ([]updateRequestAttempt, error) {
	if settings == nil || strings.TrimSpace(settings.Acceleration) == "" {
		return []updateRequestAttempt{{name: "direct", url: rawURL, client: &http.Client{Timeout: 60 * time.Second, Transport: directHTTPTransport()}}}, nil
	}
	if settings.Acceleration == "custom" && strings.TrimSpace(settings.CustomMirrorURL) == "" {
		return nil, fmt.Errorf("Custom update proxy URL is empty, save valid settings first")
	}
	attempts := buildGitHubDownloadAttempts(settings, rawURL)
	proxied := make([]updateRequestAttempt, 0, len(attempts))
	for _, attempt := range attempts {
		if attempt.url == rawURL || strings.Contains(attempt.name, "direct") {
			continue
		}
		client := *attempt.client
		client.Timeout = 60 * time.Second
		attempt.client = &client
		proxied = append(proxied, attempt)
	}
	if len(proxied) == 0 {
		return nil, fmt.Errorf("The GitHub address is not supported by the current update agent")
	}
	return proxied, nil
}

func buildAppUpdateDownloadAttempts(settings *model.UpdateSettingsResponse, rawURL string) ([]updateRequestAttempt, error) {
	attempts, err := buildAppUpdateRequestAttempts(settings, rawURL)
	if err != nil {
		return nil, err
	}
	for index := range attempts {
		client := *attempts[index].client
		client.Timeout = appUpdateDownloadTimeout
		attempts[index].client = &client
	}
	return attempts, nil
}

func fetchLatestAppRelease(ctx context.Context, attempts []updateRequestAttempt) (*appRelease, error) {
	var lastErr error
	for _, attempt := range attempts {
		release, err := fetchAppRelease(ctx, attempt.client, attempt.url)
		if err == nil {
			return release, nil
		}
		lastErr = err
		logging.Info("app_update.check", "release request attempt failed: %s: %v", attempt.name, err)
	}
	if lastErr == nil {
		lastErr = errors.New("No update proxy request available")
	}
	return nil, lastErr
}

func fetchAppRelease(ctx context.Context, client *http.Client, rawURL string) (*appRelease, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return nil, fmt.Errorf("Could not create the version check request: %w", err)
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("X-GitHub-Api-Version", "2022-11-28")
	httpclient.SetBrowserUserAgent(req)
	resp, err := client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("Could not fetch the Ackwrap release: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("Ackwrap Release API returned HTTP %d", resp.StatusCode)
	}
	var payload struct {
		TagName     string            `json:"tag_name"`
		HTMLURL     string            `json:"html_url"`
		PublishedAt string            `json:"published_at"`
		Assets      []appReleaseAsset `json:"assets"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 2<<20)).Decode(&payload); err != nil {
		return nil, fmt.Errorf("Could not parse the Ackwrap release: %w", err)
	}
	version := strings.TrimPrefix(strings.TrimSpace(payload.TagName), "v")
	if !isSingboxVersion(version) {
		return nil, fmt.Errorf("Ackwrap Release returned invalid version %q", payload.TagName)
	}
	return &appRelease{Version: version, ReleaseURL: payload.HTMLURL, PublishedAt: payload.PublishedAt, Assets: payload.Assets}, nil
}

func appUpdateSHA256(value string) (string, error) {
	digest := strings.TrimPrefix(strings.ToLower(strings.TrimSpace(value)), "sha256:")
	if raw, err := hex.DecodeString(digest); err != nil || len(raw) != sha256.Size {
		return "", errors.New("Release Lack of Effective SHA-256 Summary")
	}
	return digest, nil
}

func downloadAppUpdateAsset(ctx context.Context, attempts []updateRequestAttempt, destination string, asset appReleaseAsset) error {
	expectedDigest, err := appUpdateSHA256(asset.Digest)
	if err != nil {
		return err
	}
	var lastErr error
	for i, attempt := range attempts {
		if err := ctx.Err(); err != nil {
			return err
		}
		// Reserve a share of the remaining budget for each fallback. A quick
		// failure leaves its unused time available to subsequent mirrors.
		attemptCtx := ctx
		var cancel context.CancelFunc
		if deadline, ok := ctx.Deadline(); ok && i+1 < len(attempts) {
			attemptCtx, cancel = context.WithTimeout(ctx, time.Until(deadline)/time.Duration(len(attempts)-i))
		}
		err := downloadAppUpdateAssetOnce(attemptCtx, attempt.client, attempt.url, destination, asset.Size, expectedDigest)
		if cancel != nil {
			cancel()
		}
		if err == nil {
			return nil
		}
		lastErr = err
		logging.Info("app_update.download", "download attempt failed: %s: %v", attempt.name, err)
	}
	return lastErr
}

func downloadAppUpdateAssetOnce(ctx context.Context, client *http.Client, rawURL, destination string, expectedSize int64, expectedDigest string) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return err
	}
	httpclient.SetBrowserUserAgent(req)
	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("Download update package failed: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("Download Update Return HTTP %d", resp.StatusCode)
	}
	file, err := os.OpenFile(destination, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0600)
	if err != nil {
		return err
	}
	hash := sha256.New()
	written, copyErr := io.Copy(io.MultiWriter(file, hash), io.LimitReader(resp.Body, appUpdateMaxSize+1))
	closeErr := file.Close()
	if copyErr != nil {
		return fmt.Errorf("Could not save the update package: %w", copyErr)
	}
	if closeErr != nil {
		return fmt.Errorf("Could not close the update package: %w", closeErr)
	}
	if written > appUpdateMaxSize {
		return fmt.Errorf("Update Package More than %d  Byte Limit", appUpdateMaxSize)
	}
	if expectedSize > 0 && written != expectedSize {
		return fmt.Errorf("Update package size mismatch: got %d want %d", written, expectedSize)
	}
	if actual := hex.EncodeToString(hash.Sum(nil)); actual != expectedDigest {
		return fmt.Errorf("The update package failed SHA-256 verification")
	}
	return nil
}

func (svc *AppUpdateService) ensureNohup(ctx context.Context) error {
	if svc.lookPath == nil {
		return fmt.Errorf("Unable to check nohup")
	}
	if _, err := svc.lookPath("nohup"); err == nil {
		svc.appendInstallLog("Nohup detected")
		return nil
	}
	opkgPath, err := svc.lookPath("opkg")
	if err != nil {
		return fmt.Errorf("Nohup was detected and could not be found opkg: %w", err)
	}
	runner := svc.runCommand
	if runner == nil {
		runner = svc.runLoggedCommand
	}
	svc.appendInstallLog("Nohup detected, start opkg update")
	if err := runner(ctx, opkgPath, "update"); err != nil {
		return fmt.Errorf("Could not refresh the OpenWrt package index: %w", err)
	}
	svc.appendInstallLog("Software indexing finished and installation of coreutils-nohup started")
	if err := runner(ctx, opkgPath, "install", "coreutils-nohup"); err != nil {
		return fmt.Errorf("Could not install coreutils-nohup: %w", err)
	}
	if _, err := svc.lookPath("nohup"); err != nil {
		return fmt.Errorf("Nohup: %w", err)
	}
	svc.appendInstallLog("coreutils-nohup installed")
	return nil
}

func (svc *AppUpdateService) runLoggedCommand(ctx context.Context, name string, args ...string) error {
	command := exec.CommandContext(ctx, name, args...)
	command.Stdout = io.Discard
	command.Stderr = io.Discard
	return command.Run()
}

func (svc *AppUpdateService) appendInstallLog(message string) {
	if svc.paths == nil {
		return
	}
	file, err := os.OpenFile(svc.paths.AppUpdateLogPath(), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0600)
	if err != nil {
		logging.Error("app_update.install", "open install log failed: %v", err)
		return
	}
	defer file.Close()
	if _, err := fmt.Fprintf(file, "[%s] %s\n", time.Now().Format("2006-01-02T15:04:05-0700"), message); err != nil {
		logging.Error("app_update.install", "write install log failed: %v", err)
	}
}

func (svc *AppUpdateService) readInstallLog() string {
	if svc.paths == nil {
		return ""
	}
	file, err := os.Open(svc.paths.AppUpdateLogPath())
	if err != nil {
		return ""
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return ""
	}
	offset := int64(0)
	if info.Size() > appUpdateLogMaxSize {
		offset = info.Size() - appUpdateLogMaxSize
		if _, err := file.Seek(offset, io.SeekStart); err != nil {
			return ""
		}
	}
	content, err := io.ReadAll(io.LimitReader(file, appUpdateLogMaxSize))
	if err != nil {
		return ""
	}
	text := strings.TrimSpace(strings.ToValidUTF8(string(content), ""))
	if offset > 0 && text != "" {
		return "[Earlier logs truncated]\n" + text
	}
	return text
}

func (svc *AppUpdateService) writeOpenWrtInstallerScript(stagedPath, version string) (string, error) {
	opkgPath, err := svc.lookPath("opkg")
	if err != nil {
		return "", fmt.Errorf("Could not locate opkg: %w", err)
	}
	script, err := os.CreateTemp("", "ackwrap-install-*.sh")
	if err != nil {
		return "", fmt.Errorf("Could not create the update installation script: %w", err)
	}
	scriptPath := script.Name()
	content := fmt.Sprintf(`#!/bin/sh
log=%s
result=%s
package=%s
lock=%s
opkg=%s
expected=%s
opkg_pid=""

log_line() {
  printf '[%%s] %%s\n' "$(date '+%%Y-%%m-%%dT%%H:%%M:%%S%%z')" "$1"
}

finish() {
  status=$?
  trap - 0 1 2 15
  if [ -n "$opkg_pid" ] && kill -0 "$opkg_pid" 2>/dev/null; then
    kill "$opkg_pid" 2>/dev/null
    wait "$opkg_pid" 2>/dev/null
  fi
  if [ "$status" -eq 0 ]; then
    log_line "Installation complete"
    rm -f "$result"
  else
    log_line "Installation failed with exit code: $status"
    printf 'update install failed (exit %%s)\n' "$status" > "$result"
  fi
  rm -f "$package" "$lock" "$0"
  exit "$status"
}

trap finish 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15
exec >>"$log" 2>&1
rm -f "$result"
log_line "Installation script started"
sleep 1
log_line "Running opkg install"
# A forced reinstall removes the old package before the new preinst can
# wait for its shutdown. Only newer, verified packages reach this script.
"$opkg" install "$package" >/dev/null 2>&1 &
opkg_pid=$!
while kill -0 "$opkg_pid" 2>/dev/null; do
  touch "$lock"
  sleep 10
done
wait "$opkg_pid"
opkg_status=$?
opkg_pid=""
if [ "$opkg_status" -eq 0 ]; then
  installed=$("$opkg" status ackwrap 2>/dev/null) || exit 1
  if ! printf '%%s\n' "$installed" | awk -v expected="$expected" '
    $1 == "Version:" && $2 == expected { version = 1 }
    $1 == "Status:" && $NF == "installed" { ready = 1 }
    END { exit !(version && ready) }'; then
    log_line "The requested Ackwrap version was not installed"
    exit 1
  fi
fi
exit "$opkg_status"
`, shellQuote(svc.paths.AppUpdateLogPath()), shellQuote(svc.paths.AppUpdateResultPath()), shellQuote(stagedPath), shellQuote(svc.paths.AppUpdateLockPath()), shellQuote(opkgPath), shellQuote(version+"-1"))
	if _, err := script.WriteString(content); err != nil {
		script.Close()
		os.Remove(scriptPath)
		return "", fmt.Errorf("Could not write the update installation script: %w", err)
	}
	if err := script.Close(); err != nil {
		os.Remove(scriptPath)
		return "", fmt.Errorf("Could not close the update installation script: %w", err)
	}
	if err := os.Chmod(scriptPath, 0700); err != nil {
		os.Remove(scriptPath)
		return "", fmt.Errorf("Failed to set up new installation script permissions: %w", err)
	}
	return scriptPath, nil
}

func (svc *AppUpdateService) launchOpenWrtInstaller(scriptPath string) error {
	command := exec.Command("/bin/sh", "-c", "nohup "+shellQuote(scriptPath)+" >>"+shellQuote(svc.paths.AppUpdateLogPath())+" 2>&1 &")
	return command.Run()
}

func shellQuote(value string) string {
	return "'" + strings.ReplaceAll(value, "'", "'\\''") + "'"
}

func (svc *AppUpdateService) broadcast(status string, progress float64, errorMessage string) {
	if svc.realtime == nil {
		return
	}
	payload := map[string]any{"status": status, "progress": progress}
	if errorMessage != "" {
		payload["error"] = errorMessage
	}
	svc.realtime.Broadcast("app.update", payload)
}
