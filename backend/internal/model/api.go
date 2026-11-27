package model

type APIError struct {
	Code    string `json:"code"`
	Message string `json:"message"`
	Details any    `json:"details,omitempty"`
	// Diagnostic carries the original cause when Message is a localized summary.
	Diagnostic string `json:"diagnostic,omitempty"`
}

type ErrorResponse struct {
	Error APIError `json:"error"`
}

type ActionResponse struct {
	Success bool   `json:"success"`
	Message string `json:"message"`
}
