package service

import (
	"errors"
	"net/http"
)

// ClashReadHandler captures the current instance without holding a lifecycle
// lock during a stream. The core cancels that stream when the instance stops.
func (svc *SingboxService) ClashReadHandler() (http.Handler, error) {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	run := svc.readyEmbeddedRunLocked()
	if svc.closing.Load() || run == nil {
		return nil, ErrCoreNotReady
	}
	core, ok := run.instance.(*embeddedLibraryInstance)
	if !ok || core.clashReads == nil {
		return nil, errors.New("当前核心实例未启用 Clash API")
	}
	return core.clashReads, nil
}
