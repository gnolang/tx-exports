package croft

import (
	"errors"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
)

const (
	MaxCustomWidgetTitleChars = 60
	MaxCustomWidgetSlugLen    = 24
	MinCustomWidgetSlugLen    = 3
	MaxCustomWidgetsPerOwner  = 25
)

// customWidgetOwners maps "community.<slug>" -> creator address string.
var customWidgetOwners avl.Tree

// noCodeWidget implements croftkit.Widget for user-authored no-code widgets
// published directly from Croft Studio via PublishCustomWidget (1-tx Adena).
type noCodeWidget struct {
	kind          string
	owner         address
	title         string
	description   string
	layout        string // "card" | "list" | "stats" | "callout"
	defaultCfg    string
	allowMultiple bool
}

func (w *noCodeWidget) Kind() string     { return w.kind }
func (w *noCodeWidget) Describe() string { return w.description }

func (w *noCodeWidget) ValidateCfg(cfg string) error {
	c := strings.TrimSpace(cfg)
	if c == "" {
		return nil // empty cfg falls back to defaultCfg
	}
	if len(c) > croftkit.MaxSlotCfgBytes {
		return errors.New("widget config exceeds 512 bytes")
	}
	if err := croftkit.CheckPrintableSingleLine(c); err != nil {
		return err
	}
	_, _, _, _, ctaURL, err := parseNoCodeCfg(c)
	if err != nil {
		return err
	}
	if ctaURL != "" {
		if _, err := croftkit.ValidateHTTPSURL(ctaURL); err != nil {
			return err
		}
	}
	return nil
}

// renderNoCodeElement writes a single gnoweb-supported Markdown element inside a
// community widget. Supported prefixes:
//   [h] Text   -> #### Text (section header)
//   [p] Text   -> plain paragraph block
//   [x] Text   -> - [x] Text (static GFM checked item)
//   [ ] Text   -> - [ ] Text (static GFM unchecked item)
//   [q] Text   -> > Text (blockquote note)
//   [c] Text   -> `Text` (inline code snippet)
//   [hr]       -> --- (horizontal divider)
//   Label | V  -> - **Label:** V (key-value pair)
//   plain text -> - plain text (bullet)
func renderNoCodeElement(b *strings.Builder, raw string, prefix string) {
	t := strings.TrimSpace(raw)
	if t == "" {
		return
	}
	lower := strings.ToLower(t)
	if lower == "[hr]" || lower == "---" {
		b.WriteString(prefix + "---\n")
		return
	}
	if lower == "[h]" || strings.HasPrefix(lower, "[h] ") {
		txt := strings.TrimSpace(t[3:])
		if txt != "" {
			b.WriteString(prefix + "#### " + croftkit.SanitizeInline(txt) + "\n")
		}
		return
	}
	if lower == "[p]" || strings.HasPrefix(lower, "[p] ") {
		txt := strings.TrimSpace(t[3:])
		if txt != "" {
			b.WriteString(prefix + croftkit.SanitizeInline(txt) + "\n")
		}
		return
	}
	if lower == "[q]" || strings.HasPrefix(lower, "[q] ") {
		txt := strings.TrimSpace(t[3:])
		if txt != "" {
			b.WriteString(prefix + "> " + croftkit.SanitizeInline(txt) + "\n")
		}
		return
	}
	if lower == "[c]" || strings.HasPrefix(lower, "[c] ") {
		txt := strings.ReplaceAll(strings.TrimSpace(t[3:]), "`", "'")
		if txt != "" {
			b.WriteString(prefix + "`" + croftkit.SanitizeInline(txt) + "`\n")
		}
		return
	}
	if lower == "[x]" || strings.HasPrefix(lower, "[x] ") {
		txt := strings.TrimSpace(t[3:])
		if txt != "" {
			b.WriteString(prefix + "- [x] " + croftkit.SanitizeInline(txt) + "\n")
		}
		return
	}
	if lower == "[ ]" || strings.HasPrefix(lower, "[ ] ") {
		txt := strings.TrimSpace(t[3:])
		if txt != "" {
			b.WriteString(prefix + "- [ ] " + croftkit.SanitizeInline(txt) + "\n")
		}
		return
	}
	parts := strings.SplitN(t, "|", 2)
	if len(parts) == 2 && strings.TrimSpace(parts[0]) != "" {
		b.WriteString(prefix + "- **" + croftkit.SanitizeInline(strings.TrimSpace(parts[0])) + ":** " + croftkit.SanitizeInline(strings.TrimSpace(parts[1])) + "\n")
		return
	}
	b.WriteString(prefix + "- " + croftkit.SanitizeInline(t) + "\n")
}

