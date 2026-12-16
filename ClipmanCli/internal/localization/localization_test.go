package localization

import "testing"

func TestResolveLanguage(t *testing.T) {
	cases := map[string]string{
		"zh_CN.UTF-8": "zh-CN",
		"zh-CN":       "zh-CN",
		"zh_SG":       "zh-CN",
		"zh":          "zh-CN",
		"zh_TW.UTF-8": "en",
		"zh-Hant":     "en",
		"zh_HK":       "en",
		"en_US.UTF-8": "en",
		"C":           "en",
		"POSIX":       "en",
		"":            "en",
	}
	for input, want := range cases {
		if got := ResolveLanguage(input); got != want {
			t.Errorf("ResolveLanguage(%q) = %q, want %q", input, got, want)
		}
	}
}

func TestTranslationAndFormat(t *testing.T) {
	SetLanguage("en")
	defer SetLanguage("en")
	if got := T("Deleted %s."); got != "Deleted %s." {
		t.Fatalf("English lookup changed the key: %q", got)
	}
	SetLanguage("zh-CN")
	if got := T("Deleted %s."); got != "已删除 %s。" {
		t.Fatalf("Chinese lookup = %q", got)
	}
	if got := T("key that is not in the catalog"); got != "key that is not in the catalog" {
		t.Fatalf("missing key should fall back to English: %q", got)
	}
	if got := Format("Deleted %s.", "clip-1"); got != "已删除 clip-1。" {
		t.Fatalf("Format = %q", got)
	}
}
