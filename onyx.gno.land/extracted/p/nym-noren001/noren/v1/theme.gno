package noren

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Theme is one of the five noren curtains a page can hang.
type Theme struct {
	Key     string // stable identifier stored on chain
	Name    string // shown to people
	Kanji   string
	Light   string // background wash
	Wave    string // seigaiha waves
	Accent  string // buttons and highlights
	Curtain string // the curtain fabric
}

var themes = []Theme{
	{Key: "sakura", Name: "Sakura", Kanji: "桜", Light: "#ffe1e8", Wave: "#ffd0db", Accent: "#e46a7f", Curtain: "#25305f"},
	{Key: "sora", Name: "Sora", Kanji: "空", Light: "#dfedf8", Wave: "#cde2f3", Accent: "#4a6fa8", Curtain: "#2b4f86"},
	{Key: "matcha", Name: "Matcha", Kanji: "抹茶", Light: "#e5efd9", Wave: "#d6e6c4", Accent: "#5f8a4a", Curtain: "#35552a"},
	{Key: "yuzu", Name: "Yuzu", Kanji: "柚子", Light: "#fff2c8", Wave: "#ffe7a1", Accent: "#c9962a", Curtain: "#7a5410"},
	{Key: "fuji", Name: "Fuji", Kanji: "藤", Light: "#ece4ff", Wave: "#ddd0fb", Accent: "#7a5bc4", Curtain: "#4b2f8a"},
}

// DefaultTheme is used when a page has not chosen a curtain.
const DefaultTheme = "sakura"

// Themes returns the five curtains in display order.
func Themes() []Theme {
	out := make([]Theme, len(themes))
	copy(out, themes)
	return out
}

// ThemeByKey returns the curtain with the given key.
func ThemeByKey(key string) (Theme, error) {
	for _, t := range themes {
		if t.Key == key {
			return t, nil
		}
	}
	return Theme{}, ErrUnknownTheme
}

// themeOrDefault never fails, so a page always renders.
func themeOrDefault(key string) Theme {
	if t, err := ThemeByKey(key); err == nil {
		return t
	}
	t, _ := ThemeByKey(DefaultTheme)
	return t
}

// Unit is what fans buy a page owner: one matcha, one onigiri, and so on.
type Unit struct {
	Key   string
	Name  string
	Emoji string
}

var units = []Unit{
	{Key: "matcha", Name: "matcha", Emoji: "🍵"},
	{Key: "onigiri", Name: "onigiri", Emoji: "🍙"},
	{Key: "dango", Name: "dango", Emoji: "🍡"},
	{Key: "ramen", Name: "ramen", Emoji: "🍜"},
	{Key: "coffee", Name: "coffee", Emoji: "☕"},
}

// DefaultUnit is used when a page has not chosen a unit.
const DefaultUnit = "matcha"

// Units returns the tip units in display order.
func Units() []Unit {
	out := make([]Unit, len(units))
	copy(out, units)
	return out
}

// UnitByKey returns the unit with the given key.
func UnitByKey(key string) (Unit, error) {
	for _, u := range units {
		if u.Key == key {
			return u, nil
		}
	}
	return Unit{}, ErrUnknownUnit
}

func unitOrDefault(key string) Unit {
	if u, err := UnitByKey(key); err == nil {
		return u
	}
	u, _ := UnitByKey(DefaultUnit)
	return u
}

// BannerSVG draws the page header: a seigaiha wash, a wooden rod and a
// five-panel noren with a white crest. The crest shows the first letter of
// initial, so every page has its own mark without any upload.
func BannerSVG(themeKey, initial string) string {
	t := themeOrDefault(themeKey)
	letter := "暖"
	if r := []rune(strings.TrimSpace(initial)); len(r) > 0 {
		letter = xmlEscape(strings.ToUpper(string(r[0])))
	}
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 200" width="640" height="200">`)
	b.WriteString(`<defs><pattern id="w" width="40" height="20" patternUnits="userSpaceOnUse">`)
	b.WriteString(`<path d="M0 20a20 20 0 0 1 40 0M-20 20a20 20 0 0 1 40 0M20 20a20 20 0 0 1 40 0" fill="none" stroke="` + t.Wave + `" stroke-width="3"/>`)
	b.WriteString(`<path d="M8 20a12 12 0 0 1 24 0" fill="none" stroke="` + t.Wave + `" stroke-width="3"/></pattern></defs>`)
	b.WriteString(`<rect width="640" height="200" rx="28" fill="` + t.Light + `"/>`)
	b.WriteString(`<rect width="640" height="200" rx="28" fill="url(#w)"/>`)
	b.WriteString(`<rect x="70" y="38" width="500" height="12" rx="6" fill="#8a6238"/>`)
	for i := 0; i < 5; i++ {
		x := 84 + i*96
		b.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="50" width="88" height="104" rx="10" fill="` + t.Curtain + `"/>`)
	}
	b.WriteString(`<circle cx="320" cy="102" r="30" fill="none" stroke="#ffffff" stroke-width="4"/>`)
	b.WriteString(`<text x="320" y="114" text-anchor="middle" font-family="sans-serif" font-size="34" font-weight="700" fill="#ffffff">` + letter + `</text>`)
	b.WriteString(`</svg>`)
	return b.String()
}

// BannerDataURI returns BannerSVG as an image URI gnoweb displays.
func BannerDataURI(themeKey, initial string) string {
	return svgDataURI(BannerSVG(themeKey, initial))
}

func base64Encode(s string) string {
	return base64.StdEncoding.EncodeToString([]byte(s))
}

func xmlEscape(s string) string {
	return strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&apos;").Replace(s)
}
