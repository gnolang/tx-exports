package tokenmeta

import (
	"strconv"
	"strings"

	launchpad "gno.land/r/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/launchpad/v3"
)

// Render serves gnoweb pages:
//
//	""      token board (newest first)
//	"SYM"   token profile: image, name, description, socials
func Render(path string) string {
	p := strings.TrimSpace(path)
	if p == "" {
		return renderBoard()
	}
	return renderToken(strings.TrimPrefix(p, "token/"))
}

// mdEscape escapes characters that change markdown meaning.
func mdEscape(s string) string {
	var b strings.Builder
	for _, r := range s {
		if strings.ContainsRune("\\*_|#!()~[]<>`", r) {
			b.WriteRune('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

func launchpadLink(p string) string {
	base := strings.TrimPrefix(launchpadPath, "gno.land")
	if p == "" {
		return base
	}
	return base + ":" + p
}

func selfLink(p string) string {
	base := strings.TrimPrefix(selfPath, "gno.land")
	if p == "" {
		return base
	}
	return base + ":" + p
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# Tapster token profiles\n\n")
	b.WriteString("**Display only.** Images, descriptions and social links are display only: they never change a token's score. Social links are not verified as owned by the creator.\n\n")
	syms := launchpad.Symbols()
	if len(syms) == 0 {
		b.WriteString("No tokens yet.\n")
		return b.String()
	}
	b.WriteString("| Token | Status | Progress | Profile |\n|---|---|---|---|\n")
	for i, s := range syms {
		if i >= maxBoardLimit {
			break
		}
		info := launchpad.GetInfo(s)
		prof := "—"
		if metas.Has(s) {
			prof = "[open](" + selfLink(s) + ")"
		}
		b.WriteString("| " + mdEscape(info.Name) + " ($" + s + ") | " + info.Status + " | " +
			strconv.FormatInt(info.ProgressBps/100, 10) + "% | " + prof + " |\n")
	}
	return b.String()
}

func renderToken(sym string) string {
	if !launchpad.Exists(sym) {
		return "# Not found\n\n[← Tapster token profiles](" + selfLink("") + ")\n"
	}
	i := launchpad.GetInfo(sym)
	m := Get(sym)
	var b strings.Builder
	if img := imageFor(i.ImageURI, m.ImageSHA256); img != "" {
		b.WriteString("![" + sym + "](" + img + ")\n\n")
	} else {
		b.WriteString("🪙\n\n")
	}
	b.WriteString("# " + mdEscape(i.Name) + " ($" + sym + ")\n\n")
	if i.IsDemo {
		b.WriteString("**DEMO CURVE** – symbolic numbers (the curve fills at 200 GNOT).\n\n")
	}
	if m.Description != "" {
		b.WriteString("> " + mdEscape(m.Description) + "\n\n")
	}
	var socials []string
	if u := httpsOnly(i.Links.X); u != "" {
		socials = append(socials, "[X]("+u+")")
	}
	if u := httpsOnly(i.Links.Telegram); u != "" {
		socials = append(socials, "[Telegram]("+u+")")
	}
	if u := httpsOnly(i.Links.Website); u != "" {
		socials = append(socials, "[Website]("+u+")")
	}
	if len(socials) > 0 {
		b.WriteString("Socials (display only, do not affect the score; ownership not verified): " + strings.Join(socials, " · ") + "\n\n")
	}
	b.WriteString("Creator: `" + i.Creator.String() + "` · Status: " + i.Status +
		" · Curve progress: " + strconv.FormatInt(i.ProgressBps/100, 10) + "%\n\n")
	if m.ImageSHA256 != "" {
		b.WriteString("Image SHA-256: `" + m.ImageSHA256 + "`\n\n")
	}
	b.WriteString("[Score, curve and trades on the launchpad](" + launchpadLink("token/"+sym) + ") · [All profiles](" + selfLink("") + ")\n")
	return b.String()
}
