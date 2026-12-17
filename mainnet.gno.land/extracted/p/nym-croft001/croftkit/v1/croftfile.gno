package croftkit

import (
	"errors"
	"strconv"
	"strings"
	"unicode/utf8"
)

// Croftfile limits (Blueprint §6.2).
const (
	MaxFileBytes    = 4096 // 4 KB whole file
	MaxTitleChars   = 80   // 80 Unicode characters
	MaxSlots        = 12   // max widgets per page
	MaxSlotCfgBytes = 512  // max bytes per slot config
	MaxKindBytes    = 64   // max bytes for widget kind name
)

// Spec is the parsed representation of a Croftfile.
type Spec struct {
	Title       string
	Type        string   // portfolio | project | event | community | campaign
	Tags        []string // optional discovery tags (<= MaxTags)
	Theme       string
	Icon        string // optional bare emoji preceding page title
	Avatar      string // optional preset or https:// avatar URL
	Cover       string // optional https:// cover image URL
	ButtonStyle string // filled | outline
	Accent      string // green | blue | amber | coral | purple | neutral
	LinkColor   string // optional link color (defaults to Accent)
	CardStyle    string // cards | compact
	WidgetEmojis string // off | on
	Slots        []Slot
}

// Slot represents one widget instance on a page.
type Slot struct {
	Kind string
	Cfg  string
}

