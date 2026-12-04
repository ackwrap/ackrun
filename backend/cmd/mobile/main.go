//go:build (android || ios) && cgo

// Ackwrap's mobile C ABI. All returned strings belong to the caller.
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"encoding/json"
	"sync"
	"unsafe"

	"github.com/ackwrap/ackrun/internal/buildinfo"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/mobilehost"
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
	host.Lock()
	defer host.Unlock()
	result := startResult{}
	if host.current != nil {
		result.Error = "Ackwrap is already running"
	} else if backend, err := mobilehost.Start(C.GoString(dataDir)); err != nil {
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

//export AckwrapStop
func AckwrapStop() *C.char {
	host.Lock()
	defer host.Unlock()
	if host.current != nil {
		if err := host.current.Close(); err != nil {
			logging.Error("mobile.backend", "backend shutdown failed: %v", err)
			return C.CString("Unable to close the Ackwrap backend cleanly")
		}
		host.current = nil
	}
	return nil
}

//export AckwrapFreeString
func AckwrapFreeString(value *C.char) {
	C.free(unsafe.Pointer(value))
}

func main() {}
