package service

import (
	"database/sql"
	"errors"
	"fmt"
	"net"
	"net/url"
	"regexp"
	"strings"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

var (
	ErrGeoIPProviderInvalid     = errors.New("GeoIPProvider Settings Invalid")
	ErrSettingsResourceNotFound = errors.New("Set Resource does not exist")
	jsonPathPattern             = regexp.MustCompile(`^[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*$`)
	queryParameterPattern       = regexp.MustCompile(`^[A-Za-z0-9_-]+$`)
)

var geoIPProviderTemplates = []model.GeoIPProviderTemplate{
	{
		Key: "ip.sb", Name: "IP.SB", URL: "https://api.ip.sb/geoip/{ip}",
		Mapping: model.GeoIPFieldMapping{ASN: "asn", CountryCode: "country_code", Country: "country", Province: "region", City: "city", Latitude: "latitude", Longitude: "longitude", ISP: "isp", Owner: "organization"},
	},
	{
		Key: "baidu", Name: "Baidu IP", URL: "https://opendata.baidu.com/api.php?resource_id=6006&oe=utf8", IPParameter: "query",
		Mapping: model.GeoIPFieldMapping{Country: "data.0.location"},
	},
	{Key: "custom", Name: "Custom JSON endpoint"},
}

func (svc *SettingsService) ListGeoIPProviders() (*model.GeoIPProviderListResponse, error) {
	items, err := svc.store.ListGeoIPProviders()
	if err != nil {
		return nil, err
	}
	return &model.GeoIPProviderListResponse{Items: items, Templates: geoIPProviderTemplates}, nil
}

func (svc *SettingsService) CreateGeoIPProvider(req *model.GeoIPProviderRequest) (*model.GeoIPProvider, error) {
	if err := applyAndValidateGeoIPProvider(req, true); err != nil {
		return nil, err
	}
	item, err := svc.store.CreateGeoIPProvider(req)
	if err == nil {
		logging.Info("settings.geoip_provider", "GeoIPProvider created id=%d template=%s", item.ID, item.Template)
	}
	return item, err
}

func (svc *SettingsService) UpdateGeoIPProvider(id int64, req *model.GeoIPProviderRequest) (*model.GeoIPProvider, error) {
	existing, err := svc.store.GetGeoIPProvider(id)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrSettingsResourceNotFound
	}
	if err != nil {
		return nil, err
	}
	if existing.Builtin {
		req.Template = existing.Template
		req.URL = existing.URL
		req.IPParameter = existing.IPParameter
		req.Mapping = existing.Mapping
	}
	if err := applyAndValidateGeoIPProvider(req, false); err != nil {
		return nil, err
	}
	if existing.IsDefault && (!req.Enabled || !req.IsDefault) {
		return nil, fmt.Errorf("%w: DefaultProvider must be enabled; please set otherProviders as default first", ErrGeoIPProviderInvalid)
	}
	item, err := svc.store.UpdateGeoIPProvider(id, req)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrSettingsResourceNotFound
	}
	if err == nil {
		logging.Info("settings.geoip_provider", "GeoIPProvider updated id=%d enabled=%v default=%v", id, req.Enabled, req.IsDefault)
	}
	return item, err
}

func (svc *SettingsService) DeleteGeoIPProvider(id int64) (*model.ActionResponse, error) {
	item, err := svc.store.GetGeoIPProvider(id)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrSettingsResourceNotFound
	}
	if err != nil {
		return nil, err
	}
	if item.Builtin {
		return nil, fmt.Errorf("%w: InternalProvider cannot be deleted and can be disabled", ErrGeoIPProviderInvalid)
	}
	if item.IsDefault {
		return nil, fmt.Errorf("%w: DefaultProvider cannot be deleted", ErrGeoIPProviderInvalid)
	}
	if err := svc.store.DeleteGeoIPProvider(id); err != nil {
		return nil, err
	}
	logging.Info("settings.geoip_provider", "GeoIPProvider deleted id=%d", id)
	return &model.ActionResponse{Success: true, Message: "GeoIP provider deleted"}, nil
}

