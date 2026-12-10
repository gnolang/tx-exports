package realmpulse

import (
	"strconv"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/svg/v0"
)

func gradeColors(grade string) (accent string, bgTint string, label string) {
	switch grade {
	case "A+", "A":
		return "#10b981", "#064e3b", "VERIFIED SAFE"
	case "B":
		return "#38bdf8", "#0c4a6e", "REVIEW ADVISED"
	case "C":
		return "#f59e0b", "#78350f", "CAUTION"
	default:
		return "#ef4444", "#7f1d1d", "HIGH RISK"
	}
}

func shortDisplay(s string, maxLen int) string {
	clean := sanitize.HTMLEscape(s)
	if len(clean) <= maxLen {
		return clean
	}
	if maxLen <= 3 {
		return clean[:maxLen]
	}
	return clean[:maxLen-3] + "..."
}

// RenderShieldMarkdown renders a full-width dark-slate SVG Security Shield Banner
// as a gnoweb-compatible data:image/svg+xml;base64 markdown image.
func RenderShieldMarkdown(targetPath string, rep Report) string {
	accent, bgTint, status := gradeColors(rep.Grade)

	c := svg.NewCanvas(560, 118).WithViewBox(0, 0, 560, 118)
	c.AddStyle("text", "font-family:ui-monospace,SFMono-Regular,Menlo,monospace;")

	// Card background + accent bar
	card := svg.NewRectangle(0, 0, 560, 118, "#0f172a")
	card.Attr.Stroke = "#334155"
	card.Attr.StrokeWidth = "2"
	card.RX = 12
	card.RY = 12

	bar := svg.NewRectangle(0, 0, 10, 118, accent)
	bar.RX = 4
	bar.RY = 4

	// Grade medallion
	badgeBg := svg.NewRectangle(24, 18, 82, 82, bgTint)
	badgeBg.Attr.Stroke = accent
	badgeBg.Attr.StrokeWidth = "2"
	badgeBg.RX = 12
	badgeBg.RY = 12

	gradeTxt := svg.NewText(65, 62, rep.Grade, accent)
	gradeTxt.Attr.Style = "text-anchor:middle;font-size:30px;font-weight:700;"

	scoreTxt := svg.NewText(65, 86, strconv.Itoa(rep.Score)+"/100", "#e2e8f0")
	scoreTxt.Attr.Style = "text-anchor:middle;font-size:13px;font-weight:600;"

	// Header & target info
	brand := svg.NewText(124, 34, "REALMPULSE  |  INTERREALM-V2 SECURITY ATTESTATION", "#94a3b8")
	brand.Attr.Style = "font-size:11px;font-weight:700;"

	targetTxt := svg.NewText(124, 60, shortDisplay(targetPath, 44), "#f8fafc")
	targetTxt.Attr.Style = "font-size:15px;font-weight:700;"

	hashShort := rep.SourceSHA256
	if len(hashShort) > 16 {
		hashShort = hashShort[:16]
	}
	meta := "STATUS: " + status + "   SHA256: " + hashShort + "..."
	metaTxt := svg.NewText(124, 82, meta, accent)
	metaTxt.Attr.Style = "font-size:11px;font-weight:600;"

	counts := "CRIT " + strconv.Itoa(rep.CriticalCount) +
		"  |  HIGH " + strconv.Itoa(rep.HighCount) +
		"  |  MED " + strconv.Itoa(rep.MediumCount) +
		"  |  LOW " + strconv.Itoa(rep.LowCount) +
		"  |  " + strconv.Itoa(rep.LineCount) + " LINES"
	countsTxt := svg.NewText(124, 102, counts, "#cbd5e1")
	countsTxt.Attr.Style = "font-size:11px;"

	c.Append(card, bar, badgeBg, gradeTxt, scoreTxt, brand, targetTxt, metaTxt, countsTxt)
	return c.Render("RealmPulse Security Shield " + rep.Grade)
}

// RenderHeroMarkdown renders the top banner for the RealmPulse registry home page.
func RenderHeroMarkdown(totalAudits int, totalAttestations int, passingCount int) string {
	c := svg.NewCanvas(640, 128).WithViewBox(0, 0, 640, 128)
	c.AddStyle("text", "font-family:ui-monospace,SFMono-Regular,Menlo,monospace;")

	bg := svg.NewRectangle(0, 0, 640, 128, "#0b1120")
	bg.Attr.Stroke = "#1e293b"
	bg.Attr.StrokeWidth = "2"
	bg.RX = 14
	bg.RY = 14

	accent := svg.NewRectangle(0, 0, 640, 5, "#10b981")

	pulseDot := svg.NewCircle(34, 42, 9, "#10b981")
	title := svg.NewText(54, 48, "REALMPULSE", "#f8fafc")
	title.Attr.Style = "font-size:24px;font-weight:800;"

	sub := svg.NewText(54, 70, "On-Chain Interrealm-v2 Static Security Auditor & Attestation Registry", "#94a3b8")
	sub.Attr.Style = "font-size:12px;"

	stats := "AUDITS: " + strconv.Itoa(totalAudits) +
		"   |   PASSING (>=85): " + strconv.Itoa(passingCount) +
		"   |   ATTESTATIONS: " + strconv.Itoa(totalAttestations) +
		"   |   10 RULES LIVE ON ONYX-1"
	statsBg := svg.NewRectangle(26, 86, 588, 28, "#111827")
	statsBg.Attr.Stroke = "#1e293b"
	statsBg.RX = 6
	statsBg.RY = 6

	statsTxt := svg.NewText(40, 104, stats, "#34d399")
	statsTxt.Attr.Style = "font-size:11px;font-weight:700;"

	c.Append(bg, accent, pulseDot, title, sub, statsBg, statsTxt)
	return c.Render("RealmPulse On-Chain Security Registry")
}
