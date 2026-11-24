package service

import (
	"regexp"
	"strconv"
	"strings"
)

var exactSingboxVersionPattern = regexp.MustCompile(`^\d+\.\d+\.\d+(?:[-+][A-Za-z0-9.-]+)?$`)

func isSingboxVersion(s string) bool {
	return exactSingboxVersionPattern.MatchString(s)
}

func compareSingboxVersions(left, right string) int {
	l, leftPrerelease := parseSingboxVersion(left)
	r, rightPrerelease := parseSingboxVersion(right)
	for i := range 3 {
		if l[i] < r[i] {
			return -1
		}
		if l[i] > r[i] {
			return 1
		}
	}
	if leftPrerelease == rightPrerelease {
		return 0
	}
	if leftPrerelease != "" && rightPrerelease == "" {
		return -1
	}
	if leftPrerelease == "" && rightPrerelease != "" {
		return 1
	}
	if leftPrerelease < rightPrerelease {
		return -1
	}
	if leftPrerelease > rightPrerelease {
		return 1
	}
	return 0
}

func singboxSupportsDNSIndependentCache(version string) bool {
	version = strings.TrimPrefix(strings.TrimSpace(version), "v")
	if !isSingboxVersion(version) {
		return true
	}
	parsed, _ := parseSingboxVersion(version)
	return parsed[0] < 1 || parsed[0] == 1 && parsed[1] < 14
}

func parseSingboxVersion(version string) ([3]int, string) {
	version = strings.TrimPrefix(strings.TrimSpace(version), "v")
	version = strings.SplitN(version, "+", 2)[0]
	versionParts := strings.SplitN(version, "-", 2)
	parts := strings.Split(versionParts[0], ".")
	var result [3]int
	for i := 0; i < len(parts) && i < len(result); i++ {
		result[i], _ = strconv.Atoi(parts[i])
	}
	prerelease := ""
	if len(versionParts) == 2 {
		prerelease = versionParts[1]
	}
	return result, prerelease
}
