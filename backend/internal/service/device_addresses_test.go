package service

import (
	"reflect"
	"testing"
)

func TestDeviceAddressLookupRequiresOneLinkAndOneOwner(t *testing.T) {
	const ipv4 = "192.0.2.42/32"
	const mac = "02:00:00:00:00:42"
	const known = `{"dst":"192.0.2.42","dev":"lan","lladdr":"02:00:00:00:00:42","state":["REACHABLE"]},
		{"dst":"2001:db8::3","dev":"lan","lladdr":"02:00:00:00:00:42","state":["PERMANENT"]},
		{"dst":"2001:db8::2","dev":"lan","lladdr":"02:00:00:00:00:42","state":["REACHABLE"]},
		{"dst":"fe80::1","dev":"lan","lladdr":"02:00:00:00:00:42","state":["REACHABLE"]},
		{"dst":"2001:db8::4","dev":"lan","lladdr":"02:00:00:00:00:42","state":["STALE"]},
		{"dst":"2001:db8::5","dev":"lan","lladdr":"02:00:00:00:00:44","state":["REACHABLE"]}`
	for _, source := range []string{ipv4, mac} {
		want := []DeviceAddressMatch{{Source: source, MAC: mac, IPv6: []string{"2001:db8::2", "2001:db8::3"}}}
		for _, excluded := range [][]string{nil, {"guard-vpn"}} {
			got, err := matchDeviceAddresses([]byte("["+known+"]"), []string{source}, excluded)
			if err != nil || !reflect.DeepEqual(got, want) {
				t.Fatalf("exclusions %v: unexpected candidates: %+v %v", excluded, got, err)
			}
		}
	}
	for _, extra := range []string{
		`{"dst":"192.0.2.42","dev":"lan","lladdr":"02:00:00:00:00:43","state":["REACHABLE"]}`,
		`{"dst":"192.0.2.43","dev":"lan","lladdr":"02:00:00:00:00:42","state":["REACHABLE"]}`,
		`{"dst":"2001:db8::8","dev":"other","lladdr":"02:00:00:00:00:42","state":["REACHABLE"]}`,
		`{"dst":"fe80::8","dev":"lan","lladdr":"02:00:00:00:00:42","router":null,"state":["STALE"]}`,
	} {
		got, err := matchDeviceAddresses([]byte("["+known+","+extra+"]"), []string{ipv4}, nil)
		if err != nil || len(got) != 0 {
			t.Fatal("ambiguous neighbour was matched", got, err)
		}
	}
	for _, test := range []struct {
		source   string
		excluded []string
	}{{ipv4, []string{"lan"}}, {"192.0.2.0/24", nil}, {"2001:db8::2/128", nil}} {
		got, err := matchDeviceAddresses([]byte("["+known+"]"), []string{test.source}, test.excluded)
		if err != nil || len(got) != 0 {
			t.Fatal("matched an excluded interface or expanded a non-host source", got, err)
		}
	}
	if _, err := matchDeviceAddresses([]byte("null"), []string{ipv4}, nil); err == nil {
		t.Fatal("invalid neighbour cache accepted")
	}
}
