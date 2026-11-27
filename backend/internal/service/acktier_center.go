package service

import (
	"context"
	"crypto/ed25519"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"
)

type AckTierCenterConfig struct {
	URL           string
	ControllerDir string
	TLSCAFile     string
}

func AckTierCenterConfigFromEnv() AckTierCenterConfig {
	return AckTierCenterConfig{
		URL:           strings.TrimSpace(os.Getenv("ACKWRAP_ACKTIER_CENTER_URL")),
		ControllerDir: strings.TrimSpace(os.Getenv("ACKWRAP_ACKTIER_CONTROLLER_DIR")),
		TLSCAFile:     strings.TrimSpace(os.Getenv("ACKWRAP_ACKTIER_CENTER_TLS_CA")),
	}
}

type AckTierCenterService struct {
	client *client.ControllerClient
}

func NewAckTierCenterService(cfg AckTierCenterConfig) (*AckTierCenterService, error) {
	if cfg.URL == "" && cfg.ControllerDir == "" && cfg.TLSCAFile == "" {
		return nil, nil
	}
	if cfg.URL == "" || cfg.ControllerDir == "" {
		return nil, errors.New("Please configure ACKWRAP_ACKTIER_CENTER_URL and ACKWRAP_ACKTIER_CONTROLLER_DIR")
	}
	endpoint := acktier.Config{ServerURL: cfg.URL}
	if err := endpoint.Validate(); err != nil {
		return nil, fmt.Errorf("The management address of the centre is invalid:%w", err)
	}

	// Read the two files emitted by `acktier owner controller-init`.
	var signer struct {
		Seed []byte `json:"seed"`
	}
	if err := readControllerFile(cfg.ControllerDir, "controller-signer.json", &signer); err != nil {
		return nil, err
	}
	defer clear(signer.Seed)
	if len(signer.Seed) != ed25519.SeedSize {
		return nil, errors.New("The control-end signature file is invalid")
	}
	var trust struct {
		NetworkID string `json:"networkId"`
		PublicKey string `json:"publicKey"`
	}
	if err := readControllerFile(cfg.ControllerDir, "controller-trust.json", &trust); err != nil {
		return nil, err
	}
	privateKey := ed25519.NewKeyFromSeed(signer.Seed)
	if strings.TrimSpace(trust.NetworkID) == "" || trust.PublicKey != hex.EncodeToString(privateKey.Public().(ed25519.PublicKey)) {
		return nil, errors.New("Control-end trust file does not match signed file")
	}
	httpClient, err := newAckTierCenterHTTPClient(cfg.TLSCAFile)
	if err != nil {
		return nil, err
	}
	return &AckTierCenterService{
		client: client.NewControllerClient(endpoint.ServerURL, trust.NetworkID, privateKey, httpClient),
	}, nil
}

func readControllerFile(dir, name string, out any) error {
	const limit = 4096
	path := filepath.Join(dir, name)
	info, err := os.Stat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() > limit {
		return fmt.Errorf("Could not read control-end voucher file %s", name)
	}
	f, err := os.Open(path)
	if err != nil {
		return fmt.Errorf("Could not open control document file %s", name)
	}
	defer f.Close()
	raw, err := io.ReadAll(io.LimitReader(f, limit+1))
	defer clear(raw)
	if err != nil || len(raw) > limit || json.Unmarshal(raw, out) != nil {
		return fmt.Errorf("Controlend voucher file %s  Format Invalid", name)
	}
	return nil
}

type AckTierCenterHTTPError int

func (e AckTierCenterHTTPError) Error() string {
	return fmt.Sprintf("AckTier center HTTP %d", e)
}

type ackTierCenterTransport struct {
	*http.Transport
}

func (t ackTierCenterTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	resp, err := t.Transport.RoundTrip(req)
	if err != nil || resp.StatusCode < http.StatusMultipleChoices {
		return resp, err
	}
	defer resp.Body.Close()
	status := AckTierCenterHTTPError(resp.StatusCode)
	if strings.HasPrefix(req.URL.Path, client.ControllerPolicyPath+"/") {
		switch resp.StatusCode {
		case http.StatusBadRequest, http.StatusNotFound, http.StatusConflict, http.StatusRequestEntityTooLarge, http.StatusUnprocessableEntity:
			var result model.ErrorResponse
			if json.NewDecoder(io.LimitReader(resp.Body, 8192)).Decode(&result) == nil &&
				result.Error.Code != "" && result.Error.Message != "" {
				return nil, &AckTierCenterPolicyError{Status: status, Response: result}
			}
			return nil, status
		}
	}
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
	return nil, status
}

