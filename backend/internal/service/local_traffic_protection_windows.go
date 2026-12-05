//go:build windows && (amd64 || arm64)

package service

import (
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
	"net/netip"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"unsafe"

	"github.com/ackwrap/ackrun/internal/paths"
	"golang.org/x/sys/windows"
	"golang.zx2c4.com/wireguard/windows/tunnel/winipcfg"
)

// Bindings for the 64-bit fwpmtypes.h ABI.
type localWFPDisplay struct {
	name, description *uint16
}

type localWFPBlob struct {
	length uint32
	data   *byte
}

type localWFPValue struct {
	kind uint32
	data uintptr // FWP_VALUE0 union
}

type localWFPCondition struct {
	field windows.GUID
	match uint32
	value localWFPValue
}

type localWFPAction struct {
	kind uint32
	key  windows.GUID
}

type localWFPFilter struct {
	key             windows.GUID
	display         localWFPDisplay
	flags           uint32
	provider        *windows.GUID
	providerData    localWFPBlob
	layer, sublayer windows.GUID
	weight          localWFPValue
	conditionCount  uint32
	conditions      *localWFPCondition
	action          localWFPAction
	context         [2]uint64
	reserved        *windows.GUID
	id              uint64
	effectiveWeight localWFPValue
}

type localWFPSubLayer struct {
	key          windows.GUID
	display      localWFPDisplay
	flags        uint32
	provider     *windows.GUID
	providerData localWFPBlob
	weight       uint16
}

const (
	wfpPersistent       = 0x01
	wfpClearActionRight = 0x08
	wfpDisabled         = 0x20
	wfpBlock            = 0x1001
	wfpPermit           = 0x1002
	wfpU8               = 1
	wfpU16              = 2
	wfpU32              = 3
	wfpU64              = 4
	wfpBlob             = 12
	wfpIPv4Mask         = 0x100
	wfpIPv6Mask         = 0x101
	wfpMatchFlagsAll    = 6
	wfpLoopback         = 1

	wfpFilterNotFound   syscall.Errno = 0x80320003
	wfpSublayerNotFound syscall.Errno = 0x80320007
	wfpAlreadyExists    syscall.Errno = 0x80320009
)

var (
	wfpDLL         = windows.NewLazySystemDLL("fwpuclnt.dll")
	wfpOpen        = wfpDLL.NewProc("FwpmEngineOpen0")
	wfpClose       = wfpDLL.NewProc("FwpmEngineClose0")
	wfpBegin       = wfpDLL.NewProc("FwpmTransactionBegin0")
	wfpCommit      = wfpDLL.NewProc("FwpmTransactionCommit0")
	wfpAbort       = wfpDLL.NewProc("FwpmTransactionAbort0")
	wfpGetAppID    = wfpDLL.NewProc("FwpmGetAppIdFromFileName0")
	wfpFree        = wfpDLL.NewProc("FwpmFreeMemory0")
	wfpAddSubLayer = wfpDLL.NewProc("FwpmSubLayerAdd0")
	wfpDelSubLayer = wfpDLL.NewProc("FwpmSubLayerDeleteByKey0")
	wfpAddFilter   = wfpDLL.NewProc("FwpmFilterAdd0")
	wfpGetFilter   = wfpDLL.NewProc("FwpmFilterGetByKey0")
	wfpDelFilter   = wfpDLL.NewProc("FwpmFilterDeleteByKey0")
	wfpEnumCreate  = wfpDLL.NewProc("FwpmFilterCreateEnumHandle0")
	wfpEnumNext    = wfpDLL.NewProc("FwpmFilterEnum0")
	wfpEnumClose   = wfpDLL.NewProc("FwpmFilterDestroyEnumHandle0")

	wfpALELayers = [...]windows.GUID{
		// Outbound connect and inbound accept, IPv4 then IPv6.
		wfpGUID("c38d57d1-05a7-4c33-904f-7fbceee60e82"),
		wfpGUID("e1cd9fe7-f4b5-4273-96c0-592e487b8650"),
		wfpGUID("4a72393b-319f-44bc-84c3-ba54dcb3b6b4"),
		wfpGUID("a3b42c97-9f04-4672-b87e-cee9c483257f"),
	}
	wfpConditionFlags = wfpGUID("632ce23b-5167-435c-86d7-e903684aa80c")
	wfpConditionApp   = wfpGUID("d78e1e87-8644-4ea5-9437-d809ecefc971")
	wfpConditionLUID  = wfpGUID("4cd62a49-59c3-4969-b7f3-bda5d32890a4")
	wfpConditionProto = wfpGUID("3971ef2b-623e-4f9a-8cb1-6e79b806b9a7")
	wfpConditionLocal = wfpGUID("0c1ba1af-5765-453f-af22-a8f791ac775b")
	wfpConditionPeer  = wfpGUID("c35a604d-d22b-4e1a-91b4-68f674ee674b")
	wfpConditionAddr  = wfpGUID("b235ae9a-1d64-49b8-a44c-5ff3d9095045")
)

