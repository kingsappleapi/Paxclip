// Package localization provides the CLI's English-key translation lookup.
// The language follows CLIPMAN_LANG, then LC_ALL, LC_MESSAGES and LANG, like
// the Linux desktop client. Simplified Chinese is translated; every other
// locale falls back to the English key.
package localization

import (
	"fmt"
	"os"
	"strings"
	"sync"
)

var (
	languageMu sync.RWMutex
	language   = detectLanguage()
)

func detectLanguage() string {
	if value := strings.TrimSpace(os.Getenv("CLIPMAN_LANG")); value != "" {
		return ResolveLanguage(value)
	}
	for _, name := range []string{"LC_ALL", "LC_MESSAGES", "LANG"} {
		if value := strings.TrimSpace(os.Getenv(name)); value != "" {
			return ResolveLanguage(value)
		}
	}
	return "en"
}

// ResolveLanguage maps a locale name to one of the supported language codes.
func ResolveLanguage(locale string) string {
	normalized := strings.ToLower(strings.TrimSpace(locale))
	normalized = strings.ReplaceAll(normalized, "_", "-")
	if index := strings.IndexAny(normalized, ".@"); index >= 0 {
		normalized = normalized[:index]
	}
	switch normalized {
	case "", "c", "posix":
		return "en"
	}
	if strings.HasPrefix(normalized, "zh") {
		if strings.Contains(normalized, "hant") {
			return "en"
		}
		for _, part := range strings.Split(normalized, "-")[1:] {
			if part == "tw" || part == "hk" || part == "mo" {
				return "en"
			}
		}
		return "zh-CN"
	}
	return "en"
}

// Language returns the active language code.
func Language() string {
	languageMu.RLock()
	defer languageMu.RUnlock()
	return language
}

// SetLanguage overrides the active language for the current process. Tests use
// this to exercise translated output without depending on the host locale.
func SetLanguage(locale string) {
	languageMu.Lock()
	defer languageMu.Unlock()
	language = ResolveLanguage(locale)
}

// T returns the translation for an English sentence, or the sentence itself.
func T(text string) string {
	languageMu.RLock()
	active := language
	languageMu.RUnlock()
	if translations, ok := catalog[active]; ok {
		if translated, ok := translations[text]; ok && translated != "" {
			return translated
		}
	}
	return text
}

// Format translates a printf-style template and applies its arguments.
func Format(template string, args ...any) string {
	translated := T(template)
	if len(args) == 0 {
		return translated
	}
	return fmt.Sprintf(translated, args...)
}