func isRichNoCodeElement(raw string) bool {
	lower := strings.ToLower(strings.TrimSpace(raw))
	return lower == "[hr]" || lower == "---" ||
		lower == "[h]" || strings.HasPrefix(lower, "[h] ") ||
		lower == "[p]" || strings.HasPrefix(lower, "[p] ") ||
		lower == "[q]" || strings.HasPrefix(lower, "[q] ") ||
		lower == "[c]" || strings.HasPrefix(lower, "[c] ") ||
		lower == "[x]" || strings.HasPrefix(lower, "[x] ") ||
		lower == "[ ]" || strings.HasPrefix(lower, "[ ] ")
}

func (w *noCodeWidget) Render(ctx croftkit.RenderCtx) string {
	raw := strings.TrimSpace(ctx.Cfg)
	if raw == "" {
		raw = w.defaultCfg
	}
	headline, subtitle, items, ctaLabel, ctaURL, err := parseNoCodeCfg(raw)
	if err != nil {
		headline = w.title
	}
	if headline == "" {
		headline = w.title
	}

	var b strings.Builder
	switch w.layout {
	case "callout":
		calloutTag := "INFO"
		displayHeadline := headline
		lowerHL := strings.ToLower(strings.TrimSpace(headline))
		if strings.HasPrefix(lowerHL, "[warning]") {
			calloutTag = "WARNING"
			displayHeadline = strings.TrimSpace(headline[len("[warning]"):])
		} else if strings.HasPrefix(lowerHL, "[alert]") {
			calloutTag = "CAUTION"
			displayHeadline = strings.TrimSpace(headline[len("[alert]"):])
		} else if strings.HasPrefix(lowerHL, "[info]") {
			calloutTag = "INFO"
			displayHeadline = strings.TrimSpace(headline[len("[info]"):])
		}
		if displayHeadline == "" {
			displayHeadline = w.title
		}
		b.WriteString("> [!" + calloutTag + "] **" + croftkit.SanitizeInline(displayHeadline) + "**\n")
		if subtitle != "" {
			b.WriteString("> " + croftkit.SanitizeInline(subtitle) + "\n")
		}
		for _, it := range items {
			renderNoCodeElement(&b, it, "> ")
		}
		if ctaLabel != "" && ctaURL != "" {
			if _, err := croftkit.ValidateHTTPSURL(ctaURL); err == nil {
				b.WriteString("> [" + croftkit.SanitizeInline(ctaLabel) + "](" + ctaURL + ")\n")
			}
		}
		return b.String()

	case "stats":
		b.WriteString("### " + croftkit.SanitizeInline(headline) + "\n\n")
		if subtitle != "" {
			b.WriteString(croftkit.SanitizeInline(subtitle) + "\n\n")
		}
		if len(items) > 0 {
			var extras []string
			statIdx := 0
			for _, it := range items {
				if isRichNoCodeElement(it) {
					extras = append(extras, it)
					continue
				}
				if statIdx > 0 {
					b.WriteString(" · ")
				}
				parts := strings.SplitN(it, "|", 2)
				if len(parts) == 2 {
					lbl := croftkit.SanitizeInline(strings.TrimSpace(parts[0]))
					val := croftkit.SanitizeInline(strings.TrimSpace(parts[1]))
					b.WriteString("**" + val + "** " + lbl)
				} else {
					b.WriteString("**" + croftkit.SanitizeInline(it) + "**")
				}
				statIdx++
			}
			if statIdx > 0 {
				b.WriteString("\n\n")
			}
			if len(extras) > 0 {
				for _, ex := range extras {
					renderNoCodeElement(&b, ex, "")
				}
				b.WriteString("\n")
			}
		}

	case "list":
		b.WriteString("### " + croftkit.SanitizeInline(headline) + "\n\n")
		if subtitle != "" {
			b.WriteString(croftkit.SanitizeInline(subtitle) + "\n\n")
		}
		for _, it := range items {
			renderNoCodeElement(&b, it, "")
		}
		if len(items) > 0 {
			b.WriteString("\n")
		}

	default: // "card"
		b.WriteString("### " + croftkit.SanitizeInline(headline) + "\n\n")
		if subtitle != "" {
			b.WriteString(croftkit.SanitizeInline(subtitle) + "\n\n")
		}
		for _, it := range items {
			renderNoCodeElement(&b, it, "")
		}
		if len(items) > 0 {
			b.WriteString("\n")
		}
	}

	if ctaLabel != "" && ctaURL != "" {
		if _, err := croftkit.ValidateHTTPSURL(ctaURL); err == nil {
			b.WriteString(croftkit.EmojiPrefix(ctx, "👉") + "**[" + croftkit.SanitizeInline(ctaLabel) + "](" + ctaURL + ")**\n")
		}
	}
	return b.String()
}