func wfpGUID(id string) windows.GUID {
	guid, err := windows.GUIDFromString("{" + id + "}")
	if err != nil {
		panic(err)
	}
	return guid
}

type wfpLocalTrafficFirewall struct {
	seed string
}

func newLocalTrafficFirewall(p *paths.Paths) localTrafficFirewall {
	return wfpLocalTrafficFirewall{seed: strings.ToLower(filepath.Clean(p.DataDir))}
}

func (g wfpLocalTrafficFirewall) key(index int) windows.GUID {
	digest := sha256.Sum256(fmt.Appendf(nil, "ackwrap/local-traffic/v1/%d/%s", index, g.seed))
	return windows.GUID{
		Data1: binary.BigEndian.Uint32(digest[:4]),
		Data2: binary.BigEndian.Uint16(digest[4:6]),
		Data3: binary.BigEndian.Uint16(digest[6:8]),
		Data4: [8]byte(digest[8:16]),
	}
}

//go:uintptrescapes
func localWFPCall(proc *windows.LazyProc, args ...uintptr) error {
	if err := proc.Find(); err != nil {
		return errors.New("Windows Filtering Platform is not available")
	}
	code, _, _ := proc.Call(args...)
	if code != 0 {
		return syscall.Errno(code)
	}
	return nil
}

func withLocalWFP(fn func(engine uintptr) error) error {
	var engine uintptr
	if err := localWFPCall(wfpOpen, 0, 10, 0, 0, uintptr(unsafe.Pointer(&engine))); err != nil {
		return fmt.Errorf("Could not access WFP. Administrator privileges are required: %w", err)
	}
	defer localWFPCall(wfpClose, engine)
	return fn(engine)
}

func localWFPTransaction(engine uintptr, apply func() error) error {
	if err := localWFPCall(wfpBegin, engine, 0); err != nil {
		return err
	}
	if err := apply(); err != nil {
		return errors.Join(err, localWFPCall(wfpAbort, engine))
	}
	if err := localWFPCall(wfpCommit, engine); err != nil {
		return errors.Join(err, localWFPCall(wfpAbort, engine))
	}
	return nil
}

func (g wfpLocalTrafficFirewall) deleteFilters(engine uintptr) error {
	var cursor uintptr
	if err := localWFPCall(wfpEnumCreate, engine, 0, uintptr(unsafe.Pointer(&cursor))); err != nil {
		return err
	}
	defer localWFPCall(wfpEnumClose, engine, cursor)
	sublayer := g.key(-1)
	var owned []windows.GUID
	for {
		var filters **localWFPFilter
		var count uint32
		if err := localWFPCall(wfpEnumNext, engine, cursor, 128, uintptr(unsafe.Pointer(&filters)), uintptr(unsafe.Pointer(&count))); err != nil {
			return err
		}
		for _, filter := range unsafe.Slice(filters, count) {
			if filter.sublayer == sublayer {
				owned = append(owned, filter.key)
			}
		}
		if filters != nil {
			_ = localWFPCall(wfpFree, uintptr(unsafe.Pointer(&filters)))
		}
		if count < 128 {
			break
		}
	}
	for _, key := range owned {
		if err := localWFPCall(wfpDelFilter, engine, uintptr(unsafe.Pointer(&key))); err != nil {
			return err
		}
	}
	return nil
}

