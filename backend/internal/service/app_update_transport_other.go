//go:build !linux || android

package service

import "net/http"

func (svc *AppUpdateService) updateTransport() *http.Transport {
	return directHTTPTransport()
}
