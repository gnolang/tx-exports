package registry

import (
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

func gradeAccentColor(grade string) string {
	switch grade {
	case "A":
		return "#10B981" // emerald
	case "B":
		return "#38BDF8" // sky
	case "C":
		return "#F59E0B" // amber
	case "D":
		return "#F97316" // orange
	case "F":
		return "#F43F5E" // rose
	default:
		return "#64748B" // slate
	}
}

func gradeStatusDot(grade string) string {
	switch grade {
	case "A":
		return "🟢"
	case "B":
		return "🔵"
	case "C":
		return "🟡"
	case "D":
		return "🟠"
	case "F":
		return "🔴"
	default:
		return "⚪"
	}
}

// RenderBadgeCard generates a 100% gnoweb-safe Markdown security & blast-radius
// shield banner that renders cleanly on onyx.testnets.gno.land without triggering
// Goldmark's raw-HTML sanitizer.
func RenderBadgeCard(targetPkg string) string {
	cleanPkg := strings.TrimSpace(targetPkg)
	rec, ok := GetLatestAuditForPkg(cleanPkg)
	if !ok {
		return ufmt.Sprintf(
			"> ⚪ **RealmScope Shield** · `UNAUDITED` · `%s` — [Submit First Audit](%s$help&func=SubmitAudit&targetPkg=%s)",
			cleanPkg,
			realmBasePath,
			cleanPkg,
		)
	}

	dot := gradeStatusDot(rec.Grade)
	return ufmt.Sprintf(
		"> %s **RealmScope Verified** · **GRADE %s (`%d/100`)** · Blast: **`%s` (`%d%%`)** · Deps: `%d` · Hash: `%s` · [Audit #%d](%s:audit/%d)",
		dot,
		rec.Grade,
		rec.Score,
		rec.BlastTier,
		rec.BlastScore,
		rec.DepCount,
		rec.SourceHash,
		rec.ID,
		realmBasePath,
		rec.ID,
	)
}

// RenderBadgeSVG generates a self-contained, embeddable on-chain SVG security badge
// for off-chain web viewers, vm/qeval consumers, and SVG-capable clients.
func RenderBadgeSVG(targetPkg string) string {
	cleanPkg := strings.TrimSpace(targetPkg)
	rec, ok := GetLatestAuditForPkg(cleanPkg)

	rightLabel := "UNAUDITED"
	accent := "#64748B"
	subText := "no on-chain attestation"

	if ok {
		rightLabel = ufmt.Sprintf("GRADE %s · %d/100", rec.Grade, rec.Score)
		accent = gradeAccentColor(rec.Grade)
		subText = ufmt.Sprintf("blast:%s (%d%%) · deps:%d", rec.BlastTier, rec.BlastScore, rec.DepCount)
	}

	safeLabel := svgEscape(rightLabel)
	safeSub := svgEscape(subText)

	return ufmt.Sprintf(
		`<svg xmlns="http://www.w3.org/2000/svg" width="330" height="44" viewBox="0 0 330 44" role="img" aria-label="RealmScope %s">`+
			`<rect width="330" height="44" rx="8" fill="#0B0F19" stroke="#1E293B" stroke-width="1"/>`+
			`<rect x="1" y="1" width="118" height="42" rx="7" fill="#0F172A"/>`+
			`<circle cx="18" cy="22" r="5" fill="%s"/>`+
			`<text x="30" y="20" fill="#F8FAFC" font-family="ui-monospace,SFMono-Regular,monospace" font-size="11" font-weight="700">RealmScope</text>`+
			`<text x="30" y="33" fill="#94A3B8" font-family="ui-monospace,SFMono-Regular,monospace" font-size="9">Onyx Verified</text>`+
			`<rect x="122" y="5" width="202" height="34" rx="6" fill="%s" fill-opacity="0.14" stroke="%s" stroke-opacity="0.5"/>`+
			`<text x="223" y="20" text-anchor="middle" fill="%s" font-family="ui-monospace,SFMono-Regular,monospace" font-size="11" font-weight="700">%s</text>`+
			`<text x="223" y="33" text-anchor="middle" fill="#CBD5E1" font-family="ui-monospace,SFMono-Regular,monospace" font-size="9">%s</text>`+
			`</svg>`,
		safeLabel,
		accent,
		accent,
		accent,
		accent,
		safeLabel,
		safeSub,
	)
}

// RenderBadgeEmbedSnippet returns a ready-to-paste Gno code snippet for other Realms.
func RenderBadgeEmbedSnippet(targetPkg string) string {
	cleanPkg := strings.TrimSpace(targetPkg)
	return ufmt.Sprintf(
		"import \"gno.land/r/nym-realmscope001/realmscope/v2/registry\"\n\nfunc Render(path string) string {\n\treturn registry.RenderBadgeCard(%q) + \"\\n\\n\" + myPageBody()\n}",
		cleanPkg,
	)
}
