package i18n

type Language string

const (
	Chinese Language = "zh"
	English Language = "en"
	Default          = Chinese
)

func (language Language) Supported() bool {
	return language == Chinese || language == English
}

func SupportedLanguages() []Language {
	return []Language{Chinese, English}
}
