package noren

import (
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// koban is Noren's mascot, drawn when a page has no photo.
const koban = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" width="96" height="96"><circle cx="100" cy="100" r="96" fill="#ffffff" stroke="#2a2440" stroke-width="4"/><path d="M48 70 L52 30 L84 56Z M152 70 L148 30 L116 56Z" fill="#ffffff" stroke="#2a2440" stroke-width="5" stroke-linejoin="round"/><ellipse cx="100" cy="104" rx="66" ry="52" fill="#ffffff" stroke="#2a2440" stroke-width="5"/><ellipse cx="78" cy="98" rx="7" ry="9" fill="#2a2440"/><ellipse cx="122" cy="98" rx="7" ry="9" fill="#2a2440"/><path d="M91 113 Q95.5 119 100 113 Q104.5 119 109 113" fill="none" stroke="#2a2440" stroke-width="3.5" stroke-linecap="round"/><ellipse cx="62" cy="114" rx="12" ry="7" fill="#ffb7c8"/><ellipse cx="138" cy="114" rx="12" ry="7" fill="#ffb7c8"/><path d="M60 146 Q100 160 140 146" fill="none" stroke="#df4a3d" stroke-width="8" stroke-linecap="round"/><circle cx="100" cy="158" r="9" fill="#f6c94a" stroke="#2a2440" stroke-width="3"/></svg>`

// KobanDataURI is the default avatar.
func KobanDataURI() string {
	return svgDataURI(koban)
}

// Text returns s escaped for use inside a markdown line.
func Text(s string) string {
	return sanitize.InlineText(s)
}

// Attr returns s escaped for use inside a gnoweb tag attribute.
func Attr(s string) string {
	return sanitize.HTMLEscape(s)
}

// RenderHeader draws the curtain banner, the photo, the name and the bio.
func RenderHeader(p Profile) string {
	var b strings.Builder
	b.WriteString("![" + Text(p.Name) + "'s noren curtain](" + BannerDataURI(p.Theme, p.Name) + ")\n\n")
	// Every field is checked again here, so a Profile built by any caller is
	// drawn safely; anything invalid falls back to a safe default.
	avatar := p.Avatar
	if avatar == "" || CheckAvatar(avatar) != nil {
		avatar = KobanDataURI()
	}
	b.WriteString("![" + Text(p.Name) + "](" + avatar + ")\n\n")
	b.WriteString("# " + Text(p.Name) + "\n\n")
	if p.Bio != "" {
		b.WriteString(Text(p.Bio) + "\n\n")
	}
	return b.String()
}

// RenderLinks draws the link list as buttons, one per line.
func RenderLinks(links []Link) string {
	if len(links) == 0 {
		return ""
	}
	var b strings.Builder
	for _, l := range links {
		if CheckURL(l.URL) != nil || CheckLine(l.Label, MaxLabelLen) != nil {
			continue
		}
		b.WriteString(`<gno-button href="` + Attr(l.URL) + `" label="` + Attr(l.Label) + `" variant="outline" />` + "\n\n")
	}
	return b.String()
}

// RenderPage draws a whole page: the header, the links, then blocks (markdown
// the Noren hub renders for this page: tips, goal, wishlist, supporters, ema
// wall), then a footer naming where the page lives.
func RenderPage(p Profile, pagePath, blocks string) string {
	var b strings.Builder
	b.WriteString(RenderHeader(p))
	b.WriteString(RenderLinks(p.Links))
	if blocks != "" {
		b.WriteString("---\n\n")
		b.WriteString(blocks)
		b.WriteString("\n\n")
	}
	b.WriteString("---\n\n")
	b.WriteString("暖簾 This page lives in its own realm, " + Text(pagePath) + ", so no one can take it down. Made with Noren.\n")
	return b.String()
}

// Card draws a compact profile card another realm can embed. pageURL is the
// page's gnoweb path, such as /u/nym-hanamori001.
func Card(p Profile, pageURL string) string {
	t := themeOrDefault(p.Theme)
	var b strings.Builder
	b.WriteString("<gno-frame>\n\n")
	b.WriteString("**" + Text(p.Name) + "** · " + Text(t.Kanji) + "\n\n")
	if p.Bio != "" {
		b.WriteString(Text(p.Bio) + "\n\n")
	}
	if strings.HasPrefix(pageURL, "/u/") && !hasControl(pageURL) && !strings.ContainsAny(pageURL, " ()<>\"") {
		b.WriteString("[Visit the page](" + pageURL + ")\n\n")
	}
	b.WriteString("</gno-frame>\n")
	return b.String()
}

func svgDataURI(svg string) string {
	return "data:image/svg+xml;base64," + base64Encode(svg)
}
