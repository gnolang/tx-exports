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

func avatarOf(p Profile) string {
	if p.Avatar == "" || CheckAvatar(p.Avatar) != nil {
		return KobanDataURI()
	}
	return p.Avatar
}

// RenderHeader draws the curtain banner, the photo, the name, the bio and the
// social logos. Every field is checked again here, so a Profile built by any
// caller is drawn safely; anything invalid falls back to a safe default.
func RenderHeader(p Profile) string {
	var b strings.Builder
	if layoutOrDefault(p.Layout) != "minimal" {
		b.WriteString("![" + Text(p.Name) + "'s noren curtain](" + BannerDataURI(p.Theme, p.Name) + ")\n\n")
	}
	b.WriteString(renderIdentity(p))
	return b.String()
}

// renderIdentity is the header without the curtain.
func renderIdentity(p Profile) string {
	var b strings.Builder
	b.WriteString("![" + Text(p.Name) + "](" + avatarOf(p) + ")\n\n")
	b.WriteString("# " + Text(p.Name) + "\n\n")
	if p.Bio != "" && CheckOptionalLine(p.Bio, MaxBioLen) == nil {
		b.WriteString(Text(p.Bio) + "\n\n")
	}
	b.WriteString(RenderSocials(p.Social))
	return b.String()
}

// RenderPage draws a whole page in its layout: the header, the links, then
// blocks (markdown the Noren hub renders for this page: tips, goal, wishlist,
// supporters, ema wall), then a footer naming where the page lives.
func RenderPage(p Profile, pagePath, blocks string) string {
	var b strings.Builder
	if layoutOrDefault(p.Layout) == "split" {
		b.WriteString("![" + Text(p.Name) + "'s noren curtain](" + BannerDataURI(p.Theme, p.Name) + ")\n\n")
		b.WriteString("<gno-columns>\n\n")
		b.WriteString(renderIdentity(p))
		b.WriteString("\n<gno-columns-sep />\n\n")
		b.WriteString(RenderLinks(p.Links, "split"))
		b.WriteString("\n</gno-columns>\n\n")
	} else {
		b.WriteString(RenderHeader(p))
		b.WriteString(RenderLinks(p.Links, p.Layout))
	}
	if blocks != "" {
		b.WriteString("---\n\n")
		b.WriteString(blocks)
		b.WriteString("\n\n")
	}
	b.WriteString("---\n\n")
	b.WriteString("暖簾 This page lives in its own realm, " + Text(pagePath) + ", so no one can take it down. Made with Noren.\n")
	return b.String()
}

// Card draws a compact profile card another realm can embed: the photo, the
// name, the curtain, the bio, the social logos and a link to the page.
// pageURL is the page's gnoweb path, such as /u/nym-hanamori001.
func Card(p Profile, pageURL string) string {
	t := themeOrDefault(p.Theme)
	var b strings.Builder
	b.WriteString("<gno-frame>\n\n")
	b.WriteString("![" + Text(p.Name) + "](" + avatarOf(p) + ")\n\n")
	b.WriteString("**" + Text(p.Name) + "** · " + Text(t.Kanji) + "\n\n")
	if p.Bio != "" && CheckOptionalLine(p.Bio, MaxBioLen) == nil {
		b.WriteString(Text(p.Bio) + "\n\n")
	}
	b.WriteString(RenderSocials(p.Social))
	if strings.HasPrefix(pageURL, "/u/") && !hasControl(pageURL) && !strings.ContainsAny(pageURL, " ()<>\"'`\\") {
		b.WriteString("[Visit the page](" + pageURL + ")\n\n")
	}
	b.WriteString("</gno-frame>\n")
	return b.String()
}

func svgDataURI(svg string) string {
	return "data:image/svg+xml;base64," + base64Encode(svg)
}