// parseNoCodeCfg parses: "Headline :: Subtitle :: Item 1 ; Item 2 :: CTA Label=https://..."
func parseNoCodeCfg(raw string) (headline, subtitle string, items []string, ctaLabel, ctaURL string, err error) {
	s := strings.TrimSpace(raw)
	if s == "" {
		return "", "", nil, "", "", nil
	}
	parts := strings.Split(s, "::")
	headline = strings.TrimSpace(parts[0])
	if len(parts) >= 2 {
		subtitle = strings.TrimSpace(parts[1])
	}
	if len(parts) >= 3 {
		itemsRaw := strings.TrimSpace(parts[2])
		if itemsRaw != "" {
			for _, it := range strings.Split(itemsRaw, ";") {
				t := strings.TrimSpace(it)
				if t != "" {
					items = append(items, t)
					if len(items) >= 8 {
						break
					}
				}
			}
		}
	}
	if len(parts) >= 4 {
		ctaRaw := strings.TrimSpace(parts[3])
		if ctaRaw != "" {
			eq := strings.IndexByte(ctaRaw, '=')
			if eq <= 0 {
				return "", "", nil, "", "", errors.New("CTA must be 'Label=https://...'")
			}
			ctaLabel = strings.TrimSpace(ctaRaw[:eq])
			ctaURL = strings.TrimSpace(ctaRaw[eq+1:])
			if ctaLabel == "" || ctaURL == "" {
				return "", "", nil, "", "", errors.New("CTA requires both label and https:// URL")
			}
		}
	}
	return headline, subtitle, items, ctaLabel, ctaURL, nil
}

func validateCustomWidgetSlug(slug string) error {
	if len(slug) < MinCustomWidgetSlugLen || len(slug) > MaxCustomWidgetSlugLen {
		return errors.New("widget slug must be 3..24 characters")
	}
	for i := 0; i < len(slug); i++ {
		c := slug[i]
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		if !isLower && !isDigit && c != '-' {
			return errors.New("widget slug must use lowercase letters, digits, or '-'")
		}
	}
	if slug[0] == '-' || slug[len(slug)-1] == '-' {
		return errors.New("widget slug cannot start or end with '-'")
	}
	return nil
}

// PublishCustomWidget lets any user publish or update a no-code community widget
// in 1 transaction (no terminal or Gno realm deployment required).
// Registered under "community.<slug>" at TierCommunity (<gno-foreign> sandbox).
// Defaults to single-use per page (allowMultiple = false).
func PublishCustomWidget(cur realm, slug, title, description, layout, templateCfg string) string {
	return publishCustomWidgetInternal(requireUserCaller(cur), slug, title, description, layout, templateCfg, false)
}

// PublishCustomWidgetWithOptions lets a widget creator also specify whether
// their widget can be added more than once to a single Croft page.
func PublishCustomWidgetWithOptions(cur realm, slug, title, description, layout, templateCfg string, allowMultiple bool) string {
	return publishCustomWidgetInternal(requireUserCaller(cur), slug, title, description, layout, templateCfg, allowMultiple)
}

