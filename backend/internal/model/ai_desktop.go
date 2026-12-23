package model

type AIAlertSettings struct {
	Budget   bool `json:"budget"`
	Quota    bool `json:"quota"`
	Failures int  `json:"failures"`
	System   bool `json:"system"`
}

type AIAlert struct {
	ID   string `json:"id"`
	Kind string `json:"kind"`
	At   int64  `json:"at"`
}

type AIBudget struct {
	Day          float64 `json:"day"`
	Month        float64 `json:"month"`
	DayPriced    int     `json:"day_priced"`
	MonthPriced  int     `json:"month_priced"`
	DayUnknown   int     `json:"day_unknown"`
	MonthUnknown int     `json:"month_unknown"`
	Incomplete   bool    `json:"incomplete"`
}

type AIBackupRequest struct {
	Parts    []string          `json:"parts,omitempty"`
	Action   string            `json:"action"`
	Password string            `json:"password"`
	Private  bool              `json:"private"`
	Archive  []byte            `json:"archive"`
	Choices  map[string]string `json:"choices"`
	Plan     string            `json:"plan"`
}
type AIBackupItem struct {
	Differences []string `json:"differences,omitempty"`
	CopyName    string   `json:"copy_name,omitempty"`
	Key         string   `json:"key"`
	Kind        string   `json:"kind"`
	Name        string   `json:"name"`
	State       string   `json:"state"`
	Choice      string   `json:"choice"`
	Pending     bool     `json:"pending,omitempty"`
	CanCopy     bool     `json:"can_copy,omitempty"`
}
type AIBackupResult struct {
	Counts   map[string]int      `json:"counts,omitempty"`
	Requires map[string][]string `json:"requires,omitempty"`
	Archive  []byte              `json:"archive,omitempty"`
	Items    []AIBackupItem      `json:"items,omitempty"`
	Plan     string              `json:"plan,omitempty"`
	Changes  int                 `json:"changes"`
	Private  bool                `json:"private"`
}
