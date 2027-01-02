package main

// #include <stdint.h>
import "C"

//export AckwrapReadTrafficTotals
func AckwrapReadTrafficTotals(upload, download *C.int64_t) C.int {
	if upload == nil || download == nil {
		return 0
	}
	host.Lock()
	defer host.Unlock()
	if host.current == nil {
		return 0
	}
	up, down, ok := host.current.VPNTrafficTotals()
	if !ok {
		return 0
	}
	*upload, *download = C.int64_t(up), C.int64_t(down)
	return 1
}
