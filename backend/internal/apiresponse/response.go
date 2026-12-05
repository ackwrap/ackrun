package apiresponse

import (
	"net/http"
	"strings"
	"unicode"

	"github.com/gin-gonic/gin"

	"github.com/ackwrap/ackrun/internal/i18n"
	"github.com/ackwrap/ackrun/internal/model"
)

const languageResolverKey = "ackwrap.api_language"

type translation struct {
	zh string
	en string
}

func (text translation) in(language i18n.Language) string {
	if language == i18n.English {
		return text.en
	}
	return text.zh
}

// UseLanguage resolves the saved preference only when a response contains translatable text.
func UseLanguage(resolve func() (i18n.Language, error)) gin.HandlerFunc {
	return func(c *gin.Context) {
		c.Set(languageResolverKey, resolve)
		c.Next()
	}
}

func JSON(c *gin.Context, status int, payload any) {
	switch value := payload.(type) {
	case model.ErrorResponse:
		if language, enabled := responseLanguage(c); enabled || value.Error.Message == "" {
			value.Error = localizeError(language, status, value.Error)
		}
		c.JSON(status, value)
	case model.ActionResponse:
		value.Message = Message(c, value.Message)
		c.JSON(status, value)
	case *model.ActionResponse:
		if value == nil {
			c.JSON(status, value)
			return
		}
		// Services can retain or reuse their response values.
		response := *value
		response.Message = Message(c, response.Message)
		c.JSON(status, response)
	default:
		c.JSON(status, payload)
	}
}

func AbortJSON(c *gin.Context, status int, payload model.ErrorResponse) {
	c.Abort()
	JSON(c, status, payload)
}

func responseLanguage(c *gin.Context) (i18n.Language, bool) {
	resolver, _ := c.Get(languageResolverKey)
	if language, resolved := resolver.(i18n.Language); resolved {
		return language, true
	}
	resolve, ok := resolver.(func() (i18n.Language, error))
	if !ok {
		return i18n.Default, false
	}
	language, err := resolve()
	if err != nil {
		language = i18n.Default
	}
	c.Set(languageResolverKey, language)
	c.Header("Content-Language", string(language))
	return language, true
}

// Message translates known backend-authored text in action and status payloads.
func Message(c *gin.Context, message string) string {
	text, found := messages[message]
	if found {
		language, enabled := responseLanguage(c)
		if enabled {
			return text.in(language)
		}
	}
	const backupPrefix = "config backed up: "
	if fileName, ok := strings.CutPrefix(message, backupPrefix); ok {
		language, enabled := responseLanguage(c)
		if enabled {
			return messages["config backed up"].in(language) + ": " + fileName
		}
	}
	return message
}

func localizeError(language i18n.Language, status int, apiError model.APIError) model.APIError {
	if text, found := errorMessages[apiError.Message]; found {
		apiError.Message = text.in(language)
		return apiError
	}
	// Existing Chinese validation messages already contain more precise guidance.
	if language == i18n.Chinese && strings.ContainsFunc(apiError.Message, func(r rune) bool {
		return unicode.Is(unicode.Han, r)
	}) {
		return apiError
	}
	text, found := errorSummaries[apiError.Code]
	if !found {
		text = translation{"请求失败", "Request failed"}
		if status >= http.StatusInternalServerError {
			text = translation{"服务处理失败", "The service could not complete the request"}
		}
	}
	message := text.in(language)
	if apiError.Message != message && apiError.Diagnostic == "" {
		apiError.Diagnostic = apiError.Message
	}
	apiError.Message = message
	return apiError
}