func publishCustomWidgetInternal(caller address, slug, title, description, layout, templateCfg string, allowMultiple bool) string {

	cleanSlug := strings.ToLower(strings.TrimSpace(slug))
	if err := validateCustomWidgetSlug(cleanSlug); err != nil {
		panic("invalid widget slug: " + err.Error())
	}
	kind := "community." + cleanSlug

	cleanTitle := strings.TrimSpace(title)
	if cleanTitle == "" {
		panic("widget title is required")
	}
	if utf8.RuneCountInString(cleanTitle) > MaxCustomWidgetTitleChars {
		panic("widget title exceeds max length of 60 characters")
	}
	if err := croftkit.CheckPrintableSingleLine(cleanTitle); err != nil {
		panic("invalid widget title: " + err.Error())
	}

	cleanDesc := strings.TrimSpace(description)
	if cleanDesc == "" {
		panic("widget description is required")
	}
	if len(cleanDesc) > MaxDescribeBytes {
		panic("widget description exceeds max size of 120 bytes")
	}
	if err := croftkit.CheckPrintableSingleLine(cleanDesc); err != nil {
		panic("invalid widget description: " + err.Error())
	}

	cleanLayout := strings.ToLower(strings.TrimSpace(layout))
	switch cleanLayout {
	case "", "card":
		cleanLayout = "card"
	case "list", "stats", "callout":
		// valid
	default:
		panic("invalid widget layout: must be card, list, stats, or callout")
	}

	cleanCfg := strings.TrimSpace(templateCfg)
	if len(cleanCfg) > croftkit.MaxSlotCfgBytes {
		panic("widget template exceeds 512 bytes")
	}
	if cleanCfg != "" {
		if err := croftkit.CheckPrintableSingleLine(cleanCfg); err != nil {
			panic("invalid widget template: " + err.Error())
		}
		_, _, _, _, ctaURL, err := parseNoCodeCfg(cleanCfg)
		if err != nil {
			panic("invalid widget template: " + err.Error())
		}
		if ctaURL != "" {
			if _, err := croftkit.ValidateHTTPSURL(ctaURL); err != nil {
				panic("invalid widget CTA URL: " + err.Error())
			}
		}
	}

	// Ownership & moderation guard: if kind already exists, only its no-code creator may
	// update it, disabled widgets cannot self-reenable, and admin-granted tier is preserved.
	tier := croftkit.TierCommunity
	if existing := kinds.Get(kind); existing != nil {
		ownerRaw := customWidgetOwners.Get(kind)
		if ownerRaw == nil || ownerRaw.(string) != caller.String() {
			panic("widget kind '" + kind + "' is already owned by another creator")
		}
		existingEntry := existing.(*KindEntry)
		if existingEntry.Disabled {
			panic("widget kind '" + kind + "' has been disabled by an admin")
		}
		tier = existingEntry.Tier
	}

	w := &noCodeWidget{
		kind:          kind,
		owner:         caller,
		title:         cleanTitle,
		description:   cleanDesc,
		layout:        cleanLayout,
		defaultCfg:    cleanCfg,
		allowMultiple: allowMultiple,
	}
	isNew := !kinds.Has(kind)
	if isNew {
		ownedCount := 0
		if v := customWidgetCountByOwner.Get(caller.String()); v != nil {
			ownedCount = v.(int)
		}
		if ownedCount >= MaxCustomWidgetsPerOwner {
			panic("creator has reached max custom widgets (25)")
		}
		customWidgetCountByOwner.Set(caller.String(), ownedCount+1)
	}
	kinds.Set(kind, &KindEntry{
		Kind:          kind,
		Tier:          tier,
		Source:        "no-code:" + caller.String(),
		Description:   cleanDesc,
		W:             w,
		Disabled:      false,
		AllowMultiple: allowMultiple,
	})
	customWidgetOwners.Set(kind, caller.String())
	if isNew {
		metrics.ImportsKnown = append(metrics.ImportsKnown, kind)
	}
	recordAction(caller, "PublishCustomWidget")
	return kind
}

// CommunityCatalog returns tab-separated metadata lines for all active non-core
// widgets (both developer-deployed realms and no-code community widgets):
// kind \t tier \t source \t title \t layout \t description \t defaultCfg \t allowMultiple
func CommunityCatalog() string {
	var b strings.Builder
	kinds.Iterate("", "", func(key string, val any) bool {
		entry := val.(*KindEntry)
		if entry.Disabled || entry.Tier == croftkit.TierCore {
			return false
		}
		title := entry.Kind
		layout := "realm"
		defaultCfg := ""
		allowMultiple := entry.AllowMultiple
		if ncw, ok := entry.W.(*noCodeWidget); ok {
			title = ncw.title
			layout = ncw.layout
			defaultCfg = ncw.defaultCfg
			allowMultiple = ncw.allowMultiple
		}
		b.WriteString(cleanTSVField(entry.Kind))
		b.WriteByte('\t')
		b.WriteString(cleanTSVField(entry.Tier))
		b.WriteByte('\t')
		b.WriteString(cleanTSVField(entry.Source))
		b.WriteByte('\t')
		b.WriteString(cleanTSVField(title))
		b.WriteByte('\t')
		b.WriteString(cleanTSVField(layout))
		b.WriteByte('\t')
		b.WriteString(cleanTSVField(entry.Description))
		b.WriteByte('\t')
		b.WriteString(cleanTSVField(defaultCfg))
		b.WriteByte('\t')
		if allowMultiple {
			b.WriteString("true")
		} else {
			b.WriteString("false")
		}
		b.WriteByte('\n')
		return false
	})
	return b.String()
}

func cleanTSVField(s string) string {
	s = strings.ReplaceAll(s, "\t", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	return strings.TrimSpace(s)
}