func (g wfpLocalTrafficFirewall) Apply(config []byte, allowTunnel bool, lan []netip.Prefix) error {
	var luid winipcfg.LUID
	if allowTunnel {
		iface, _, err := localTrafficTunnel(config)
		if err != nil {
			return err
		}
		luid, err = winipcfg.LUIDFromIndex(uint32(iface.Index))
		if err != nil || luid == 0 {
			return errors.New("Unable to verify Windows TUN interface identification")
		}
	}
	executable, err := os.Executable()
	if err != nil {
		return errors.New("Could not recognize Ackwrap backend process")
	}
	path, err := windows.UTF16PtrFromString(executable)
	if err != nil {
		return errors.New("Could not recognize Ackwrap backend process")
	}
	var appID *localWFPBlob
	if err := localWFPCall(wfpGetAppID, uintptr(unsafe.Pointer(path)), uintptr(unsafe.Pointer(&appID))); err != nil {
		return fmt.Errorf("Could not read WFP application identifier: %w", err)
	}
	defer localWFPCall(wfpFree, uintptr(unsafe.Pointer(&appID)))
	var pin runtime.Pinner
	pin.Pin(&luid)
	defer pin.Unpin()

	title, _ := windows.UTF16PtrFromString("Ackwrap local traffic protection")
	sublayer := localWFPSubLayer{
		key:     g.key(-1),
		display: localWFPDisplay{name: title},
		flags:   wfpPersistent,
		weight:  0xffff,
	}
	return withLocalWFP(func(engine uintptr) error {
		return localWFPTransaction(engine, func() error {
			err := localWFPCall(wfpAddSubLayer, engine, uintptr(unsafe.Pointer(&sublayer)), 0)
			if err != nil && !errors.Is(err, wfpAlreadyExists) {
				return err
			}
			if err := g.deleteFilters(engine); err != nil {
				return err
			}
			for layerIndex, layer := range wfpALELayers {
				slot := 0
				add := func(action, weight uint32, conditions ...localWFPCondition) error {
					rule := localWFPFilter{
						key:            g.key(slot*len(wfpALELayers) + layerIndex),
						display:        sublayer.display,
						flags:          wfpPersistent,
						layer:          layer,
						sublayer:       sublayer.key,
						weight:         localWFPValue{kind: wfpU8, data: uintptr(weight)},
						action:         localWFPAction{kind: action},
						conditionCount: uint32(len(conditions)),
					}
					slot++
					if action == wfpBlock {
						rule.flags |= wfpClearActionRight
					}
					if len(conditions) != 0 {
						rule.conditions = &conditions[0]
					}
					return localWFPCall(wfpAddFilter, engine, uintptr(unsafe.Pointer(&rule)), 0, 0)
				}
				if err := add(wfpBlock, 0); err != nil {
					return err
				}
				if err := add(wfpPermit, 15, localWFPCondition{field: wfpConditionFlags, match: wfpMatchFlagsAll, value: localWFPValue{kind: wfpU32, data: wfpLoopback}}); err != nil {
					return err
				}
				if err := add(wfpPermit, 15, wfpEqual(wfpConditionApp, wfpBlob, uintptr(unsafe.Pointer(appID)))); err != nil {
					return err
				}
				if allowTunnel {
					if err := add(wfpPermit, 15, wfpEqual(wfpConditionLUID, wfpU64, uintptr(unsafe.Pointer(&luid)))); err != nil {
						return err
					}
				}
				dhcpClient, dhcpServer := uintptr(68), uintptr(67)
				if layerIndex >= 2 {
					dhcpClient, dhcpServer = 546, 547
				}
				if err := add(wfpPermit, 15, wfpEqual(wfpConditionProto, wfpU8, 17), wfpEqual(wfpConditionLocal, wfpU16, dhcpClient), wfpEqual(wfpConditionPeer, wfpU16, dhcpServer)); err != nil {
					return err
				}
				if layerIndex >= 2 {
					for _, kind := range [...]uintptr{133, 134, 135, 136} {
						if err := add(wfpPermit, 15, wfpEqual(wfpConditionProto, wfpU8, 58), wfpEqual(wfpConditionLocal, wfpU16, kind), wfpEqual(wfpConditionPeer, wfpU16, 0)); err != nil {
							return err
						}
					}
				}
				for _, proto := range [...]uintptr{6, 17} {
					for _, port := range [...]uintptr{53, 853} {
						if err := add(wfpBlock, 12, wfpEqual(wfpConditionProto, wfpU8, proto), wfpEqual(wfpConditionPeer, wfpU16, port)); err != nil {
							return err
						}
					}
				}
				for _, prefix := range lan {
					if prefix.Addr().Is4() == (layerIndex < 2) {
						if err := add(wfpPermit, 10, wfpNetworkCondition(prefix, &pin)); err != nil {
							return err
						}
					}
				}
			}
			return nil
		})
	})
}

