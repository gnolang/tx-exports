package croftkit

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	MaxShowcaseItems = 6
	MaxRoadmapItems  = 10
	MaxFAQItems      = 8
)

// --- 1. HeroWidget ---

// HeroWidget renders a two-column editorial hero split (using <gno-columns>)
// with headline & optional status on the left, and subtitle + CTA + optional https:// cover image on the right.
// Config format: "Headline :: Subtitle [:: CTA Label=https://url [:: Status [:: img=https://url]]]"
type HeroWidget struct{}

func (HeroWidget) Kind() string { return "hero" }

func (HeroWidget) Describe() string {
	return "Two-column hero banner (Headline :: Subtitle [:: CTA=https://url [:: Status [:: img=https://url]]])"
}

func (HeroWidget) ValidateCfg(cfg string) error {
	_, _, _, _, _, _, _, err := parseHeroCfg(cfg)
	return err
}

func (HeroWidget) Render(ctx RenderCtx) string {
	headline, subtitle, ctaLabel, ctaURL, ctaDomain, status, imgURL, err := parseHeroCfg(ctx.Cfg)
	if err != nil {
		return "_Invalid hero configuration._"
	}
	var b strings.Builder
	if imgURL != "" {
		b.WriteString("![")
		b.WriteString(SanitizeInline(headline))
		b.WriteString("](")
		b.WriteString(imgURL)
		b.WriteString(")\n\n")
	}
	if subtitle != "" || ctaURL != "" {
		b.WriteString("<gno-columns>\n\n")
		b.WriteString("## ")
		b.WriteString(SanitizeInline(headline))
		b.WriteString("\n\n")
		if status != "" {
			b.WriteString("`")
			b.WriteString(SanitizeInline(status))
			b.WriteString("`\n\n")
		}
		b.WriteString("<gno-columns-sep />\n\n")
		if subtitle != "" {
			b.WriteString(SanitizeBlock(subtitle))
			b.WriteString("\n\n")
		}
		if ctaURL != "" {
			_ = ctaDomain
			b.WriteString(EmojiPrefix(ctx, "👉"))
			b.WriteString("**[")
			b.WriteString(SanitizeInline(ctaLabel))
			b.WriteString("](")
			b.WriteString(ctaURL)
			b.WriteString(")**\n\n")
		}
		b.WriteString("</gno-columns>\n")
		return b.String()
	}

	b.WriteString("<gno-frame>\n\n")
	b.WriteString("## ")
	b.WriteString(SanitizeInline(headline))
	b.WriteString("\n\n</gno-frame>\n")
	return b.String()
}

func parseHeroCfg(cfg string) (headline, subtitle, ctaLabel, ctaURL, ctaDomain, status, imgURL string, err error) {
	if len(cfg) > MaxSlotCfgBytes {
		return "", "", "", "", "", "", "", errors.New("hero config exceeds max size")
	}
	if err = CheckPrintableSingleLine(cfg); err != nil {
		return "", "", "", "", "", "", "", errors.New("hero: " + err.Error())
	}
	parts := strings.Split(strings.TrimSpace(cfg), "::")
	if len(parts) == 0 || strings.TrimSpace(parts[0]) == "" {
		return "", "", "", "", "", "", "", errors.New("hero requires a headline")
	}
	if len(parts) > 5 {
		return "", "", "", "", "", "", "", errors.New("hero accepts at most 5 '::' sections")
	}
	headline = strings.TrimSpace(parts[0])
	if len(parts) >= 2 {
		subtitle = strings.TrimSpace(parts[1])
	}
	if len(parts) >= 3 {
		cta := strings.TrimSpace(parts[2])
		if strings.HasPrefix(cta, "img=") {
			rawImg := strings.TrimSpace(strings.TrimPrefix(cta, "img="))
			if _, err = ValidateHTTPSURL(rawImg); err != nil {
				return "", "", "", "", "", "", "", errors.New("hero image: " + err.Error())
			}
			imgURL = rawImg
		} else if cta != "" {
			eq := strings.IndexByte(cta, '=')
			if eq <= 0 {
				return "", "", "", "", "", "", "", errors.New("hero CTA must be formatted as Label=https://url")
			}
			ctaLabel = strings.TrimSpace(cta[:eq])
			ctaURL = strings.TrimSpace(cta[eq+1:])
			if ctaLabel == "" {
				return "", "", "", "", "", "", "", errors.New("hero CTA label cannot be empty")
			}
			ctaDomain, err = ValidateHTTPSURL(ctaURL)
			if err != nil {
				return "", "", "", "", "", "", "", errors.New("hero CTA: " + err.Error())
			}
		}
	}
	if len(parts) >= 4 {
		p4 := strings.TrimSpace(parts[3])
		if strings.HasPrefix(p4, "img=") {
			rawImg := strings.TrimSpace(strings.TrimPrefix(p4, "img="))
			if _, err = ValidateHTTPSURL(rawImg); err != nil {
				return "", "", "", "", "", "", "", errors.New("hero image: " + err.Error())
			}
			imgURL = rawImg
		} else {
			status = p4
		}
	}
	if len(parts) == 5 {
		p5 := strings.TrimSpace(parts[4])
		if !strings.HasPrefix(p5, "img=") {
			return "", "", "", "", "", "", "", errors.New("5th hero section must be img=https://url")
		}
		rawImg := strings.TrimSpace(strings.TrimPrefix(p5, "img="))
		if _, err = ValidateHTTPSURL(rawImg); err != nil {
			return "", "", "", "", "", "", "", errors.New("hero image: " + err.Error())
		}
		imgURL = rawImg
	}
	return headline, subtitle, ctaLabel, ctaURL, ctaDomain, status, imgURL, nil
}

