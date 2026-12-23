package model

// AIContextParts holds estimates for visible request content, never its text.
// Provider measurements and the window of the final selected model are separate.
type AIContextParts struct {
	Images       int  `json:"images,omitempty"`
	Unattributed int  `json:"unattributed,omitempty"`
	System       int  `json:"system"`
	Tools        int  `json:"tools"`
	History      int  `json:"history"`
	ToolOutput   int  `json:"tool_output"`
	Prompt       int  `json:"prompt"`
	Partial      bool `json:"partial,omitempty"`
}

type AIRequestContext struct {
	CompactRequest bool            `json:"compact_request,omitempty"`
	WithTools      bool            `json:"with_tools,omitempty"`
	Window         int             `json:"window,omitempty"`
	Parts          *AIContextParts `json:"parts,omitempty"`
	InputKnown     bool            `json:"input_known,omitempty"`
	OutputKnown    bool            `json:"output_known,omitempty"`
	ReadKnown      bool            `json:"cache_read_known,omitempty"`
	WriteKnown     bool            `json:"cache_write_known,omitempty"`
	HasCompaction  bool            `json:"has_compaction,omitempty"`
	Compacted      bool            `json:"compacted,omitempty"`
}

// Sample counts distinguish a measured zero from missing or partial usage.
type AISessionStats struct {
	CacheBase       int64   `json:"cache_base"`
	Hits            int64   `json:"cache_hits"`
	CompactRequests int64   `json:"compact_requests"`
	Requests        int64   `json:"requests"`
	Failed          int64   `json:"failed"`
	Input           int64   `json:"input_tokens"`
	Output          int64   `json:"output_tokens"`
	CacheRead       int64   `json:"cache_read_tokens"`
	CacheWrite      int64   `json:"cache_write_tokens"`
	InputSamples    int64   `json:"input_samples"`
	OutputSamples   int64   `json:"output_samples"`
	ReadSamples     int64   `json:"cache_read_samples"`
	WriteSamples    int64   `json:"cache_write_samples"`
	Priced          int64   `json:"priced"`
	Cost            float64 `json:"cost"`
	Compactions     int64   `json:"compactions"`
}

type AIContextPoint struct {
	Time           int64  `json:"time"`
	RowID          int64  `json:"row_id"`
	Input          *int64 `json:"input,omitempty"`
	Window         int    `json:"window,omitempty"`
	Compacted      bool   `json:"compacted,omitempty"`
	CompactRequest bool   `json:"compact_request,omitempty"`
	Inferred       bool   `json:"inferred,omitempty"`
}

type AISession struct {
	Points []AIContextPoint `json:"points,omitempty"`
	AISessionStats
	First     int64     `json:"first"`
	Latest    AIRequest `json:"latest"`
	CanResume bool      `json:"can_resume,omitempty"`
}

type AISessionPage struct {
	Summary    AISessionStats `json:"summary"`
	Unassigned int64          `json:"unassigned"`
	Total      int64          `json:"total"`
	SnapshotID int64          `json:"snapshot_id"`
	Items      []AISession    `json:"items"`
}