// Parse validates and parses a line-based Croftfile into a Spec.
// Grammar:
//
//	# comments start with '#'
//	title: Alice — Go dev, Lagos
//	theme: ember
//	widget: bio | Building tiny things on gno.land.
//	widget: feed
func Parse(src string) (Spec, error) {
	if len(src) > MaxFileBytes {
		return Spec{}, errors.New("croftfile exceeds max size of " + strconv.Itoa(MaxFileBytes) + " bytes")
	}
	// Normalize CRLF -> LF before control-char check so Windows pastes work cleanly.
	normalized := strings.ReplaceAll(src, "\r\n", "\n")
	if err := CheckPrintableMultiline(normalized); err != nil {
		return Spec{}, errors.New("croftfile: " + err.Error())
	}

	var spec Spec
	seenTitle := false
	seenType := false
	seenTags := false
	seenTheme := false
	seenIcon := false
	seenAvatar := false
	seenCover := false
	seenButtons := false
	seenAccent := false
	seenLinkColor := false
	seenCards := false
	seenEmojis := false

	lines := strings.Split(normalized, "\n")
	for idx, rawLine := range lines {
		lineNum := idx + 1
		line := strings.TrimSpace(rawLine)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}

		colon := strings.IndexByte(line, ':')
		if colon <= 0 {
			return Spec{}, lineErr(lineNum, "expected 'key: value'")
		}
		key := strings.TrimSpace(line[:colon])
		val := strings.TrimSpace(line[colon+1:])

		switch key {
		case "title":
			if seenTitle {
				return Spec{}, lineErr(lineNum, "duplicate 'title' key")
			}
			seenTitle = true
			if val == "" {
				return Spec{}, lineErr(lineNum, "title cannot be empty")
			}
			if err := CheckPrintableSingleLine(val); err != nil {
				return Spec{}, lineErr(lineNum, "invalid title: "+err.Error())
			}
			if utf8.RuneCountInString(val) > MaxTitleChars {
				return Spec{}, lineErr(lineNum, "title exceeds max length of "+strconv.Itoa(MaxTitleChars)+" characters")
			}
			spec.Title = val

		case "type":
			if seenType {
				return Spec{}, lineErr(lineNum, "duplicate 'type' key")
			}
			seenType = true
			t := NormalizePageType(val)
			if !IsValidPageType(t) {
				return Spec{}, lineErr(lineNum, "unknown type '"+val+"' (allowed: portfolio, project, event, community, campaign)")
			}
			spec.Type = t

		case "tags":
			if seenTags {
				return Spec{}, lineErr(lineNum, "duplicate 'tags' key")
			}
			seenTags = true
			tags, err := ParseTags(val)
			if err != nil {
				return Spec{}, lineErr(lineNum, err.Error())
			}
			spec.Tags = tags

		case "theme":
			if seenTheme {
				return Spec{}, lineErr(lineNum, "duplicate 'theme' key")
			}
			seenTheme = true
			if !IsValidTheme(val) {
				return Spec{}, lineErr(lineNum, "unknown theme '"+val+"' (allowed: ember, oak, moss)")
			}
			spec.Theme = val

		case "icon":
			if seenIcon {
				return Spec{}, lineErr(lineNum, "duplicate 'icon' key")
			}
			seenIcon = true
			if err := CheckPrintableSingleLine(val); err != nil {
				return Spec{}, lineErr(lineNum, "invalid icon: "+err.Error())
			}
			if len(val) > 16 {
				return Spec{}, lineErr(lineNum, "icon exceeds max length of 16 bytes")
			}
			spec.Icon = val

		case "avatar":
			if seenAvatar {
				return Spec{}, lineErr(lineNum, "duplicate 'avatar' key")
			}
			seenAvatar = true
			av, err := ResolveAvatarURL(val)
			if err != nil {
				return Spec{}, lineErr(lineNum, err.Error())
			}
			spec.Avatar = av

		case "cover":
			if seenCover {
				return Spec{}, lineErr(lineNum, "duplicate 'cover' key")
			}
			seenCover = true
			cv, err := ValidateCoverURL(val)
			if err != nil {
				return Spec{}, lineErr(lineNum, err.Error())
			}
			spec.Cover = cv

		case "buttons":
			if seenButtons {
				return Spec{}, lineErr(lineNum, "duplicate 'buttons' key")
			}
			seenButtons = true
			bs := strings.ToLower(val)
			if !IsValidButtonStyle(bs) {
				return Spec{}, lineErr(lineNum, "unknown buttons style '"+val+"' (allowed: filled, outline)")
			}
			spec.ButtonStyle = bs

		case "accent":
			if seenAccent {
				return Spec{}, lineErr(lineNum, "duplicate 'accent' key")
			}
			seenAccent = true
			ac := strings.ToLower(val)
			if !IsValidAccent(ac) {
				return Spec{}, lineErr(lineNum, "unknown accent color '"+val+"' (allowed: green, blue, amber, coral, purple, neutral)")
			}
			spec.Accent = ac

		case "link-color":
			if seenLinkColor {
				return Spec{}, lineErr(lineNum, "duplicate 'link-color' key")
			}
			seenLinkColor = true
			lc := strings.ToLower(val)
			if !IsValidAccent(lc) {
				return Spec{}, lineErr(lineNum, "unknown link-color '"+val+"' (allowed: green, blue, amber, coral, purple, neutral)")
			}
			spec.LinkColor = lc

		case "cards":
			if seenCards {
				return Spec{}, lineErr(lineNum, "duplicate 'cards' key")
			}
			seenCards = true
			cs := strings.ToLower(val)
			if !IsValidCardStyle(cs) {
				return Spec{}, lineErr(lineNum, "unknown cards style '"+val+"' (allowed: cards, compact)")
			}
			spec.CardStyle = cs

		case "emojis":
			if seenEmojis {
				return Spec{}, lineErr(lineNum, "duplicate 'emojis' key")
			}
			seenEmojis = true
			em := strings.ToLower(val)
			if !IsValidWidgetEmojis(em) {
				return Spec{}, lineErr(lineNum, "unknown emojis setting '"+val+"' (allowed: off, on)")
			}
			spec.WidgetEmojis = em

		case "widget":
			if len(spec.Slots) >= MaxSlots {
				return Spec{}, lineErr(lineNum, "too many widgets (max "+strconv.Itoa(MaxSlots)+")")
			}
			slot, err := parseWidgetValue(val)
			if err != nil {
				return Spec{}, lineErr(lineNum, err.Error())
			}
			spec.Slots = append(spec.Slots, slot)

		default:
			return Spec{}, lineErr(lineNum, "unknown key '"+key+"' (allowed: title, type, tags, theme, icon, avatar, cover, buttons, accent, link-color, cards, emojis, widget)")
		}
	}

	if spec.Type == "" {
		spec.Type = DefaultPageType
	}
	if spec.Theme == "" {
		spec.Theme = DefaultTheme
	}
	if spec.ButtonStyle == "" {
		spec.ButtonStyle = DefaultButtonStyle
	}
	if spec.Accent == "" {
		spec.Accent = DefaultAccent
	}
	if spec.LinkColor == "" {
		spec.LinkColor = spec.Accent
	}
	if spec.CardStyle == "" {
		spec.CardStyle = DefaultCardStyle
	}
	if spec.WidgetEmojis == "" {
		spec.WidgetEmojis = DefaultWidgetEmojis
	}
	return spec, nil
}