// --- 2. ShowcaseWidget ---

type showcaseItem struct {
	Title  string
	URL    string
	Target string // domain or gno path
	Status string
	Desc   string
	ImgURL string // optional https:// thumbnail
}

// ShowcaseWidget renders structured project or Gno realm cards.
// Config format: ';'-separated items: "Title=https://url | status | desc" or "Title=/r/ns/pkg/v0 | live | desc"
type ShowcaseWidget struct{}

func (ShowcaseWidget) Kind() string { return "showcase" }

func (ShowcaseWidget) Describe() string {
	return "Project & realm cards (max 6; Title=URL | status | desc separated by ';')"
}

func (ShowcaseWidget) ValidateCfg(cfg string) error {
	_, err := parseShowcaseCfg(cfg)
	return err
}

func (ShowcaseWidget) Render(ctx RenderCtx) string {
	items, err := parseShowcaseCfg(ctx.Cfg)
	if err != nil {
		return "_Invalid showcase configuration._"
	}
	var b strings.Builder
	b.WriteString("### Selected Works\n\n")
	if ctx.CardStyle == CardStyleCompact {
		for _, it := range items {
			b.WriteString("- **[")
			b.WriteString(SanitizeInline(it.Title))
			b.WriteString("](")
			b.WriteString(it.URL)
			b.WriteString(")**")
			if it.Status != "" {
				b.WriteString(" `")
				b.WriteString(SanitizeInline(it.Status))
				b.WriteByte('`')
			}
			if it.Desc != "" {
				b.WriteString(" — ")
				b.WriteString(SanitizeInline(it.Desc))
			}
			b.WriteByte('\n')
		}
		return b.String()
	}
	// Render in a 2-column grid of <gno-frame> cards (matching editorial portfolio layout).
	for i := 0; i < len(items); i += 2 {
		if i+1 < len(items) {
			b.WriteString("<gno-columns>\n\n")
			writeShowcaseCard(&b, items[i])
			b.WriteString("\n<gno-columns-sep />\n\n")
			writeShowcaseCard(&b, items[i+1])
			b.WriteString("\n</gno-columns>\n\n")
		} else {
			writeShowcaseCard(&b, items[i])
			b.WriteByte('\n')
		}
	}
	return b.String()
}

func writeShowcaseCard(b *strings.Builder, it showcaseItem) {
	b.WriteString("<gno-frame>\n\n")
	if it.ImgURL != "" {
		b.WriteString("![")
		b.WriteString(SanitizeInline(it.Title))
		b.WriteString("](")
		b.WriteString(it.ImgURL)
		b.WriteString(")\n\n")
	}
	b.WriteString("**")
	b.WriteString(SanitizeInline(it.Title))
	b.WriteString("**")
	if it.Status != "" {
		b.WriteString(" · `")
		b.WriteString(SanitizeInline(it.Status))
		b.WriteByte('`')
	}
	b.WriteString("\n\n")
	if it.Desc != "" {
		b.WriteString(SanitizeInline(it.Desc))
		b.WriteString("\n\n")
	}
	b.WriteString("[View work →](")
	b.WriteString(it.URL)
	b.WriteString(") _(")
	b.WriteString(it.Target)
	b.WriteString(")_\n\n</gno-frame>\n")
}

