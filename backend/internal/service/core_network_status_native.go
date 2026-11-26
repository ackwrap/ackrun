package service

import (
	"net"
	"net/netip"
	"runtime"
	"slices"
	"strconv"
	"strings"

	"github.com/sagernet/sing/common/json"
	"github.com/sagernet/sing/common/json/badoption"

	"github.com/ackwrap/ackrun/internal/model"
)

func verifyNativeCoreTUN(config []byte) model.RuntimeNetworkCheck {
	unknown := model.RuntimeNetworkCheck{Status: "unknown", Message: "当前 TUN 没有可核验的自动接管记录"}
	if runtime.GOOS != "windows" && runtime.GOOS != "darwin" {
		return unknown
	}
	interfaces, err := net.Interfaces()
	if err != nil {
		return model.RuntimeNetworkCheck{Status: "unknown", Message: "无法读取本机 TUN 接口"}
	}
	return checkNativeTUNInterfaces(runtime.GOOS, config, interfaces, func(iface net.Interface) ([]net.Addr, error) {
		return iface.Addrs()
	})
}

func checkNativeTUNInterfaces(platform string, data []byte, interfaces []net.Interface, addresses func(net.Interface) ([]net.Addr, error)) model.RuntimeNetworkCheck {
	var config struct {
		Inbounds []struct {
			Type          string                           `json:"type"`
			Tag           string                           `json:"tag"`
			InterfaceName string                           `json:"interface_name"`
			Address       badoption.Listable[netip.Prefix] `json:"address"`
		} `json:"inbounds"`
	}
	if err := json.Unmarshal(data, &config); err != nil {
		return model.RuntimeNetworkCheck{Status: "unknown", Message: "无法读取运行实例的 TUN 设置"}
	}
	checked := false
	for _, inbound := range config.Inbounds {
		if inbound.Type != "tun" {
			continue
		}
		name := inbound.InterfaceName
		if platform == "darwin" && inbound.Tag == "tun-in" && name == "tun0" {
			name = ""
		}
		if len(inbound.Address) == 0 {
			return model.RuntimeNetworkCheck{Status: "unknown", Message: "TUN 设置缺少可匹配的地址"}
		}
		_, found, err := findNativeTUNInterface(platform, name, inbound.Address, interfaces, addresses)
		if err != nil {
			return model.RuntimeNetworkCheck{Status: "unknown", Message: "无法读取 TUN 接口地址"}
		}
		if !found {
			return model.RuntimeNetworkCheck{Status: "error", Message: "TUN 接口未启用或地址与运行配置不一致"}
		}
		checked = true
	}
	if !checked {
		return model.RuntimeNetworkCheck{Status: "unknown", Message: "运行配置中缺少 TUN 入站"}
	}
	return model.RuntimeNetworkCheck{Status: "verified", Message: "本机 TUN 接口和配置地址已核验"}
}

func findNativeTUNInterface(platform, name string, wanted []netip.Prefix, interfaces []net.Interface, addresses func(net.Interface) ([]net.Addr, error)) (net.Interface, bool, error) {
	var addressErr error
	for _, iface := range interfaces {
		if iface.Flags&net.FlagUp == 0 || (name != "" && iface.Name != name) || (name == "" && !isAutoNamedTUN(platform, iface.Name)) {
			continue
		}
		actual, err := addresses(iface)
		if err != nil {
			addressErr = err
			continue
		}
		all := true
		for _, prefix := range wanted {
			all = all && slices.ContainsFunc(actual, func(address net.Addr) bool {
				onInterface, err := netip.ParsePrefix(address.String())
				return err == nil && onInterface.Addr() == prefix.Addr()
			})
		}
		if all {
			return iface, true, nil
		}
	}
	return net.Interface{}, false, addressErr
}

func isAutoNamedTUN(platform, name string) bool {
	prefix := "tun"
	if platform == "darwin" {
		prefix = "utun"
	}
	suffix, ok := strings.CutPrefix(name, prefix)
	if !ok || suffix == "" || strings.Trim(suffix, "0123456789") != "" {
		return false
	}
	index, err := strconv.ParseUint(suffix, 10, 31)
	return err == nil && strconv.FormatUint(index, 10) == suffix
}
