//go:build darwin && !ios

package service

import (
	"context"
	"errors"
	"fmt"
	"net/netip"
	"os/exec"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/ebitengine/purego"
)

const darwinResolverKey = "State:/Network/Service/B7398B6F-CE2D-4D68-B97B-6CDFDA5A9368/DNS"

func activateDesktopTUNDNS(ctx context.Context, d *desktopTUNDNS) (func(), error) {
	if _, err := d.tunInterface(); err != nil {
		return nil, err
	}
	for _, server := range d.servers {
		// Confirm that the running TUN answers before switching macOS to it.
		if err := probeLocalDNS(ctx, netip.AddrPortFrom(server, 53).String()); err != nil {
			return nil, fmt.Errorf("TUN DNS did not answer: %w", err)
		}
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	release, err := publishDarwinResolver(d.servers)
	if err != nil {
		return nil, err
	}
	deadline, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	ticker := time.NewTicker(100 * time.Millisecond)
	defer ticker.Stop()
	for {
		err := verifyDesktopTUNDNS(deadline, d)
		if err == nil {
			return release, nil
		}
		select {
		case <-deadline.Done():
			release()
			return nil, err
		case <-ticker.C:
		}
	}
}

func verifyDesktopTUNDNS(ctx context.Context, d *desktopTUNDNS) error {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	output, err := exec.CommandContext(ctx, "/usr/sbin/scutil", "--dns").Output()
	if err != nil {
		return errors.New("Could not read macOS system solver configuration")
	}
	if !sameDNSServers(primaryDarwinNameservers(string(output)), d.servers) {
		return errors.New("The MacOS default DNS solver is not used TUN")
	}
	return nil
}

type darwinResolverAPI struct {
	release      func(uintptr)
	dataCreate   func(uintptr, *byte, int) uintptr
	plistCreate  func(uintptr, uintptr, uint64, uintptr, uintptr) uintptr
	stringCreate func(uintptr, string, uint32) uintptr
	storeCreate  func(uintptr, uintptr, uintptr, uintptr) uintptr
	storeAddTemp func(uintptr, uintptr, uintptr) uint8
	storeError   func() int32
}

var loadDarwinResolverAPI = sync.OnceValues(func() (darwinResolverAPI, error) {
	var api darwinResolverAPI
	core, err := purego.Dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", purego.RTLD_LOCAL|purego.RTLD_NOW)
	if err != nil {
		return api, err
	}
	sc, err := purego.Dlopen("/System/Library/Frameworks/SystemConfiguration.framework/SystemConfiguration", purego.RTLD_LOCAL|purego.RTLD_NOW)
	if err != nil {
		_ = purego.Dlclose(core)
		return api, err
	}
	for _, symbol := range []struct {
		lib  uintptr
		name string
		dest any
	}{
		{core, "CFRelease", &api.release},
		{core, "CFDataCreate", &api.dataCreate},
		{core, "CFPropertyListCreateWithData", &api.plistCreate},
		{core, "CFStringCreateWithCString", &api.stringCreate},
		{sc, "SCDynamicStoreCreate", &api.storeCreate},
		{sc, "SCDynamicStoreAddTemporaryValue", &api.storeAddTemp},
		{sc, "SCError", &api.storeError},
	} {
		address, err := purego.Dlsym(symbol.lib, symbol.name)
		if err != nil {
			_ = purego.Dlclose(sc)
			_ = purego.Dlclose(core)
			return darwinResolverAPI{}, err
		}
		purego.RegisterFunc(symbol.dest, address)
	}
	return api, nil
})

func publishDarwinResolver(servers []netip.Addr) (func(), error) {
	api, err := loadDarwinResolverAPI()
	if err != nil {
		return nil, fmt.Errorf("Failed to load MacOS SystemConfiguration: %w", err)
	}
	const utf8 = 0x08000100 // kCFStringEncodingUTF8
	label := api.stringCreate(0, "Ackwrap TUN DNS", utf8)
	key := api.stringCreate(0, darwinResolverKey, utf8)
	if label == 0 || key == 0 {
		for _, stringRef := range []uintptr{label, key} {
			if stringRef != 0 {
				api.release(stringRef)
			}
		}
		return nil, errors.New("Could not construct MacOS DNS configuration key")
	}
	defer api.release(label)
	defer api.release(key)
	plist := darwinResolverPlist(servers)
	data := api.dataCreate(0, &plist[0], len(plist))
	if data == 0 {
		return nil, errors.New("Could not create macOS DNS profile data")
	}
	defer api.release(data)
	resolver := api.plistCreate(0, data, 0, 0, 0)
	if resolver == 0 {
		return nil, errors.New("Could not parse macOS DNS configuration data")
	}
	defer api.release(resolver)
	// SCError reports the last failure on the calling thread.
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	store := api.storeCreate(0, label, 0, 0)
	if store == 0 {
		return nil, fmt.Errorf("Unable to create MacOS DNS Session (SCError) %d)", api.storeError())
	}
	// A temporary key belongs to the open session. Closing it or exiting
	// removes only this entry, with no changes to existing network services.
	if api.storeAddTemp(store, key, resolver) == 0 {
		code := api.storeError()
		api.release(store)
		return nil, fmt.Errorf("Could not register MacOS temporary DNS parser (SCError) %d)", code)
	}
	return sync.OnceFunc(func() { api.release(store) }), nil
}

func darwinResolverPlist(servers []netip.Addr) []byte {
	var b strings.Builder
	b.WriteString(`<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>SearchOrder</key><integer>100000</integer><key>SupplementalMatchDomains</key><array><string></string></array><key>ServerAddresses</key><array>`)
	for _, server := range servers {
		fmt.Fprintf(&b, "<string>%s</string>", server)
	}
	b.WriteString("</array></dict></plist>")
	return []byte(b.String())
}