func parseShowcaseCfg(cfg string) ([]showcaseItem, error) {
	if len(cfg) > MaxSlotCfgBytes {
		return nil, errors.New("showcase config exceeds max size")
	}
	if err := CheckPrintableSingleLine(cfg); err != nil {
		return nil, errors.New("showcase: " + err.Error())
	}
	raw := strings.TrimSpace(cfg)
	if raw == "" {
		return nil, errors.New("showcase requires at least one item")
	}
	parts := strings.Split(raw, ";")
	items := make([]showcaseItem, 0, len(parts))
	for _, rp := range parts {
		p := strings.TrimSpace(rp)
		if p == "" {
			continue
		}
		if len(items) >= MaxShowcaseItems {
			return nil, errors.New("showcase supports at most " + strconv.Itoa(MaxShowcaseItems) + " items")
		}
		fields := strings.Split(p, "|")
		head := strings.TrimSpace(fields[0])
		eq := strings.IndexByte(head, '=')
		if eq <= 0 {
			return nil, errors.New("each showcase item must start with Title=URL")
		}
		title := strings.TrimSpace(head[:eq])
		link := strings.TrimSpace(head[eq+1:])
		if title == "" {
			return nil, errors.New("showcase item title cannot be empty")
		}
		target, err := validateShowcaseURL(link)
		if err != nil {
			return nil, errors.New("showcase '" + title + "': " + err.Error())
		}
		var status, desc, imgURL string
		if len(fields) >= 2 {
			status = strings.TrimSpace(fields[1])
		}
		if len(fields) >= 3 {
			var descParts []string
			for _, f := range fields[2:] {
				ft := strings.TrimSpace(f)
				if strings.HasPrefix(ft, "img=") {
					rawImg := strings.TrimSpace(strings.TrimPrefix(ft, "img="))
					if _, err := ValidateHTTPSURL(rawImg); err != nil {
						return nil, errors.New("showcase '" + title + "' image: " + err.Error())
					}
					imgURL = rawImg
				} else if ft != "" {
					descParts = append(descParts, ft)
				}
			}
			desc = strings.Join(descParts, " | ")
		}
		items = append(items, showcaseItem{
			Title:  title,
			URL:    link,
			Target: target,
			Status: status,
			Desc:   desc,
			ImgURL: imgURL,
		})
	}
	if len(items) == 0 {
		return nil, errors.New("showcase requires at least one item")
	}
	return items, nil
}

// validateShowcaseURL allows either a validated https:// URL or a safe
// on-chain gnoweb package/realm path (/r/... or /p/...) with no $help txlink.
func validateShowcaseURL(raw string) (string, error) {
	if strings.HasPrefix(raw, "/r/") || strings.HasPrefix(raw, "/p/") {
		if strings.Contains(strings.ToLower(raw), "$help") {
			return "", errors.New("gno path cannot contain $help txlinks")
		}
		if strings.Contains(raw, "..") {
			return "", errors.New("gno path cannot contain '..'")
		}
		for i := 0; i < len(raw); i++ {
			c := raw[i]
			ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
				c == '/' || c == '-' || c == '_' || c == '.' || c == ':'
			if !ok {
				return "", errors.New("gno path contains invalid character")
			}
		}
		return "gno.land" + raw, nil
	}
	return ValidateHTTPSURL(raw)
}

// --- 3. RoadmapWidget ---

type roadmapItem struct {
	Status string // done | active | planned
	Label  string
}

// RoadmapWidget renders milestones or an event schedule with status icons.
// Config format: ';'-separated items: "[done] Shipped ; [active] Testnet ; [planned] Mainnet"
type RoadmapWidget struct{}

func (RoadmapWidget) Kind() string { return "roadmap" }

func (RoadmapWidget) Describe() string {
	return "Milestones or schedule (max 10; '[done|active|planned] Label' separated by ';')"
}

func (RoadmapWidget) ValidateCfg(cfg string) error {
	_, err := parseRoadmapCfg(cfg)
	return err
}

