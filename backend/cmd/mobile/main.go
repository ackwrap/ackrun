//go:build (android || ios) && cgo

// Ackwrap's mobile C ABI. All returned strings belong to the caller.
package main

/*
#include <stdint.h>
#include <stdlib.h>

typedef int (*AckwrapOpenTunnelFn)(uintptr_t context, const char *settings);
typedef int (*AckwrapProtectSocketFn)(uintptr_t context, int fd);
typedef int (*AckwrapCloseTunnelFn)(uintptr_t context);
typedef char *(*AckwrapNetworksFn)(uintptr_t context);
typedef int (*AckwrapInstallPackageFn)(uintptr_t context, const char *path);

static inline int callOpen(AckwrapOpenTunnelFn fn, uintptr_t context, const char *settings) {
	return fn(context, settings);
}
static inline int callProtect(AckwrapProtectSocketFn fn, uintptr_t context, int fd) {
	return fn(context, fd);
}
static inline int callClose(AckwrapCloseTunnelFn fn, uintptr_t context) {
	return fn(context);
}
static inline char *callNetworks(AckwrapNetworksFn fn, uintptr_t context) {
	return fn(context);
}
static inline int callInstallPackage(AckwrapInstallPackageFn fn, uintptr_t context, const char *path) {
	return fn(context, path);
}
*/
import "C"

import (
	"encoding/json"
	"errors"
	"runtime"
	"runtime/debug"
	"sync"
	"unsafe"

	"github.com/ackwrap/ackrun/internal/buildinfo"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/mobilehost"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/sagernet/sing-box/service/oomkiller"
)

var host struct {
	sync.Mutex
	current *mobilehost.Backend
}

type startResult struct {
	Endpoint string `json:"endpoint,omitempty"`
	Token    string `json:"token,omitempty"`
	Version  string `json:"version,omitempty"`
	Error    string `json:"error,omitempty"`
}

//export AckwrapStart
func AckwrapStart(dataDir *C.char) *C.char {
	return start(dataDir, nil)
}

//export AckwrapStartVPNBackend
func AckwrapStartVPNBackend(dataDir *C.char, context C.uintptr_t, open C.AckwrapOpenTunnelFn, protect C.AckwrapProtectSocketFn, close C.AckwrapCloseTunnelFn, networks C.AckwrapNetworksFn) *C.char {
	return AckwrapStartVPNBackendWithUpdater(dataDir, context, open, protect, close, networks, nil)
}

//export AckwrapStartVPNBackendWithUpdater
func AckwrapStartVPNBackendWithUpdater(dataDir *C.char, context C.uintptr_t, open C.AckwrapOpenTunnelFn, protect C.AckwrapProtectSocketFn, close C.AckwrapCloseTunnelFn, networks C.AckwrapNetworksFn, install C.AckwrapInstallPackageFn) *C.char {
	if open == nil || close == nil {
		return C.CString(`{"error":"VPN callbacks are required"}`)
	}
	base := nativeVPN{context: context, open: open, protect: protect, close: close, networks: networks}
	if base.HasPacketTunnelPath() {
		// This process embeds box.New directly, bypassing libbox.ReloadSetupOptions.
		// Apply its iOS extension budget before starting even the management service.
		debug.SetGCPercent(oomkiller.DefaultAppleNetworkExtensionGCPercent)
		debug.SetMemoryLimit(oomkiller.DefaultAppleNetworkExtensionMemoryLimit * 4 / 5)
	}
	if install != nil {
		return start(dataDir, nativeMobileVPNUpdater{nativeVPN: base, install: install})
	}
	return start(dataDir, base)
}

func start(dataDir *C.char, vpn service.MobileVPN) *C.char {
	host.Lock()
	defer host.Unlock()
	result := startResult{}
	if host.current != nil {
		result.Error = "Ackwrap is already running"
	} else if backend, err := mobilehost.StartWithVPN(C.GoString(dataDir), vpn); err != nil {
		logging.Error("mobile.backend", "backend startup failed: %v", err)
		result.Error = "Unable to start the Ackwrap backend"
	} else {
		host.current = backend
		result.Endpoint = backend.Endpoint
		result.Token = backend.Token
		result.Version = buildinfo.Version
	}
	value, _ := json.Marshal(result)
	return C.CString(string(value))
}

type nativeVPN struct {
	context  C.uintptr_t
	open     C.AckwrapOpenTunnelFn
	protect  C.AckwrapProtectSocketFn
	close    C.AckwrapCloseTunnelFn
	networks C.AckwrapNetworksFn
}

