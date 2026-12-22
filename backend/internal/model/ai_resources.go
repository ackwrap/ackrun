package model

// AIResourceInfo is the library index. Definitions are only loaded by explicit
// local preview. Revision changes on every edit, version on definition edits.
type AIResourceInfo struct {
	ID          string              `json:"id"`
	Revision    int64               `json:"revision"`
	Version     int64               `json:"version"`
	Kind        string              `json:"kind"`
	Name        string              `json:"name"`
	Clients     []string            `json:"clients"`
	Bindings    []AIResourceBinding `json:"bindings,omitempty"`
	HasPrevious bool                `json:"has_previous,omitempty"`
}

type AIResourceBinding struct {
	Environment string `json:"environment"`
	ProjectID   string `json:"project_id,omitempty"`
	Client      string `json:"client"`
	Version     int64  `json:"version"`
	// Digest covers just the owned entry or block. Empty means unassign on edit.
	Digest  string `json:"digest"`
	Created bool   `json:"created,omitempty"`
}

type AIResourceDefinition struct {
	Description string   `json:"description,omitempty"`
	Body        string   `json:"body,omitempty"`
	Model       string   `json:"model,omitempty"`
	Tools       []string `json:"tools,omitempty"`
	Paths       []string `json:"paths,omitempty"`
	Transport   string   `json:"transport,omitempty"`
	URL         string   `json:"url,omitempty"`
	Command     string   `json:"command,omitempty"`
	Args        []string `json:"args,omitempty"`
}

type AIResource struct {
	AIResourceInfo
	AIResourceDefinition
}