func (RoadmapWidget) Render(ctx RenderCtx) string {
	items, err := parseRoadmapCfg(ctx.Cfg)
	if err != nil {
		return "_Invalid roadmap configuration._"
	}
	var b strings.Builder
	b.WriteString("### Roadmap\n\n")
	for _, it := range items {
		st := it.Status
		if st == "goal" {
			if ctx.GoalReached {
				st = "done"
			} else {
				st = "active"
			}
		}
		b.WriteString("- ")
		if ShowWidgetEmojis(ctx) {
			icon := "🗓️"
			switch st {
			case "done":
				icon = "✅"
			case "active":
				icon = "🚧"
			}
			b.WriteString(icon)
			b.WriteByte(' ')
		}
		b.WriteString("**")
		b.WriteString(st)
		b.WriteString(":** ")
		b.WriteString(SanitizeInline(it.Label))
		b.WriteByte('\n')
	}
	return b.String()
}

func parseRoadmapCfg(cfg string) ([]roadmapItem, error) {
	if len(cfg) > MaxSlotCfgBytes {
		return nil, errors.New("roadmap config exceeds max size")
	}
	if err := CheckPrintableSingleLine(cfg); err != nil {
		return nil, errors.New("roadmap: " + err.Error())
	}
	raw := strings.TrimSpace(cfg)
	if raw == "" {
		return nil, errors.New("roadmap requires at least one milestone")
	}
	parts := strings.Split(raw, ";")
	items := make([]roadmapItem, 0, len(parts))
	for _, rp := range parts {
		p := strings.TrimSpace(rp)
		if p == "" {
			continue
		}
		if len(items) >= MaxRoadmapItems {
			return nil, errors.New("roadmap supports at most " + strconv.Itoa(MaxRoadmapItems) + " milestones")
		}
		status := "planned"
		label := p
		if strings.HasPrefix(p, "[") {
			closeIdx := strings.IndexByte(p, ']')
			if closeIdx <= 1 {
				return nil, errors.New("invalid roadmap status prefix; use [done], [active], or [planned]")
			}
			st := strings.ToLower(strings.TrimSpace(p[1:closeIdx]))
			if st != "done" && st != "active" && st != "planned" && st != "goal" {
				return nil, errors.New("unknown roadmap status '" + st + "' (allowed: done, active, planned, goal)")
			}
			status = st
			label = strings.TrimSpace(p[closeIdx+1:])
		}
		if label == "" {
			return nil, errors.New("roadmap milestone label cannot be empty")
		}
		items = append(items, roadmapItem{Status: status, Label: label})
	}
	if len(items) == 0 {
		return nil, errors.New("roadmap requires at least one milestone")
	}
	return items, nil
}

// --- 4. FAQWidget ---

type faqItem struct {
	Question string
	Answer   string
}

// FAQWidget renders a list of Q&A entries.
// Config format: ';'-separated pairs: "Question? :: Answer ; Question 2? :: Answer 2"
type FAQWidget struct{}

func (FAQWidget) Kind() string { return "faq" }

func (FAQWidget) Describe() string {
	return "FAQ list (max 8; 'Question? :: Answer' separated by ';')"
}

func (FAQWidget) ValidateCfg(cfg string) error {
	_, err := parseFAQCfg(cfg)
	return err
}

func (FAQWidget) Render(ctx RenderCtx) string {
	items, err := parseFAQCfg(ctx.Cfg)
	if err != nil {
		return "_Invalid FAQ configuration._"
	}
	var b strings.Builder
	b.WriteString("### FAQ\n\n")
	for _, it := range items {
		b.WriteString("**Q: ")
		b.WriteString(SanitizeInline(it.Question))
		b.WriteString("**\n")
		b.WriteString(SanitizeBlock(it.Answer))
		b.WriteString("\n\n")
	}
	return b.String()
}