// Format emits the canonical Croftfile representation of s.
// For any valid Spec, Parse(Format(s)) round-trips back to an equal Spec.
func Format(s Spec) string {
	var b strings.Builder
	if s.Title != "" {
		b.WriteString("title: ")
		b.WriteString(s.Title)
		b.WriteByte('\n')
	}
	if s.Type != "" && s.Type != DefaultPageType {
		b.WriteString("type: ")
		b.WriteString(s.Type)
		b.WriteByte('\n')
	}
	if len(s.Tags) > 0 {
		b.WriteString("tags: ")
		b.WriteString(strings.Join(s.Tags, ", "))
		b.WriteByte('\n')
	}
	theme := s.Theme
	if theme == "" {
		theme = DefaultTheme
	}
	b.WriteString("theme: ")
	b.WriteString(theme)
	b.WriteByte('\n')
	if s.Icon != "" {
		b.WriteString("icon: ")
		b.WriteString(s.Icon)
		b.WriteByte('\n')
	}
	if s.Avatar != "" {
		b.WriteString("avatar: ")
		b.WriteString(s.Avatar)
		b.WriteByte('\n')
	}
	if s.Cover != "" {
		b.WriteString("cover: ")
		b.WriteString(s.Cover)
		b.WriteByte('\n')
	}
	if s.ButtonStyle != "" && s.ButtonStyle != DefaultButtonStyle {
		b.WriteString("buttons: ")
		b.WriteString(s.ButtonStyle)
		b.WriteByte('\n')
	}
	if s.Accent != "" && s.Accent != DefaultAccent {
		b.WriteString("accent: ")
		b.WriteString(s.Accent)
		b.WriteByte('\n')
	}
	effAccent := s.Accent
	if effAccent == "" {
		effAccent = DefaultAccent
	}
	if s.LinkColor != "" && s.LinkColor != effAccent {
		b.WriteString("link-color: ")
		b.WriteString(s.LinkColor)
		b.WriteByte('\n')
	}
	if s.CardStyle != "" && s.CardStyle != DefaultCardStyle {
		b.WriteString("cards: ")
		b.WriteString(s.CardStyle)
		b.WriteByte('\n')
	}
	if s.WidgetEmojis != "" && s.WidgetEmojis != DefaultWidgetEmojis {
		b.WriteString("emojis: ")
		b.WriteString(s.WidgetEmojis)
		b.WriteByte('\n')
	}
	for _, slot := range s.Slots {
		b.WriteString("widget: ")
		b.WriteString(slot.Kind)
		if slot.Cfg != "" {
			b.WriteString(" | ")
			b.WriteString(slot.Cfg)
		}
		b.WriteByte('\n')
	}
	return b.String()
}

// IsValidKindName reports whether kind is a syntactically valid widget kind
// identifier (lowercase ASCII letters, digits, '.', '-', '_').
func IsValidKindName(kind string) bool {
	if kind == "" || len(kind) > MaxKindBytes {
		return false
	}
	for i := 0; i < len(kind); i++ {
		c := kind[i]
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		isPunct := c == '.' || c == '-' || c == '_'
		if !isLower && !isDigit && !isPunct {
			return false
		}
	}
	if kind[0] == '.' || kind[len(kind)-1] == '.' {
		return false
	}
	return true
}

func parseWidgetValue(val string) (Slot, error) {
	if val == "" {
		return Slot{}, errors.New("widget kind is required")
	}
	var kind, cfg string
	if pipe := strings.IndexByte(val, '|'); pipe >= 0 {
		kind = strings.TrimSpace(val[:pipe])
		cfg = strings.TrimSpace(val[pipe+1:])
	} else {
		kind = strings.TrimSpace(val)
	}
	if !IsValidKindName(kind) {
		return Slot{}, errors.New("invalid widget kind '" + kind + "'")
	}
	if len(cfg) > MaxSlotCfgBytes {
		return Slot{}, errors.New("widget config exceeds max size of " + strconv.Itoa(MaxSlotCfgBytes) + " bytes")
	}
	return Slot{Kind: kind, Cfg: cfg}, nil
}

func lineErr(line int, msg string) error {
	return errors.New("line " + strconv.Itoa(line) + ": " + msg)
}