func wfpEqual(field windows.GUID, kind uint32, value uintptr) localWFPCondition {
	return localWFPCondition{field: field, value: localWFPValue{kind: kind, data: value}}
}

func wfpNetworkCondition(prefix netip.Prefix, pin *runtime.Pinner) localWFPCondition {
	if prefix.Addr().Is4() {
		mask := [2]uint32{
			binary.BigEndian.Uint32(prefix.Addr().AsSlice()),
			^uint32(0) << (32 - prefix.Bits()),
		}
		pin.Pin(&mask)
		return wfpEqual(wfpConditionAddr, wfpIPv4Mask, uintptr(unsafe.Pointer(&mask)))
	}
	var mask [17]byte
	copy(mask[:16], prefix.Addr().AsSlice())
	mask[16] = byte(prefix.Bits())
	pin.Pin(&mask)
	return wfpEqual(wfpConditionAddr, wfpIPv6Mask, uintptr(unsafe.Pointer(&mask)))
}

func (g wfpLocalTrafficFirewall) IsInstalled() (bool, error) {
	count := 0
	err := withLocalWFP(func(engine uintptr) error {
		for index, layer := range wfpALELayers {
			key := g.key(index)
			var filter *localWFPFilter
			err := localWFPCall(wfpGetFilter, engine, uintptr(unsafe.Pointer(&key)), uintptr(unsafe.Pointer(&filter)))
			if errors.Is(err, wfpFilterNotFound) {
				continue
			}
			if err != nil {
				return err
			}
			valid := filter != nil && filter.layer == layer && filter.sublayer == g.key(-1) &&
				filter.flags&(wfpPersistent|wfpDisabled|wfpClearActionRight) == wfpPersistent|wfpClearActionRight &&
				filter.action.kind == wfpBlock && filter.conditionCount == 0
			_ = localWFPCall(wfpFree, uintptr(unsafe.Pointer(&filter)))
			if !valid {
				return errors.New("WFP Disruption Rules Changed")
			}
			count++
		}
		if count != 0 && count != len(wfpALELayers) {
			return errors.New("WFP double-barrel rules are incomplete")
		}
		return nil
	})
	return count == len(wfpALELayers) && err == nil, err
}

func (g wfpLocalTrafficFirewall) Remove() error {
	return withLocalWFP(func(engine uintptr) error {
		return localWFPTransaction(engine, func() error {
			if err := g.deleteFilters(engine); err != nil {
				return err
			}
			key := g.key(-1)
			err := localWFPCall(wfpDelSubLayer, engine, uintptr(unsafe.Pointer(&key)))
			if errors.Is(err, wfpSublayerNotFound) {
				return nil
			}
			return err
		})
	})
}
