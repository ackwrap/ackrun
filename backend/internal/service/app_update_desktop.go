package service

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

const officialAppReleaseBase = "https://github.com/ackwrap/ackrun/releases/download/"
const desktopPackageMarker = "/usr/lib/ackwrap/package-format"

func (svc *AppUpdateService) prepareDesktopUpdate(attempts []updateRequestAttempt, asset appReleaseAsset, version string) {
	if err := svc.stageDesktopUpdate(attempts, asset); err != nil {
		svc.recordUpdateFailure(err)
		os.Remove(svc.paths.AppUpdateLockPath())
		return
	}
	svc.broadcast("installing", 100, "")
	logging.Info("app_update.install", "system update scheduled: platform=%s version=%s", svc.goos, version)
}

func (svc *AppUpdateService) stageDesktopUpdate(attempts []updateRequestAttempt, asset appReleaseAsset) (err error) {
	pkg, err := os.CreateTemp(svc.paths.DataDir, "ackwrap-update-*"+filepath.Ext(asset.Name))
	if err != nil {
		return err
	}
	path := pkg.Name()
	defer func() {
		if err != nil {
			os.Remove(path)
		}
	}()
	if err := pkg.Close(); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), appUpdateDownloadTimeout)
	defer cancel()
	svc.broadcast("downloading", 0, "")
	svc.appendInstallLog("Downloading the system update package")
	if err := downloadAppUpdateAsset(ctx, attempts, path, asset); err != nil {
		return err
	}
	svc.appendInstallLog("Update package size and SHA-256 verified")
	return svc.launchDesktopInstaller(path)
}

func desktopPackageName(version, goos, goarch, linuxFormat string) string {
	var platform, extension string
	switch {
	case goos == "windows" && goarch == "amd64":
		platform, extension = "windows", "exe"
	case goos == "darwin" && (goarch == "amd64" || goarch == "arm64"):
		platform, extension = "macos", "pkg"
	case goos == "linux" && goarch == "amd64" && (linuxFormat == "deb" || linuxFormat == "rpm"):
		platform, extension = "linux", linuxFormat
	default:
		return ""
	}
	return fmt.Sprintf("ackwrap_%s_%s_%s.%s", version, platform, goarch, extension)
}

func (svc *AppUpdateService) addDesktopPackage(status *model.AppUpdateStatus, release *appRelease) {
	if svc.isMobileTarget() {
		svc.addMobilePackage(status, release)
		return
	}
	if !svc.managedService {
		status.Message = "Automatic updates require a package-managed Ackwrap system service"
		return
	}
	var format string
	if svc.goos == "linux" {
		data, _ := os.ReadFile(desktopPackageMarker)
		switch string(data) {
		case "deb\n":
			format = "deb"
		case "rpm\n":
			format = "rpm"
		}
	}
	status.Message = "No update package is available for this platform or architecture"
	name := desktopPackageName(release.Version, svc.goos, svc.goarch, format)
	if name == "" {
		return
	}
	asset := findAppUpdateAsset(release, name)
	if asset == nil {
		return
	}
	url := officialAppReleaseBase + "v" + release.Version + "/" + name
	if _, err := appUpdateSHA256(asset.Digest); err != nil ||
		asset.Size <= 0 || asset.Size > appUpdateMaxSize || asset.DownloadURL != url {
		status.Message = "The release package metadata could not be verified"
		return
	}
	if _, err := svc.desktopInstallerCommand(name); err != nil {
		status.Message = "The system package installer is unavailable"
		return
	}
	status.AssetName = name
	status.CanInstall = true
	status.Message = "A new version is available for automatic installation"
}

func (svc *AppUpdateService) desktopInstallerCommand(pkg string) ([]string, error) {
	var binaries, args []string
	switch {
	case svc.goos == "windows" && filepath.Ext(pkg) == ".exe":
		binaries = []string{"powershell.exe"}
		args = []string{pkg}
	case svc.goos == "darwin" && filepath.Ext(pkg) == ".pkg":
		binaries = []string{"launchctl", "installer"}
		args = []string{"-pkg", pkg, "-target", "/"}
	case svc.goos == "linux" && filepath.Ext(pkg) == ".deb":
		binaries = []string{"systemd-run", "dpkg"}
		args = []string{"--install", pkg}
	case svc.goos == "linux" && filepath.Ext(pkg) == ".rpm":
		binaries = []string{"systemd-run", "rpm"}
		args = []string{"--upgrade", pkg}
	default:
		return nil, ErrAppUpdateUnsupported
	}
	for i, binary := range binaries {
		path, err := svc.lookPath(binary)
		if err != nil {
			return nil, err
		}
		binaries[i] = path
	}
	return append(binaries, args...), nil
}

func (svc *AppUpdateService) launchDesktopInstaller(pkg string) error {
	command, err := svc.desktopInstallerCommand(pkg)
	if err != nil {
		return err
	}
	script, err := os.CreateTemp(svc.paths.DataDir, "ackwrap-installer-*"+desktopUpdateScriptExtension)
	if err != nil {
		return err
	}
	path := script.Name()
	if _, err := script.WriteString(desktopUpdateScript); err != nil {
		script.Close()
		os.Remove(path)
		return err
	}
	if err := script.Close(); err != nil {
		os.Remove(path)
		return err
	}
	args := []string{
		path, pkg, svc.paths.AppUpdateLogPath(), svc.paths.AppUpdateResultPath(),
		svc.paths.AppUpdateLockPath(), command[1],
	}
	args = append(args, command[2:]...)
	installer := desktopUpdateProcess(command[0], args)
	startErr := svc.launchProtectedInstaller(func() error {
		if svc.goos == "windows" {
			return svc.startDesktopInstaller(installer, path, pkg)
		}
		return installer.Run()
	})
	if startErr != nil {
		os.Remove(path)
		return startErr
	}
	return nil
}

func (svc *AppUpdateService) startDesktopInstaller(process *exec.Cmd, script, pkg string) error {
	lock := svc.paths.AppUpdateLockPath()
	original, err := os.Stat(lock)
	if err != nil {
		return err
	}
	if err := process.Start(); err != nil {
		return err
	}
	// Starting PowerShell does not guarantee that it could load the script.
	// After the script claims its lock it alone owns the installer and cleanup.
	go func() {
		waitErr := process.Wait()
		svc.mu.Lock()
		defer svc.mu.Unlock()
		current, err := os.Stat(lock)
		if err != nil || !os.SameFile(original, current) {
			return
		}
		data, err := os.ReadFile(lock)
		if err != nil || strings.TrimSpace(string(data)) == "installing" {
			return
		}
		err = errors.New("The Windows update script exited before starting the installer")
		if waitErr != nil {
			err = fmt.Errorf("%w: %v", err, waitErr)
		}
		svc.recordUpdateFailure(err)
		os.Remove(script)
		os.Remove(pkg)
		os.Remove(lock)
	}()
	return nil
}
