package geoquery

import (
	"fmt"
	"net/netip"
	"os"
	"slices"
	"strings"
	"sync"

	"github.com/oschwald/maxminddb-golang"
)

type GeoIPReader struct {
	reader     *maxminddb.Reader
	prefixes   map[string][]netip.Prefix
	prefixOnce sync.Once
	prefixErr  error
}

func OpenGeoIP(path string) (*GeoIPReader, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	data, err := readDatabase(file)
	if err != nil {
		return nil, err
	}
	return NewGeoIPReader(data)
}

// NewGeoIPReader uses the supplied immutable database bytes until Close.
func NewGeoIPReader(data []byte) (*GeoIPReader, error) {
	return newGeoIPReader(data, nil)
}

// ValidatedGeoIPCodes validates every network but retains only the categories
// during a database update. The packet tunnel does not need a full CIDR index.
func ValidatedGeoIPCodes(data []byte) ([]string, error) {
	indexOnly := ""
	reader, err := newGeoIPReader(data, &indexOnly)
	if err != nil {
		return nil, err
	}
	defer reader.Close()
	return reader.Codes()
}

// ReadGeoIPCategory validates every network but builds only the requested
// prefix list. The one-shot rule compiler takes ownership of that list.
func ReadGeoIPCategory(path, code string) ([]netip.Prefix, error) {
	data, err := ReadDatabaseFile(path)
	if err != nil {
		return nil, err
	}
	wanted := strings.ToLower(code)
	reader, err := newGeoIPReader(data, &wanted)
	if err != nil {
		return nil, err
	}
	defer reader.Close()
	return reader.prefixesForCode(code)
}

// A nil selector keeps all categories. An empty selector collects only codes.
func newGeoIPReader(data []byte, wanted *string) (*GeoIPReader, error) {
	if len(data) == 0 || int64(len(data)) > MaxDatabaseSize {
		return nil, fmt.Errorf("invalid geo database size: %d", len(data))
	}
	database, dbErr := maxminddb.FromBytes(data)
	if dbErr == nil {
		if database.Metadata.DatabaseType != "sing-geoip" {
			database.Close()
			return nil, fmt.Errorf("incorrect database type, expected sing-geoip, got %s", database.Metadata.DatabaseType)
		}
		reader := &GeoIPReader{reader: database}
		if wanted != nil {
			reader.prefixOnce.Do(func() { reader.scanPrefixes(wanted) })
		}
		return reader, nil
	}
	prefixes, err := scanGeoIPDAT(data, wanted)
	if err != nil {
		return nil, err
	}
	return &GeoIPReader{prefixes: prefixes}, nil
}

// Lookup keeps the country-oriented API used by node exit information. An ASN
// category must not shadow a matching country.
func (r *GeoIPReader) Lookup(addr netip.Addr) string {
	codes := r.LookupCodes(addr)
	for _, code := range codes {
		if len(code) == 2 && code[0] >= 'a' && code[0] <= 'z' && code[1] >= 'a' && code[1] <= 'z' {
			return code
		}
	}
	if len(codes) > 0 {
		return codes[0]
	}
	return "unknown"
}

func (r *GeoIPReader) LookupCodes(addr netip.Addr) []string {
	if !addr.IsValid() {
		return nil
	}
	addr = addr.Unmap()
	if r.reader != nil {
		var code string
		if r.reader.Lookup(addr.AsSlice(), &code) == nil && code != "" {
			return []string{strings.ToLower(code)}
		}
		return nil
	}
	var codes []string
	// Queries are occasional; scanning avoids a second full prefix index in
	// memory on routers, including during downloads and rule-set conversion.
	for code, prefixes := range r.prefixes {
		for _, prefix := range prefixes {
			if prefix.Contains(addr) {
				codes = append(codes, code)
				break
			}
		}
	}
	slices.Sort(codes)
	return codes
}

func (r *GeoIPReader) loadPrefixes() {
	r.scanPrefixes(nil)
}

func (r *GeoIPReader) scanPrefixes(wanted *string) {
	if r.reader == nil {
		return
	}
	r.prefixes = make(map[string][]netip.Prefix)
	networks := r.reader.Networks(maxminddb.SkipAliasedNetworks)
	for networks.Next() {
		var code string
		network, err := networks.Network(&code)
		if err != nil {
			r.prefixErr = err
			return
		}
		addr, ok := netip.AddrFromSlice(network.IP)
		bits, _ := network.Mask.Size()
		if !ok {
			r.prefixErr = fmt.Errorf("invalid GeoIP database network")
			return
		}
		code = strings.ToLower(code)
		if wanted != nil && (*wanted == "" || *wanted != code) {
			r.prefixes[code] = nil
		} else {
			r.prefixes[code] = append(r.prefixes[code], netip.PrefixFrom(addr.Unmap(), bits).Masked())
		}
	}
	r.prefixErr = networks.Err()
}

func (r *GeoIPReader) Codes() ([]string, error) {
	r.prefixOnce.Do(r.loadPrefixes)
	if r.prefixErr != nil {
		return nil, r.prefixErr
	}
	codes := make([]string, 0, len(r.prefixes))
	for code := range r.prefixes {
		codes = append(codes, code)
	}
	slices.Sort(codes)
	return codes, nil
}

func (r *GeoIPReader) Prefixes(code string) ([]netip.Prefix, error) {
	prefixes, err := r.prefixesForCode(code)
	return slices.Clone(prefixes), err
}

func (r *GeoIPReader) prefixesForCode(code string) ([]netip.Prefix, error) {
	r.prefixOnce.Do(r.loadPrefixes)
	if r.prefixErr != nil {
		return nil, r.prefixErr
	}
	prefixes, exists := r.prefixes[strings.ToLower(code)]
	if !exists {
		return nil, fmt.Errorf("geoip code %q not exists", code)
	}
	return prefixes, nil
}

func (r *GeoIPReader) Close() error {
	if r.reader != nil {
		return r.reader.Close()
	}
	return nil
}
