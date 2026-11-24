package service

import "github.com/ackwrap/ackrun/internal/model"

// EmbeddedInstallStatus preserves the installer status contract for older clients.
func EmbeddedInstallStatus() model.InstallStateResponse {
	return model.InstallStateResponse{
		Status: model.InstallDone, Version: linkedCoreVersion(), Message: "核心已内嵌，随 Ackwrap 更新",
	}
}