func parseFAQCfg(cfg string) ([]faqItem, error) {
	if len(cfg) > MaxSlotCfgBytes {
		return nil, errors.New("faq config exceeds max size")
	}
	if err := CheckPrintableSingleLine(cfg); err != nil {
		return nil, errors.New("faq: " + err.Error())
	}
	raw := strings.TrimSpace(cfg)
	if raw == "" {
		return nil, errors.New("faq requires at least one 'Question :: Answer' pair")
	}
	parts := strings.Split(raw, ";")
	items := make([]faqItem, 0, len(parts))
	for _, rp := range parts {
		p := strings.TrimSpace(rp)
		if p == "" {
			continue
		}
		if len(items) >= MaxFAQItems {
			return nil, errors.New("faq supports at most " + strconv.Itoa(MaxFAQItems) + " entries")
		}
		sep := strings.Index(p, "::")
		if sep <= 0 {
			return nil, errors.New("each FAQ entry must be formatted as 'Question :: Answer'")
		}
		q := strings.TrimSpace(p[:sep])
		a := strings.TrimSpace(p[sep+2:])
		if q == "" || a == "" {
			return nil, errors.New("FAQ question and answer cannot be empty")
		}
		items = append(items, faqItem{Question: q, Answer: a})
	}
	if len(items) == 0 {
		return nil, errors.New("faq requires at least one 'Question :: Answer' pair")
	}
	return items, nil
}

// --- 5. CalloutWidget ---

// CalloutWidget renders a framed highlight box.
// Config format: "[info|tip|warning ::] Message"
type CalloutWidget struct{}

func (CalloutWidget) Kind() string { return "callout" }

func (CalloutWidget) Describe() string {
	return "Framed callout box ([info|tip|warning ::] Message)"
}

func (CalloutWidget) ValidateCfg(cfg string) error {
	_, _, err := parseCalloutCfg(cfg)
	return err
}

func (CalloutWidget) Render(ctx RenderCtx) string {
	kind, msg, err := parseCalloutCfg(ctx.Cfg)
	if err != nil {
		return "_Invalid callout configuration._"
	}
	prefix := ""
	if ShowWidgetEmojis(ctx) {
		prefix = "ℹ️ "
		switch kind {
		case "tip":
			prefix = "💡 "
		case "warning":
			prefix = "⚠️ "
		}
	}
	return "<gno-frame>\n\n" + prefix + SanitizeInline(msg) + "\n\n</gno-frame>\n"
}

func parseCalloutCfg(cfg string) (kind, msg string, err error) {
	if len(cfg) > MaxSlotCfgBytes {
		return "", "", errors.New("callout config exceeds max size")
	}
	if err = CheckPrintableSingleLine(cfg); err != nil {
		return "", "", errors.New("callout: " + err.Error())
	}
	raw := strings.TrimSpace(cfg)
	if raw == "" {
		return "", "", errors.New("callout message cannot be empty")
	}
	if sep := strings.Index(raw, "::"); sep >= 0 {
		k := strings.ToLower(strings.TrimSpace(raw[:sep]))
		m := strings.TrimSpace(raw[sep+2:])
		if k != "info" && k != "tip" && k != "warning" {
			return "", "", errors.New("callout style must be info, tip, or warning")
		}
		if m == "" {
			return "", "", errors.New("callout message cannot be empty")
		}
		return k, m, nil
	}
	return "info", raw, nil
}

// --- 6. CodeWidget ---

// CodeWidget renders a safely fenced code snippet (supports '\n' for line breaks).
// Config format: "[lang ::] code snippet"
type CodeWidget struct{}

func (CodeWidget) Kind() string { return "code" }

func (CodeWidget) Describe() string {
	return "Fenced code snippet ([lang ::] snippet; use \\n for newlines)"
}

func (CodeWidget) ValidateCfg(cfg string) error {
	_, _, err := parseCodeCfg(cfg)
	return err
}

func (CodeWidget) Render(ctx RenderCtx) string {
	lang, body, err := parseCodeCfg(ctx.Cfg)
	if err != nil {
		return "_Invalid code configuration._"
	}
	return sanitize.LanguageCodeBlock(lang, body) + "\n"
}

func parseCodeCfg(cfg string) (lang, body string, err error) {
	if len(cfg) > MaxSlotCfgBytes {
		return "", "", errors.New("code config exceeds max size")
	}
	if err = CheckPrintableSingleLine(cfg); err != nil {
		return "", "", errors.New("code: " + err.Error())
	}
	raw := strings.TrimSpace(cfg)
	if raw == "" {
		return "", "", errors.New("code snippet cannot be empty")
	}
	lang = "text"
	body = raw
	if sep := strings.Index(raw, "::"); sep >= 0 {
		l := strings.ToLower(strings.TrimSpace(raw[:sep]))
		b := strings.TrimSpace(raw[sep+2:])
		if b == "" {
			return "", "", errors.New("code snippet cannot be empty")
		}
		if l != "" {
			for i := 0; i < len(l); i++ {
				c := l[i]
				if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_') {
					return "", "", errors.New("invalid code language '" + l + "'")
				}
			}
			lang = l
		}
		body = b
	}
	body = strings.ReplaceAll(body, `\n`, "\n")
	return lang, body, nil
}