type nativeMobileVPNUpdater struct {
	nativeVPN
	install C.AckwrapInstallPackageFn
}

func (vpn nativeMobileVPNUpdater) InstallMobilePackage(path string) error {
	if vpn.install == nil {
		return service.ErrAppUpdateUnsupported
	}
	value := C.CString(path)
	defer C.free(unsafe.Pointer(value))
	if C.callInstallPackage(vpn.install, vpn.context, value) != 0 {
		return errors.New("The system package installer could not be started")
	}
	return nil
}

func (vpn nativeVPN) HasPacketTunnelPath() bool {
	return runtime.GOOS == "ios" && vpn.networks != nil
}

func (vpn nativeVPN) MobileNetworks() ([]service.MobileNetwork, error) {
	if vpn.networks == nil {
		return nil, nil
	}
	data := C.callNetworks(vpn.networks, vpn.context)
	if data == nil {
		return nil, errors.New("Could not read the system network interfaces")
	}
	defer C.free(unsafe.Pointer(data))
	var networks []service.MobileNetwork
	err := json.Unmarshal([]byte(C.GoString(data)), &networks)
	return networks, err
}

func (vpn nativeVPN) Open(settings service.MobileTunnelSettings) (int, error) {
	data, err := mobilehost.MarshalTunnelSettings(settings)
	if err != nil {
		return -1, err
	}
	value := C.CString(string(data))
	defer C.free(unsafe.Pointer(value))
	fd := int(C.callOpen(vpn.open, vpn.context, value))
	if fd == -2 {
		return -1, errors.New("Too many VPN routes for this Android version; regenerate the configuration or reduce route exclusions")
	}
	if fd < 0 {
		return -1, errors.New("The system could not establish the VPN tunnel")
	}
	logging.Info("mobile.vpn", "system VPN tunnel established")
	return fd, nil
}

func (vpn nativeVPN) Protect(fd int) error {
	if vpn.protect == nil || C.callProtect(vpn.protect, vpn.context, C.int(fd)) != 0 {
		return errors.New("Could not protect an outbound socket from the VPN")
	}
	return nil
}

func (vpn nativeVPN) Close() error {
	if C.callClose(vpn.close, vpn.context) != 0 {
		return errors.New("Could not release the system VPN tunnel")
	}
	logging.Info("mobile.vpn", "system VPN tunnel released")
	return nil
}

//export AckwrapNetworkChanged
func AckwrapNetworkChanged() {
	service.NotifyMobileNetworkChanged()
}

//export AckwrapConnectVPN
func AckwrapConnectVPN() *C.char {
	host.Lock()
	defer host.Unlock()
	if host.current == nil {
		return C.CString("The Ackwrap backend is not running")
	}
	if err := host.current.ConnectVPN(); err != nil {
		logging.Error("mobile.vpn", "connect failed: %v", err)
		if runtime.GOOS == "android" {
			switch {
			case errors.Is(err, service.ErrNoEnabledNodes):
				return C.CString("NO_ENABLED_NODES")
			case errors.Is(err, service.ErrVPNNoTunnel):
				return C.CString("VPN_NO_TUNNEL")
			}
		}
		return C.CString(err.Error())
	}
	return nil
}

//export AckwrapMeshResumePending
func AckwrapMeshResumePending() C.int {
	host.Lock()
	defer host.Unlock()
	if host.current != nil && host.current.MeshResumePending() {
		return 1
	}
	return 0
}

//export AckwrapDisconnectVPN
func AckwrapDisconnectVPN() *C.char {
	host.Lock()
	defer host.Unlock()
	if host.current != nil {
		if err := host.current.DisconnectVPN(); err != nil {
			logging.Error("mobile.vpn", "disconnect failed: %v", err)
			return C.CString(err.Error())
		}
	}
	return nil
}

//export AckwrapStop
func AckwrapStop() *C.char {
	host.Lock()
	defer host.Unlock()
	if host.current != nil {
		backend := host.current
		host.current = nil
		if err := backend.Close(); err != nil {
			logging.Error("mobile.backend", "backend shutdown failed: %v", err)
			return C.CString("Unable to close the Ackwrap backend cleanly")
		}
	}
	return nil
}

//export AckwrapFreeString
func AckwrapFreeString(value *C.char) {
	C.free(unsafe.Pointer(value))
}

func main() {}