func newAckTierCenterHTTPClient(caFile string) (*http.Client, error) {
	tlsConfig := &tls.Config{MinVersion: tls.VersionTLS12}
	if caFile != "" {
		pem, err := os.ReadFile(caFile)
		if err != nil {
			return nil, errors.New("Could not read centre TLS CA file")
		}
		tlsConfig.RootCAs = x509.NewCertPool()
		if !tlsConfig.RootCAs.AppendCertsFromPEM(pem) {
			return nil, errors.New("Center TLS CA file without valid certificate")
		}
	}
	return &http.Client{
		Timeout: 8 * time.Second,
		Transport: ackTierCenterTransport{&http.Transport{
			TLSClientConfig: tlsConfig,
			IdleConnTimeout: 30 * time.Second,
		}},
	}, nil
}

func (s *AckTierCenterService) Nodes(ctx context.Context) ([]model.AckTierCenterNode, error) {
	nodes, err := s.client.Nodes(ctx)
	if err != nil {
		return nil, err
	}
	result := make([]model.AckTierCenterNode, 0, len(nodes))
	for _, node := range nodes {
		result = append(result, model.AckTierCenterNode{
			ID: node.ID, Name: node.Name, Hostname: node.Hostname, OS: node.OS,
			IPv4: node.IPv4, IPv6: node.IPv6, Routes: node.ApprovedRoutes,
			Online: node.Online, KeyRevoked: node.KeyRevoked, LastSeen: node.LastSeen,
		})
	}
	return result, nil
}

func (s *AckTierCenterService) JoinRequests(ctx context.Context) ([]model.AckTierCenterJoinRequest, error) {
	requests, err := s.client.OwnerJoinRequests(ctx)
	if err != nil {
		return nil, err
	}
	result := make([]model.AckTierCenterJoinRequest, 0, len(requests))
	for _, item := range requests {
		result = append(result, model.AckTierCenterJoinRequest{
			NodeKey: item.NodeKey, Hostname: item.Hostname, OS: item.OS,
			Routes: item.AdvertisedRoutes, LastSeen: item.LastSeen,
		})
	}
	return result, nil
}

func (s *AckTierCenterService) Keys(ctx context.Context) ([]model.AckTierCenterKey, error) {
	keys, err := s.client.ListPreAuthKeys(ctx)
	if err != nil {
		return nil, err
	}
	result := make([]model.AckTierCenterKey, 0, len(keys))
	for _, key := range keys {
		result = append(result, ackTierCenterKey(key))
	}
	return result, nil
}

func ackTierCenterKey(key types.PreAuthKey) model.AckTierCenterKey {
	return model.AckTierCenterKey{
		ID: key.ID, Label: key.Label, Reusable: key.Reusable, Revoked: key.Revoked,
		UsedCount: key.UsedCount, ExpiresAt: key.ExpiresAt,
	}
}

func (s *AckTierCenterService) CreateKey(ctx context.Context, label string, reusable bool, ttlHours int) (model.AckTierCenterNewKey, error) {
	key, err := s.client.CreateKey(ctx, label, reusable, ttlHours)
	if err != nil {
		return model.AckTierCenterNewKey{}, err
	}
	if key.ID == "" || key.Key == "" {
		return model.AckTierCenterNewKey{}, errors.New("center did not return the created enrollment key")
	}
	logging.Info("acktier.center.key.create", "Created an online application code")
	return model.AckTierCenterNewKey{AckTierCenterKey: ackTierCenterKey(key), Key: key.Key}, nil
}

func (s *AckTierCenterService) RevokeKey(ctx context.Context, id string) error {
	if err := s.client.RevokeKey(ctx, id); err != nil {
		return err
	}
	logging.Info("acktier.center.key.revoke", "Revocation of online application code")
	return nil
}

func (s *AckTierCenterService) Publication(ctx context.Context) (model.AckTierCenterPublication, error) {
	env, err := s.client.GetOwnerAuthorization(ctx)
	var status AckTierCenterHTTPError
	if errors.As(err, &status) && status == http.StatusNotFound {
		return model.AckTierCenterPublication{}, nil
	}
	if err != nil {
		return model.AckTierCenterPublication{}, err
	}
	var snapshot struct {
		Version   uint64    `json:"version"`
		ExpiresAt time.Time `json:"expiresAt"`
	}
	if err := json.Unmarshal(env.Payload, &snapshot); err != nil || snapshot.Version == 0 {
		return model.AckTierCenterPublication{}, errors.New("invalid authorization metadata from center")
	}
	return model.AckTierCenterPublication{
		Version: strconv.FormatUint(snapshot.Version, 10), ExpiresAt: snapshot.ExpiresAt,
	}, nil
}

func (s *AckTierCenterService) Publish(ctx context.Context, signed types.OwnerAuthorization) (string, error) {
	version, err := s.client.PublishOwnerAuthorization(ctx, signed)
	if err != nil {
		return "", err
	}
	logging.Info("acktier.center.authorization.publish", "Grouping Authorisations Issued v %d", version)
	return strconv.FormatUint(version, 10), nil
}