// --- 7. ExperienceWidget (Two-Column Working Experience & Highlights) ---

// ExperienceWidget renders a two-column portfolio resume section:
// Left = Working Experience, Right = Awards & Recognition / Highlights.
// Config format: "Role @ Org (Dates) ; Role 2 @ Org (Dates) [|| Award (Date) ; Stat (Detail)]"
type ExperienceWidget struct{}

func (ExperienceWidget) Kind() string { return "experience" }

func (ExperienceWidget) Describe() string {
	return "Two-column experience & recognition ('Role @ Org (Dates) ; ... || Award (Date) ; ...')"
}

func (ExperienceWidget) ValidateCfg(cfg string) error {
	_, _, err := parseExperienceCfg(cfg)
	return err
}

func (ExperienceWidget) Render(ctx RenderCtx) string {
	left, right, err := parseExperienceCfg(ctx.Cfg)
	if err != nil {
		return "_Invalid experience configuration._"
	}
	var b strings.Builder
	if len(right) > 0 {
		b.WriteString("<gno-columns>\n\n")
		b.WriteString("### Working Experience\n\n")
		for _, item := range left {
			b.WriteString("- ")
			b.WriteString(formatResumeItem(item))
			b.WriteByte('\n')
		}
		b.WriteString("\n<gno-columns-sep />\n\n")
		b.WriteString("### Awards & Highlights\n\n")
		for _, item := range right {
			b.WriteString("- ")
			b.WriteString(formatResumeItem(item))
			b.WriteByte('\n')
		}
		b.WriteString("\n</gno-columns>\n")
		return b.String()
	}

	b.WriteString("### Working Experience\n\n")
	for _, item := range left {
		b.WriteString("- ")
		b.WriteString(formatResumeItem(item))
		b.WriteByte('\n')
	}
	return b.String()
}

func formatResumeItem(raw string) string {
	if open := strings.LastIndexByte(raw, '('); open > 0 && strings.HasSuffix(raw, ")") {
		main := strings.TrimSpace(raw[:open])
		meta := strings.TrimSpace(raw[open+1 : len(raw)-1])
		return "**" + SanitizeInline(main) + "** — _" + SanitizeInline(meta) + "_"
	}
	return "**" + SanitizeInline(raw) + "**"
}

func parseExperienceCfg(cfg string) (left, right []string, err error) {
	if len(cfg) > MaxSlotCfgBytes {
		return nil, nil, errors.New("experience config exceeds max size")
	}
	if err = CheckPrintableSingleLine(cfg); err != nil {
		return nil, nil, errors.New("experience: " + err.Error())
	}
	raw := strings.TrimSpace(cfg)
	if raw == "" {
		return nil, nil, errors.New("experience requires at least one entry")
	}
	cols := strings.Split(raw, "||")
	if len(cols) > 2 {
		return nil, nil, errors.New("experience accepts at most 2 columns separated by '||'")
	}
	for _, p := range strings.Split(cols[0], ";") {
		s := strings.TrimSpace(p)
		if s != "" {
			left = append(left, s)
		}
	}
	if len(cols) == 2 {
		for _, p := range strings.Split(cols[1], ";") {
			s := strings.TrimSpace(p)
			if s != "" {
				right = append(right, s)
			}
		}
	}
	if len(left) == 0 {
		return nil, nil, errors.New("experience requires at least one entry in the first column")
	}
	if len(left) > 8 || len(right) > 8 {
		return nil, nil, errors.New("experience supports at most 8 entries per column")
	}
	return left, right, nil
}

// --- 8. ServicesWidget ("I can help you with") ---

type serviceItem struct {
	Title string
	Desc  string
}

// ServicesWidget renders a clean list of services / capabilities.
// Config format: ';'-separated pairs: "Service Title :: Short description"
type ServicesWidget struct{}

func (ServicesWidget) Kind() string { return "services" }

