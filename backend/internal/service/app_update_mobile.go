package service

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

const mobileManualUpdateGuidance = "Automatic updates are unavailable on mobile; install the latest package from GitHub Releases"

var apkZipMagic = []byte{'P', 'K', 0x03, 0x04}

// MobileAppUpdater is optionally implemented by a MobileVPN host on platforms
// (such as Android) that can hand a verified update package to the system installer.
type MobileAppUpdater interface {
	MobileAppShell() string
	InstallMobilePackage(path string) error
}

func (svc *AppUpdateService) SetMobileUpdater(updater MobileAppUpdater) {
	svc.mobileUpdater = updater
}

func (svc *AppUpdateService) canInstallMobile() bool {
	return svc.goos == "android" && svc.mobileUpdater != nil
}

func androidPackageABI(goarch string) string {
	switch goarch {
	case "arm64":
		return "arm64-v8a"
	case "amd64":
		return "x86_64"
	default:
		return ""
	}
}

func normalizeAndroidShell(shell string) string {
	switch strings.ToLower(strings.TrimSpace(shell)) {
	case "flutter":
		return "flutter"
	case "webview":
		return "webview"
	default:
		return ""
	}
}

func androidPackageCandidates(version, shell, goarch string) []string {
	normalizedShell := normalizeAndroidShell(shell)
	abi := androidPackageABI(goarch)
	if version == "" || normalizedShell == "" || abi == "" {
		return nil
	}
	return []string{
		fmt.Sprintf("ackwrap_%s_android_%s_%s.apk", version, normalizedShell, abi),
		fmt.Sprintf("ackwrap_%s_android_%s_%s_beta.apk", version, normalizedShell, abi),
	}
}

