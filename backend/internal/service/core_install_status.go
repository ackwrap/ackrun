package service

import "github.com/ackwrap/ackrun/internal/model"

// EmbeddedInstallStatus preserves the installer status contract for older clients.
func EmbeddedInstallStatus() model.InstallStateResponse {
	return model.InstallStateResponse{
		Status: model.InstallDone, Version: linkedCoreVersion(), Message: "The embedded core is updated with Ackwrap",
	}
}
