//go:build windows && (amd64 || arm64)

package service

import (
	"testing"
	"unsafe"
)

func TestLocalWFPBindingsMatchWindowsABI(t *testing.T) {
	var filter localWFPFilter
	if unsafe.Sizeof(filter) != 200 || unsafe.Offsetof(filter.action) != 128 ||
		unsafe.Offsetof(filter.context) != 152 || unsafe.Offsetof(filter.id) != 176 ||
		unsafe.Sizeof(localWFPCondition{}) != 40 || unsafe.Sizeof(localWFPSubLayer{}) != 72 {
		t.Fatal("WFP structs do not match the 64-bit Windows SDK layout")
	}
}
