package realmpulse

import (
	"strconv"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/svg/v0"
)

func gradeColors(grade string) (accent string, bgTint string, label string) {
	switch grade {
	case "A+", "A":
		return "#10b981", "#064e3b", "LOW RISK"
	case "B":
		return "#38bdf8", "#0c4a6e", "REVIEW ADVISED"
	case "C":
		return "#f59e0b", "#78350f", "CAUTION"
	default:
		return "#ef4444", "#7f1d1d", "HIGH RISK"
	}
}

// shortDisplay truncates by UTF-8 runes FIRST and XML-escapes LAST so HTML
// entities (&amp;, &lt;) and multi-byte runes can NEVER be sliced mid-sequence.
func shortDisplay(s string, maxRunes int) string {
	runes := []rune(s)
	if len(runes) > maxRunes {
		if maxRunes <= 3 {
			runes = runes[:maxRunes]
		} else {
			runes = append(runes[:maxRunes-3], '.', '.', '.')
		}
	}
	return sanitize.HTMLEscape(string(runes))
}

// RenderShieldMarkdown renders an XML-safe dark-slate SVG Security Shield Banner
// with explicit consensus badge (CANONICAL VERIFIED vs UNVERIFIED SUBMISSION).
func RenderShieldMarkdown(targetPath string, rep Report, canonical bool) string {
	accent, bgTint, riskLabel := gradeColors(rep.Grade)
	status := "UNVERIFIED | " + riskLabel
	if canonical {
		status = "CANONICAL VERIFIED | " + riskLabel
	}

	safeGrade := shortDisplay(rep.Grade, 4)
	safeHash := shortDisplay(rep.SourceSHA256, 16)

	c := svg.NewCanvas(580, 122).WithViewBox(0, 0, 580, 122)
	c.AddStyle("text", "font-family:ui-monospace,SFMono-Regular,Menlo,monospace;")

	card := svg.NewRectangle(0, 0, 580, 122, "#0f172a")
	card.Attr.Stroke = "#334155"
	card.Attr.StrokeWidth = "2"
	card.RX = 12
	card.RY = 12

	bar := svg.NewRectangle(0, 0, 10, 122, accent)
	bar.RX = 4
	bar.RY = 4

	badgeBg := svg.NewRectangle(24, 20, 82, 82, bgTint)
	badgeBg.Attr.Stroke = accent
	badgeBg.Attr.StrokeWidth = "2"
	badgeBg.RX = 12
	badgeBg.RY = 12

	gradeTxt := svg.NewText(65, 64, safeGrade, accent)
	gradeTxt.Attr.Style = "text-anchor:middle;font-size:30px;font-weight:700;"

	scoreTxt := svg.NewText(65, 88, strconv.Itoa(rep.Score)+"/100", "#e2e8f0")
	scoreTxt.Attr.Style = "text-anchor:middle;font-size:13px;font-weight:600;"

	brand := svg.NewText(124, 34, "REALMPULSE v1  |  CONTENT-ADDRESSED INTERREALM-V2 AUDIT", "#94a3b8")
	brand.Attr.Style = "font-size:11px;font-weight:700;"

	targetTxt := svg.NewText(124, 60, shortDisplay(targetPath, 44), "#f8fafc")
	targetTxt.Attr.Style = "font-size:15px;font-weight:700;"

	meta := status + "   SHA256: " + safeHash
	metaTxt := svg.NewText(124, 84, meta, accent)
	metaTxt.Attr.Style = "font-size:11px;font-weight:600;"

	counts := "CRIT " + strconv.Itoa(rep.CriticalCount) +
		"  |  HIGH " + strconv.Itoa(rep.HighCount) +
		"  |  MED " + strconv.Itoa(rep.MediumCount) +
		"  |  LOW " + strconv.Itoa(rep.LowCount) +
		"  |  " + strconv.Itoa(rep.LineCount) + " LINES"
	countsTxt := svg.NewText(124, 104, counts, "#cbd5e1")
	countsTxt.Attr.Style = "font-size:11px;"

	c.Append(card, bar, badgeBg, gradeTxt, scoreTxt, brand, targetTxt, metaTxt, countsTxt)
	return c.Render("RealmPulse Security Shield " + sanitize.InlineText(rep.Grade))
}

// RenderHeroMarkdown renders the top banner for the RealmPulse v1 registry home page.
func RenderHeroMarkdown(totalAudits int, totalAttestations int, canonicalCount int) string {
	c := svg.NewCanvas(640, 128).WithViewBox(0, 0, 640, 128)
	c.AddStyle("text", "font-family:ui-monospace,SFMono-Regular,Menlo,monospace;")

	bg := svg.NewRectangle(0, 0, 640, 128, "#0b1120")
	bg.Attr.Stroke = "#1e293b"
	bg.Attr.StrokeWidth = "2"
	bg.RX = 14
	bg.RY = 14

	accent := svg.NewRectangle(0, 0, 640, 5, "#10b981")

	pulseDot := svg.NewCircle(34, 42, 9, "#10b981")
	title := svg.NewText(54, 48, "REALMPULSE v1", "#f8fafc")
	title.Attr.Style = "font-size:24px;font-weight:800;"

	sub := svg.NewText(54, 70, "Content-Addressed Interrealm-v2 Static Auditor & Staked Consensus Registry", "#94a3b8")
	sub.Attr.Style = "font-size:12px;"

	stats := "AUDITS: " + strconv.Itoa(totalAudits) +
		"   |   CANONICAL: " + strconv.Itoa(canonicalCount) +
		"   |   ACTIVE ATTESTS: " + strconv.Itoa(totalAttestations) +
		"   |   12 RULES ON ONYX-1"
	statsBg := svg.NewRectangle(26, 86, 588, 28, "#111827")
	statsBg.Attr.Stroke = "#1e293b"
	statsBg.RX = 6
	statsBg.RY = 6

	statsTxt := svg.NewText(40, 104, stats, "#34d399")
	statsTxt.Attr.Style = "font-size:11px;font-weight:700;"

	c.Append(bg, accent, pulseDot, title, sub, statsBg, statsTxt)
	return c.Render("RealmPulse v1 On-Chain Security Registry")
}
