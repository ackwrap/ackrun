package service

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strings"

	"github.com/ackwrap/ackrun/internal/paths"
)

const (
	singboxRuntimeAPIHost = "127.0.0.1"
	singboxRuntimeAPIPort = 9097
	coreAPITokenBytes     = 32
)

func LoadOrCreateCoreAPIToken(runtimePaths *paths.Paths) (string, error) {
	path := runtimePaths.CoreAPITokenPath()
	if token, err := readCoreAPIToken(path); err == nil {
		if chmodErr := os.Chmod(path, 0o600); chmodErr != nil {
			return "", fmt.Errorf("protect core API token: %w", chmodErr)
		}
		return token, nil
	} else if !os.IsNotExist(err) {
		return "", err
	}

	random := make([]byte, coreAPITokenBytes)
	if _, err := rand.Read(random); err != nil {
		return "", fmt.Errorf("generate core API token: %w", err)
	}
	token := hex.EncodeToString(random)
	file, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if os.IsExist(err) {
		return readCoreAPIToken(path)
	}
	if err != nil {
		return "", fmt.Errorf("create core API token: %w", err)
	}
	written := false
	defer func() {
		_ = file.Close()
		if !written {
			_ = os.Remove(path)
		}
	}()
	if _, err := file.WriteString(token + "\n"); err != nil {
		return "", fmt.Errorf("write core API token: %w", err)
	}
	if err := file.Sync(); err != nil {
		return "", fmt.Errorf("sync core API token: %w", err)
	}
	if err := file.Close(); err != nil {
		return "", fmt.Errorf("close core API token: %w", err)
	}
	written = true
	return token, nil
}

func readCoreAPIToken(path string) (string, error) {
	content, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	token := strings.TrimSpace(string(content))
	decoded, decodeErr := hex.DecodeString(token)
	if decodeErr != nil || len(decoded) != coreAPITokenBytes {
		return "", errors.New("core API token file is invalid")
	}
	return token, nil
}

func singboxRuntimeAPIServiceConfig(secret string) map[string]interface{} {
	return map[string]interface{}{
		"type":        "api",
		"tag":         "ackwrap-runtime-api",
		"listen":      singboxRuntimeAPIHost,
		"listen_port": singboxRuntimeAPIPort,
		"secret":      secret,
	}
}

// Install only the managed service. Regenerating a file to add this listener
// would replace the applied routing policy with whatever is in the editor.
func configureCoreRuntimeAPI(data []byte, secret string) ([]byte, error) {
	if secret == "" {
		return data, nil
	}
	var config map[string]json.RawMessage
	if err := json.Unmarshal(data, &config); err != nil || config == nil {
		return nil, errors.New("The core configuration must be a JSON object")
	}
	var services []json.RawMessage
	if raw := config["services"]; len(raw) > 0 {
		if err := json.Unmarshal(raw, &services); err != nil {
			return nil, errors.New("Invalid API service configuration for core running time")
		}
	}
	var retained []json.RawMessage
	for _, service := range services {
		var options struct {
			Type   string `json:"type"`
			Tag    string `json:"tag"`
			Listen string `json:"listen"`
			Port   int    `json:"listen_port"`
			Secret string `json:"secret"`
		}
		if err := json.Unmarshal(service, &options); err != nil {
			return nil, errors.New("Invalid API service configuration for core running time")
		}
		if options.Type == "api" && (options.Tag == "ackwrap-runtime-api" ||
			(options.Listen == singboxRuntimeAPIHost && options.Port == singboxRuntimeAPIPort)) {
			if options.Listen == singboxRuntimeAPIHost && options.Port == singboxRuntimeAPIPort && options.Secret == secret {
				return data, nil
			}
			continue
		}
		retained = append(retained, service)
	}
	managed, err := json.Marshal(singboxRuntimeAPIServiceConfig(secret))
	if err != nil {
		return nil, err
	}
	config["services"], err = json.Marshal(append(retained, managed))
	if err != nil {
		return nil, err
	}
	return json.Marshal(config)
}