func applyAndValidateGeoIPProvider(req *model.GeoIPProviderRequest, applyTemplate bool) error {
	req.Name = strings.TrimSpace(req.Name)
	req.Template = strings.TrimSpace(req.Template)
	req.URL = strings.TrimSpace(req.URL)
	req.IPParameter = strings.TrimSpace(req.IPParameter)
	if req.Name == "" {
		return fmt.Errorf("%w: Name cannot be empty", ErrGeoIPProviderInvalid)
	}
	if req.Template == "" {
		req.Template = "custom"
	}
	if req.IsDefault && !req.Enabled {
		return fmt.Errorf("%w: DefaultProvider must be enabled", ErrGeoIPProviderInvalid)
	}
	if !applyTemplate && req.Template == "builtin" {
		return nil
	}
	if applyTemplate && req.Template != "custom" {
		var found *model.GeoIPProviderTemplate
		for i := range geoIPProviderTemplates {
			if geoIPProviderTemplates[i].Key == req.Template {
				found = &geoIPProviderTemplates[i]
				break
			}
		}
		if found == nil {
			return fmt.Errorf("%w: Unknown preset template", ErrGeoIPProviderInvalid)
		}
		req.URL, req.IPParameter, req.Mapping = found.URL, found.IPParameter, found.Mapping
	}
	parsed, err := url.ParseRequestURI(req.URL)
	if err != nil || parsed.Scheme != "https" || parsed.Host == "" || parsed.User != nil || parsed.Fragment != "" {
		return fmt.Errorf("%w: Custom interfaces must be unsupported and partial HTTPS URLs", ErrGeoIPProviderInvalid)
	}
	if ip := net.ParseIP(parsed.Hostname()); ip != nil && !isPublicGeoIP(ip) {
		return fmt.Errorf("%w: Custom interfaces cannot point to the machine or private network", ErrGeoIPProviderInvalid)
	}
	if !strings.Contains(req.URL, "{ip}") && !queryParameterPattern.MatchString(req.IPParameter) {
		return fmt.Errorf("%w: URL must contain {ip} or provide a valid IP query parameter name", ErrGeoIPProviderInvalid)
	}
	paths := []string{req.Mapping.ASN, req.Mapping.Country, req.Mapping.CountryCode, req.Mapping.CountryEn, req.Mapping.Province, req.Mapping.ProvinceEn, req.Mapping.City, req.Mapping.CityEn, req.Mapping.District, req.Mapping.Owner, req.Mapping.ISP, req.Mapping.Domain, req.Mapping.Whois, req.Mapping.Latitude, req.Mapping.Longitude, req.Mapping.Prefix}
	if req.Mapping.Country == "" && req.Mapping.CountryCode == "" {
		return fmt.Errorf("%w: JSON map requires at least country or country_code", ErrGeoIPProviderInvalid)
	}
	for _, path := range paths {
		if path != "" && !jsonPathPattern.MatchString(path) {
			return fmt.Errorf("%w: JSON Field Path %q  Invalid", ErrGeoIPProviderInvalid, path)
		}
	}
	return nil
}

func (svc *SettingsService) ListConnectivityTargets() ([]model.ConnectivityTarget, error) {
	return svc.store.ListConnectivityTargets()
}

func (svc *SettingsService) CreateConnectivityTarget(req *model.ConnectivityTargetRequest) (*model.ConnectivityTarget, error) {
	if err := validateConnectivityTarget(req); err != nil {
		return nil, err
	}
	if _, err := svc.store.GetConnectivityTargetByURL(req.URL); err == nil {
		return nil, fmt.Errorf("%w: This connection URL already exists", ErrConnectivitySettingsInvalid)
	} else if !errors.Is(err, sql.ErrNoRows) {
		return nil, err
	}
	item, err := svc.store.CreateConnectivityTarget(req)
	if err == nil {
		logging.Info("settings.connectivity_target", "Connected address created id=%d", item.ID)
	}
	return item, err
}

func (svc *SettingsService) UpdateConnectivityTarget(id int64, req *model.ConnectivityTargetRequest) (*model.ConnectivityTarget, error) {
	if err := validateConnectivityTarget(req); err != nil {
		return nil, err
	}
	existing, err := svc.store.GetConnectivityTarget(id)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrSettingsResourceNotFound
	}
	if err != nil {
		return nil, err
	}
	if existing.Builtin {
		req.URL = existing.URL
	}
	if duplicate, err := svc.store.GetConnectivityTargetByURL(req.URL); err == nil && duplicate.ID != id {
		return nil, fmt.Errorf("%w: This connection URL already exists", ErrConnectivitySettingsInvalid)
	} else if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return nil, err
	}
	settings, err := svc.store.GetConnectivitySettings()
	if err != nil {
		return nil, err
	}
	if settings.TestURL == existing.URL && !req.Enabled {
		return nil, fmt.Errorf("%w: The connection address currently in use cannot be disabled", ErrConnectivitySettingsInvalid)
	}
	if settings.TestURL == existing.URL && req.URL != existing.URL {
		return nil, fmt.Errorf("%w: URL cannot be modified from the currently used connection address, switch to another address", ErrConnectivitySettingsInvalid)
	}
	item, err := svc.store.UpdateConnectivityTarget(id, req)
	if err != nil {
		return nil, err
	}
	logging.Info("settings.connectivity_target", "Connected address updated id =%d enabled=%v", id, req.Enabled)
	return item, nil
}

func (svc *SettingsService) DeleteConnectivityTarget(id int64) (*model.ActionResponse, error) {
	item, err := svc.store.GetConnectivityTarget(id)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrSettingsResourceNotFound
	}
	if err != nil {
		return nil, err
	}
	if item.Builtin {
		return nil, fmt.Errorf("%w: Inline connectivity address cannot be deleted and can be disabled", ErrConnectivitySettingsInvalid)
	}
	settings, err := svc.store.GetConnectivitySettings()
	if err != nil {
		return nil, err
	}
	if settings.TestURL == item.URL {
		return nil, fmt.Errorf("%w: The currently used connectivity address cannot be deleted", ErrConnectivitySettingsInvalid)
	}
	if err := svc.store.DeleteConnectivityTarget(id); err != nil {
		return nil, err
	}
	logging.Info("settings.connectivity_target", "Connected address deleted id=%d", id)
	return &model.ActionResponse{Success: true, Message: "connectivity target deleted"}, nil
}

func validateConnectivityTarget(req *model.ConnectivityTargetRequest) error {
	req.Name = strings.TrimSpace(req.Name)
	req.URL = strings.TrimSpace(req.URL)
	if req.Name == "" {
		return fmt.Errorf("%w: Connectivity address name cannot be empty", ErrConnectivitySettingsInvalid)
	}
	if err := validateUpdateURL(req.URL, "Connectivity Address"); err != nil {
		return fmt.Errorf("%w: %v", ErrConnectivitySettingsInvalid, err)
	}
	return nil
}
