package handler

import (
	"errors"
	"net/http"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/apiresponse"
	"github.com/ackwrap/ackrun/internal/i18n"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

func (h *SettingsHandler) GetLanguage(c *gin.Context) {
	language, err := h.svc.GetLanguage()
	if err != nil {
		logging.Error("settings.language", "Read language setting: %v", err)
		writeLanguageError(c, http.StatusInternalServerError, "LANGUAGE_SETTINGS_READ_FAILED")
		return
	}
	writeLanguageSettings(c, language)
}

func (h *SettingsHandler) SetLanguage(c *gin.Context) {
	var request struct {
		Language i18n.Language `json:"language"`
	}
	if err := c.ShouldBindJSON(&request); err != nil {
		writeLanguageError(c, http.StatusBadRequest, "INVALID_REQUEST")
		return
	}
	if err := h.svc.SetLanguage(request.Language); err != nil {
		if errors.Is(err, service.ErrLanguageInvalid) {
			writeLanguageError(c, http.StatusBadRequest, "LANGUAGE_INVALID")
			return
		}
		writeLanguageError(c, http.StatusInternalServerError, "LANGUAGE_SETTINGS_SAVE_FAILED")
		return
	}
	writeLanguageSettings(c, request.Language)
}

func writeLanguageSettings(c *gin.Context, language i18n.Language) {
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, model.LanguageSettings{
		Language:           language,
		SupportedLanguages: i18n.SupportedLanguages(),
	})
}

func writeLanguageError(c *gin.Context, status int, code string) {
	apiresponse.JSON(c, status, model.ErrorResponse{Error: model.APIError{Code: code}})
}