func (ServicesWidget) Describe() string {
	return "Services / capabilities ('Title :: Description' separated by ';', max 6)"
}

func (ServicesWidget) ValidateCfg(cfg string) error {
	_, err := parseServicesCfg(cfg)
	return err
}

func (ServicesWidget) Render(ctx RenderCtx) string {
	items, err := parseServicesCfg(ctx.Cfg)
	if err != nil {
		return "_Invalid services configuration._"
	}
	var b strings.Builder
	b.WriteString("### Highlights\n\n")
	if ctx.CardStyle == CardStyleCompact {
		for _, it := range items {
			b.WriteString("- **")
			b.WriteString(SanitizeInline(it.Title))
			b.WriteString("** — ")
			b.WriteString(SanitizeInline(it.Desc))
			b.WriteByte('\n')
		}
		return b.String()
	}
	for _, it := range items {
		b.WriteString("<gno-frame>\n\n**")
		b.WriteString(SanitizeInline(it.Title))
		b.WriteString("** — ")
		b.WriteString(SanitizeInline(it.Desc))
		b.WriteString("\n\n</gno-frame>\n\n")
	}
	return b.String()
}

func parseServicesCfg(cfg string) ([]serviceItem, error) {
	if len(cfg) > MaxSlotCfgBytes {
		return nil, errors.New("services config exceeds max size")
	}
	if err := CheckPrintableSingleLine(cfg); err != nil {
		return nil, errors.New("services: " + err.Error())
	}
	raw := strings.TrimSpace(cfg)
	if raw == "" {
		return nil, errors.New("services requires at least one 'Title :: Description' entry")
	}
	parts := strings.Split(raw, ";")
	items := make([]serviceItem, 0, len(parts))
	for _, rp := range parts {
		p := strings.TrimSpace(rp)
		if p == "" {
			continue
		}
		if len(items) >= 6 {
			return nil, errors.New("services supports at most 6 entries")
		}
		sep := strings.Index(p, "::")
		if sep <= 0 {
			return nil, errors.New("each service must be formatted as 'Title :: Description'")
		}
		t := strings.TrimSpace(p[:sep])
		d := strings.TrimSpace(p[sep+2:])
		if t == "" || d == "" {
			return nil, errors.New("service title and description cannot be empty")
		}
		items = append(items, serviceItem{Title: t, Desc: d})
	}
	if len(items) == 0 {
		return nil, errors.New("services requires at least one 'Title :: Description' entry")
	}
	return items, nil
}

// --- 9. ScheduleWidget (Compact Event Schedule & Tracks) ---

// ScheduleWidget renders a compact 2-column event schedule & tracks/passes
// section without "Working Experience" headings.
// Config format: "18:00 Doors (Main Stage) ; 19:00 Demos (Hall A) [|| Pass 1 (Free RSVP) ; Track 2 (Live)]"
type ScheduleWidget struct{}

func (ScheduleWidget) Kind() string { return "schedule" }

func (ScheduleWidget) Describe() string {
	return "Compact event schedule & passes ('Time Item (Stage) ; ... || Pass (Detail) ; ...')"
}

func (ScheduleWidget) ValidateCfg(cfg string) error {
	_, _, err := parseExperienceCfg(cfg)
	return err
}

func (ScheduleWidget) Render(ctx RenderCtx) string {
	left, right, err := parseExperienceCfg(ctx.Cfg)
	if err != nil {
		return "_Invalid schedule configuration._"
	}
	var b strings.Builder
	if len(right) > 0 {
		b.WriteString("<gno-columns>\n\n")
		b.WriteString("### Event Schedule\n\n")
		for _, item := range left {
			b.WriteString("- ")
			b.WriteString(formatResumeItem(item))
			b.WriteByte('\n')
		}
		b.WriteString("\n<gno-columns-sep />\n\n")
		b.WriteString("### Passes & Tracks\n\n")
		for _, item := range right {
			b.WriteString("- ")
			b.WriteString(formatResumeItem(item))
			b.WriteByte('\n')
		}
		b.WriteString("\n</gno-columns>\n")
		return b.String()
	}

	b.WriteString("### Event Schedule\n\n")
	for _, item := range left {
		b.WriteString("- ")
		b.WriteString(formatResumeItem(item))
		b.WriteByte('\n')
	}
	return b.String()
}
