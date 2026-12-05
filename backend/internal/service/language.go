package service

import (
	"errors"

	"github.com/ackwrap/ackrun/internal/i18n"
	"github.com/ackwrap/ackrun/internal/logging"
)

var ErrLanguageInvalid = errors.New("unsupported language")

func (svc *SettingsService) GetLanguage() (i18n.Language, error) {
	value, err := svc.store.GetLanguage()
	if err != nil {
		return i18n.Default, err
	}
	language := i18n.Language(value)
	if !language.Supported() {
		language = i18n.Default
	}
	return language, nil
}

func (svc *SettingsService) SetLanguage(language i18n.Language) error {
	if !language.Supported() {
		return ErrLanguageInvalid
	}
	if err := svc.store.SetLanguage(string(language)); err != nil {
		logging.Error("settings.language", "Save language setting: %v", err)
		return err
	}
	logging.Info("settings.language", "API language set to %s", language)
	return nil
}
