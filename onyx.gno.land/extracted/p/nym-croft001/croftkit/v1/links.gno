package croftkit

import (
	"errors"
	"strconv"
	"strings"
	"unicode/utf8"
)

const (
	MaxLinks          = 8
	MaxLinkLabelChars = 40
)

type linkItem struct {
	Label  string
	URL    string
	Domain string
}

// LinksWidget is the pure core widget for rendering a list of https:// links.
// Config format: "GitHub=https://github.com/alice ; X=https://x.com/alice"
type LinksWidget struct{}

func (LinksWidget) Kind() string { return "links" }

func (LinksWidget) Describe() string {
	return "List of https:// links (max 8; Label=https://url separated by ';')"
}

func (LinksWidget) ValidateCfg(cfg string) error {
	_, err := parseLinksCfg(cfg)
	return err
}

func (LinksWidget) Render(ctx RenderCtx) string {
	items, err := parseLinksCfg(ctx.Cfg)
	if err != nil {
		return "_Invalid links configuration._"
	}
	var b strings.Builder
	b.WriteString("### Links\n\n")
	for _, item := range items {
		// Show domain alongside link text (Blueprint §8.1 T4).
		b.WriteString("- [")
		b.WriteString(SanitizeInline(item.Label))
		b.WriteString("](")
		b.WriteString(item.URL)
		b.WriteString(") _(")
		b.WriteString(item.Domain)
		b.WriteString(")_\n")
	}
	return b.String()
}

func parseLinksCfg(cfg string) ([]linkItem, error) {
	if len(cfg) > MaxSlotCfgBytes {
		return nil, errors.New("links config exceeds " + strconv.Itoa(MaxSlotCfgBytes) + " bytes")
	}
	if err := CheckPrintableSingleLine(cfg); err != nil {
		return nil, err
	}
	trimmed := strings.TrimSpace(cfg)
	if trimmed == "" {
		return nil, errors.New("links widget requires at least one Label=https://url entry")
	}
	parts := strings.Split(trimmed, ";")
	items := make([]linkItem, 0, len(parts))
	for _, rawPart := range parts {
		part := strings.TrimSpace(rawPart)
		if part == "" {
			continue
		}
		if len(items) >= MaxLinks {
			return nil, errors.New("links widget supports at most " + strconv.Itoa(MaxLinks) + " links")
		}
		eq := strings.IndexByte(part, '=')
		if eq <= 0 {
			return nil, errors.New("each link must be formatted as Label=https://url")
		}
		label := strings.TrimSpace(part[:eq])
		rawURL := strings.TrimSpace(part[eq+1:])
		if label == "" {
			return nil, errors.New("link label cannot be empty")
		}
		if utf8.RuneCountInString(label) > MaxLinkLabelChars {
			return nil, errors.New("link label exceeds " + strconv.Itoa(MaxLinkLabelChars) + " characters")
		}
		domain, err := ValidateHTTPSURL(rawURL)
		if err != nil {
			return nil, errors.New("link '" + label + "': " + err.Error())
		}
		items = append(items, linkItem{
			Label:  label,
			URL:    rawURL,
			Domain: domain,
		})
	}
	if len(items) == 0 {
		return nil, errors.New("links widget requires at least one Label=https://url entry")
	}
	return items, nil
}