func isSafeAndroidAssetName(name string) bool {
	return name != "" &&
		name != "." &&
		name != ".." &&
		filepath.Base(name) == name &&
		!strings.ContainsAny(name, `/\`) &&
		strings.HasSuffix(strings.ToLower(name), ".apk")
}

func (svc *AppUpdateService) addMobilePackage(status *model.AppUpdateStatus, release *appRelease) {
	if !svc.canInstallMobile() {
		status.Message = mobileManualUpdateGuidance
		return
	}
	candidates := androidPackageCandidates(release.Version, svc.mobileUpdater.MobileAppShell(), svc.goarch)
	if len(candidates) == 0 {
		status.Message = "No update package is available for this platform or architecture"
		return
	}
	var matched *appReleaseAsset
	for _, name := range candidates {
		if asset := findAppUpdateAsset(release, name); asset != nil {
			matched = asset
			break
		}
	}
	if matched == nil {
		status.AssetName = candidates[0]
		status.Message = "No update package is available for this platform or architecture"
		return
	}
	status.AssetName = matched.Name
	expectedURL := officialAppReleaseBase + "v" + release.Version + "/" + matched.Name
	if !isSafeAndroidAssetName(matched.Name) {
		status.Message = "The release package metadata could not be verified"
		return
	}
	if _, err := appUpdateSHA256(matched.Digest); err != nil ||
		matched.Size <= 0 || matched.Size > appUpdateMaxSize || matched.DownloadURL != expectedURL {
		status.Message = "The release package metadata could not be verified"
		return
	}
	status.CanInstall = true
	status.Message = "A new version is available for automatic installation"
}

// Register the worker before returning to HTTP. Its lifetime belongs to the
// backend, not the request, and must end before the JNI service ref is freed.
func (svc *AppUpdateService) startAndroidUpdate(attempts []updateRequestAttempt, asset appReleaseAsset, version string) error {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.mobileClosing {
		return context.Canceled
	}
	if svc.mobileDone != nil {
		return ErrAppUpdateInProgress
	}
	ctx, cancel := context.WithCancel(context.Background())
	svc.mobileCancel = cancel
	svc.mobileDone = make(chan struct{})
	go svc.prepareAndroidUpdate(ctx, attempts, asset, version)
	return nil
}

func (svc *AppUpdateService) StopMobileUpdates() {
	svc.mu.Lock()
	svc.mobileClosing = true
	done := svc.mobileDone
	if done != nil {
		svc.mobileCancel()
	}
	svc.mu.Unlock()
	if done != nil {
		<-done
	}
}

func (svc *AppUpdateService) prepareAndroidUpdate(ctx context.Context, attempts []updateRequestAttempt, asset appReleaseAsset, version string) {
	defer func() {
		svc.mu.Lock()
		if svc.paths != nil {
			_ = os.Remove(svc.paths.AppUpdateLockPath())
		}
		svc.updating = false
		svc.mobileCancel()
		close(svc.mobileDone)
		svc.mobileCancel = nil
		svc.mobileDone = nil
		svc.mu.Unlock()
	}()
	if err := svc.stageAndroidUpdate(ctx, attempts, asset); err != nil {
		if ctx.Err() != nil {
			logging.Info("app_update.install", "android update cancelled during shutdown")
			return
		}
		svc.recordUpdateFailure(err)
		return
	}
	svc.broadcast("installing", 100, "")
	shell := ""
	if svc.mobileUpdater != nil {
		shell = svc.mobileUpdater.MobileAppShell()
	}
	logging.Info("app_update.install", "android system installer opened: shell=%s version=%s", shell, version)
}

func (svc *AppUpdateService) stageAndroidUpdate(ctx context.Context, attempts []updateRequestAttempt, asset appReleaseAsset) (err error) {
	if svc.paths == nil {
		return errors.New("Update staging directory is unavailable")
	}
	if !svc.canInstallMobile() {
		return ErrAppUpdateUnsupported
	}
	if !isSafeAndroidAssetName(asset.Name) {
		return fmt.Errorf("%w: invalid APK asset name", ErrAppUpdateUnsupported)
	}
	expectedDigest, err := appUpdateSHA256(asset.Digest)
	if err != nil {
		return err
	}
	updatesDir := filepath.Join(svc.paths.DataDir, "updates")
	if err := os.MkdirAll(updatesDir, 0700); err != nil {
		return fmt.Errorf("Could not create the update directory: %w", err)
	}
	pruneAndroidUpdatesDir(updatesDir, asset.Name)
	finalPath := filepath.Join(updatesDir, asset.Name)

	if verifyAndroidAPKFile(finalPath, asset.Size, expectedDigest) != nil {
		_ = os.Remove(finalPath)
		tempFile, createErr := os.CreateTemp(updatesDir, "ackwrap-update-*.apk.part")
		if createErr != nil {
			return fmt.Errorf("Could not create a temporary update file: %w", createErr)
		}
		tempPath := tempFile.Name()
		defer func() {
			if err != nil {
				_ = os.Remove(tempPath)
			}
		}()
		if closeErr := tempFile.Close(); closeErr != nil {
			return fmt.Errorf("Could not close the temporary update file: %w", closeErr)
		}
		downloadCtx, cancel := context.WithTimeout(ctx, appUpdateDownloadTimeout)
		defer cancel()
		svc.broadcast("downloading", 0, "")
		svc.appendInstallLog("Downloading the system update package")
		logging.Info("app_update.download", "downloading %s for android updater", asset.Name)
		if err := downloadAppUpdateAsset(downloadCtx, attempts, tempPath, asset); err != nil {
			return err
		}
		if err := verifyAndroidAPKZipMagic(tempPath); err != nil {
			return err
		}
		if err := os.Rename(tempPath, finalPath); err != nil {
			return fmt.Errorf("Could not finalize the verified APK package: %w", err)
		}
	}
	svc.appendInstallLog("Update package size and SHA-256 verified")
	if err := ctx.Err(); err != nil {
		return err
	}
	if err := svc.mobileUpdater.InstallMobilePackage(finalPath); err != nil {
		return fmt.Errorf("Could not open the Android system installer: %w", err)
	}
	svc.appendInstallLog("Android system installer opened")
	return nil
}

func pruneAndroidUpdatesDir(dir, keepName string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	for _, entry := range entries {
		if entry.Name() == keepName {
			continue
		}
		_ = os.RemoveAll(filepath.Join(dir, entry.Name()))
	}
}

func verifyAndroidAPKZipMagic(path string) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	header := make([]byte, len(apkZipMagic))
	if _, err := io.ReadFull(file, header); err != nil || !bytes.Equal(header, apkZipMagic) {
		return errors.New("The update package is not a valid Android APK archive")
	}
	return nil
}

func verifyAndroidAPKFile(path string, expectedSize int64, expectedDigest string) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return errors.New("staged APK is unavailable")
	}
	if info.Size() <= 0 || info.Size() > appUpdateMaxSize || (expectedSize > 0 && info.Size() != expectedSize) {
		return errors.New("staged APK size mismatch")
	}
	header := make([]byte, len(apkZipMagic))
	if _, err := io.ReadFull(file, header); err != nil || !bytes.Equal(header, apkZipMagic) {
		return errors.New("staged APK header invalid")
	}
	if _, err := file.Seek(0, io.SeekStart); err != nil {
		return err
	}
	hash := sha256.New()
	if _, err := io.Copy(hash, io.LimitReader(file, appUpdateMaxSize+1)); err != nil {
		return err
	}
	if hex.EncodeToString(hash.Sum(nil)) != expectedDigest {
		return errors.New("staged APK digest mismatch")
	}
	return nil
}
