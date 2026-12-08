package crosscheck

import (
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	StatusVerified = "VERIFIED"
	StatusWarn     = "WARN"
	StatusDisputed = "DISPUTED"
	StatusBlock    = "BLOCK"
	StatusUnknown  = "UNAUDITED"
)

func badgeColor(status string) string {
	switch status {
	case StatusVerified:
		return "#059669"
	case StatusWarn:
		return "#d97706"
	case StatusDisputed:
		return "#7c3aed"
	case StatusBlock:
		return "#dc2626"
	default:
		return "#475569"
	}
}

func buildBadgeCanvas(status string, score int) *svg.Canvas {
	cleanStatus := sanitize.HTMLEscape(status)
	label := cleanStatus
	if status != StatusUnknown {
		label = ufmt.Sprintf("%s %d/100", cleanStatus, score)
	}

	canvas := svg.NewCanvas(244, 28)
	canvas.WithViewBox(0, 0, 244, 28)
	canvas.AddStyle("text.label", "font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 11px; font-weight: 700; text-anchor: middle;")

	leftBg := svg.NewRectangle(0, 0, 100, 28, "#0f172a")
	leftBg.RX = 4
	leftBg.RY = 4

	color := badgeColor(status)
	rightBg := svg.NewRectangle(96, 0, 148, 28, color)
	rightBg.RX = 4
	rightBg.RY = 4

	seam := svg.NewRectangle(96, 0, 6, 28, color)

	leftText := svg.NewText(49, 18, "CrossCheck", "#f8fafc").WithClass("label")
	rightText := svg.NewText(170, 18, label, "#ffffff").WithClass("label")

	canvas.Append(leftBg, rightBg, seam, leftText, rightText)
	return canvas
}

// GetBadgeSVG returns raw SVG markup for a realm's current CrossCheck status.
func GetBadgeSVG(targetPkg string) string {
	rec := GetRecord(targetPkg)
	if rec == nil {
		return buildBadgeCanvas(StatusUnknown, 0).String()
	}
	return buildBadgeCanvas(rec.Status, rec.Score).String()
}

// GetBadgeMarkdown returns a gnoweb-compatible inline data-URI Markdown badge
// that any Gno realm can embed directly inside its Render(path) output.
func GetBadgeMarkdown(targetPkg string) string {
	rec := GetRecord(targetPkg)
	if rec == nil {
		return buildBadgeCanvas(StatusUnknown, 0).Render("CrossCheck UNAUDITED")
	}
	alt := ufmt.Sprintf("CrossCheck %s %d/100", sanitize.InlineText(rec.Status), rec.Score)
	return buildBadgeCanvas(rec.Status, rec.Score).Render(alt)
}
