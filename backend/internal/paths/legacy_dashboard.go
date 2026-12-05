package paths

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
)

const legacyDashboardMarker = ".ackwrap-dashboard.json"

var (
	legacyDashboardInstall = regexp.MustCompile(`^(metacubexd|yacd|zashboard)(\.old)?$`)
	legacyDashboardStaging = regexp.MustCompile(`^\.(metacubexd|yacd|zashboard)-tmp-[0-9]+$`)
	legacyDashboardArchive = regexp.MustCompile(`^dashboard-[0-9]+\.zip$`)
)

// CleanLegacyDashboardFiles removes files created by the retired installer.
// Custom external UI directories and unmarked installations are left alone.
func (p *Paths) CleanLegacyDashboardFiles() (int, error) {
	root, err := os.OpenRoot(p.DataDir)
	if err != nil {
		return 0, err
	}
	defer root.Close()

	removed := 0
	var failures []error
	for _, dir := range []string{"dash", "downloads"} {
		info, err := root.Lstat(dir)
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil {
			failures = append(failures, err)
			continue
		}
		if !info.IsDir() {
			continue
		}
		entries, err := fs.ReadDir(root.FS(), dir)
		if err != nil {
			failures = append(failures, err)
			continue
		}
		for _, entry := range entries {
			name := entry.Name()
			path := filepath.Join(dir, name)
			switch {
			case dir == "downloads" && entry.Type().IsRegular() && legacyDashboardArchive.MatchString(name):
				err = root.Remove(path)
			case dir == "dash" && entry.IsDir() && legacyDashboardStaging.MatchString(name):
				err = root.RemoveAll(path)
			case dir == "dash" && entry.IsDir() && legacyDashboardInstall.MatchString(name):
				marker, markerErr := root.Lstat(filepath.Join(path, legacyDashboardMarker))
				if errors.Is(markerErr, fs.ErrNotExist) || (markerErr == nil && !marker.Mode().IsRegular()) {
					continue
				}
				if markerErr != nil {
					failures = append(failures, markerErr)
					continue
				}
				err = removeLegacyDashboardInstall(root, path)
			default:
				continue
			}
			if err == nil {
				removed++
			} else if !errors.Is(err, fs.ErrNotExist) {
				failures = append(failures, err)
			}
		}
	}
	return removed, errors.Join(failures...)
}

func removeLegacyDashboardInstall(root *os.Root, path string) error {
	entries, err := fs.ReadDir(root.FS(), filepath.ToSlash(path))
	if err != nil {
		return err
	}
	// Keep the marker until the payload is removed so startup can retry cleanup
	// if a file is locked or permissions change partway through.
	for _, entry := range entries {
		if entry.Name() != legacyDashboardMarker {
			if err := root.RemoveAll(filepath.Join(path, entry.Name())); err != nil {
				return err
			}
		}
	}
	if err := root.Remove(filepath.Join(path, legacyDashboardMarker)); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return root.Remove(path)
}
