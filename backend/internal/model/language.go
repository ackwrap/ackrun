package model

import "github.com/ackwrap/ackrun/internal/i18n"

type LanguageSettings struct {
	Language           i18n.Language   `json:"language"`
	SupportedLanguages []i18n.Language `json:"supported_languages"`
}
