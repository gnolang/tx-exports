package budget

import (
	"encoding/hex"
	"math/bits"
	"strconv"
	"strings"

	"gno.land/p/nt/svg/v0"
)

func FormatInt(n int64) string {
	digits := strconv.FormatInt(n, 10)
	var out strings.Builder
	if digits[0] == '-' {
		out.WriteByte('-')
		digits = digits[1:]
	}
	for i := 0; i < len(digits); i++ {
		if i > 0 && (len(digits)-i)%3 == 0 {
			out.WriteByte(',')
		}
		out.WriteByte(digits[i])
	}
	return out.String()
}

// FormatUGNOT shows the exact amount in both ugnot and GNOT.
func FormatUGNOT(amount int64) string {
	const unit int64 = 1000000
	whole := FormatInt(amount / unit)
	fraction := amount % unit
	if fraction < 0 {
		fraction = -fraction
	}
	if amount < 0 && amount > -unit {
		whole = "-" + whole
	}
	decimal := strconv.FormatInt(unit+fraction, 10)[1:]
	for len(decimal) > 2 && decimal[len(decimal)-1] == '0' {
		decimal = decimal[:len(decimal)-1]
	}
	return FormatInt(amount) + " ugnot (" + whole + "." + decimal + " GNOT)"
}

// FormatAsset formats an amount in base units using the asset's precision.
func FormatAsset(amount int64, asset string, decimals int) string {
	return formatQuantity(amount, decimals) + " " + asset
}

func formatQuantity(amount int64, decimals int) string {
	if decimals < 0 || decimals > 18 {
		panic("asset decimals must be 0 to 18")
	}
	if decimals == 0 {
		return FormatInt(amount)
	}
	unit := int64(1)
	for i := 0; i < decimals; i++ {
		unit *= 10
	}
	whole := FormatInt(amount / unit)
	fraction := amount % unit
	if fraction == 0 {
		return whole
	}
	if fraction < 0 {
		fraction = -fraction
		if amount > -unit {
			whole = "-" + whole
		}
	}
	digits := strconv.FormatInt(unit+fraction, 10)[1:]
	return whole + "." + strings.TrimRight(digits, "0")
}

// MarkdownText escapes printable text for inline Markdown and table cells.
func MarkdownText(s string) string {
	return strings.NewReplacer(
		"\\", "\\\\", "`", "\\`", "*", "\\*", "_", "\\_", "~", "\\~", "#", "\\#",
		"[", "\\[", "]", "\\]", "<", "\\<", ">", "\\>", "|", "\\|", "&", "\\&",
		"!", "\\!", "(", "\\(", ")", "\\)",
	).Replace(s)
}

func PolicyLaneURL(path string, programID int64, lane string) string {
	return strings.TrimPrefix(path, "gno.land") + ":" + strconv.FormatInt(programID, 10) + "/" + lane
}

func PolicyLaneLinks(path string, programID int64, lanes []string) string {
	var links strings.Builder
	for _, lane := range lanes {
		links.WriteString("- [" + MarkdownText(lane) + "](" + PolicyLaneURL(path, programID, lane) + ")\n")
	}
	return links.String()
}

type allocationSegment struct {
	amount int64
	label  string
	color  string
	x      int
}

type earmarkSegment struct {
	amount int64
	label  string
	color  string
}

// svgText renders exactly what svg.Text with a style attribute renders, without
// reaching into the svg package's struct fields.
type svgText struct {
	x, y int
	text string
}

func (t svgText) String() string {
	return `<text x="` + strconv.Itoa(t.x) + `" y="` + strconv.Itoa(t.y) +
		`" dx="0" dy="0" rotate="" fill="#0f172a" style="font-family:system-ui,sans-serif;font-size:13px">` +
		t.text + `</text>`
}

func AllocationBarSVG(ledger Ledger, reserveFloor int64, asset string) string {
	ledger.AssertConserved()
	protected := min64(ledger.Available, nonnegative(reserveFloor))
	segments := []allocationSegment{
		{ledger.Available - protected, "Available", "#047857", 12},
		{protected, "Protected reserve floor", "#b45309", 111},
		{ledger.Reserved, "Reserved", "#2563eb", 296},
		{ledger.Claimable, "Claimable", "#6d28d9", 396},
		{ledger.Paid, "Paid", "#475569", 502},
	}
	const barWidth = 552
	canvas := svg.NewCanvas(576, 65).WithViewBox(0, 0, 576, 65)
	canvas.Append(svg.NewRectangle(0, 0, 576, 65, "#f8fafc"),
		svg.NewRectangle(12, 12, barWidth, 20, "#e2e8f0"))
	position := 0
	total := int64(0)
	for _, segment := range segments {
		total += segment.amount
		end := scaledWidth(total, ledger.Funded, barWidth)
		if end > position {
			canvas.Append(svg.NewRectangle(12+position, 12, end-position, 20, segment.color))
		}
		position = end
		canvas.Append(svg.NewRectangle(segment.x, 43, 10, 10, segment.color),
			svgLabel(segment.x+16, 52, segment.label))
	}
	return canvas.Render("Allocation of " + MarkdownText(asset) +
		" across available funds, protected reserve floor, reserved funds, claims and payments")
}

type NamedLedger struct {
	Name   string
	Ledger Ledger
}

func EarmarkBarSVG(general Ledger, earmarks []NamedLedger, reserveFloor int64, asset string) string {
	general.AssertConserved()
	palette := []string{"#2563eb", "#7c3aed", "#0891b2", "#d97706", "#db2777", "#4f46e5", "#0d9488", "#ea580c"}
	protected := min64(general.Available, nonnegative(reserveFloor))
	segments := make([]earmarkSegment, 0, len(earmarks)+2)
	segments = append(segments, earmarkSegment{general.Available - protected, "General", "#047857"})
	if reserveFloor > 0 {
		segments = append(segments, earmarkSegment{protected, "Reserve floor", "#b45309"})
	}
	totalFree := general.Available
	for i, e := range earmarks {
		e.Ledger.AssertConserved()
		totalFree = Add(totalFree, e.Ledger.Available)
		segments = append(segments, earmarkSegment{e.Ledger.Available, e.Name, palette[i%len(palette)]})
	}
	const barWidth = 552
	const cols = 3
	rows := (len(segments) + cols - 1) / cols
	height := 44 + rows*18
	canvas := svg.NewCanvas(576, height).WithViewBox(0, 0, 576, height)
	canvas.Append(svg.NewRectangle(0, 0, 576, height, "#f8fafc"),
		svg.NewRectangle(12, 12, barWidth, 20, "#e2e8f0"))
	position := 0
	running := int64(0)
	for i, seg := range segments {
		running = Add(running, seg.amount)
		end := scaledWidth(running, totalFree, barWidth)
		if end > position {
			canvas.Append(svg.NewRectangle(12+position, 12, end-position, 20, seg.color))
		}
		position = end
		col := i % cols
		row := i / cols
		x := 12 + col*186
		y := 43 + row*18
		canvas.Append(svg.NewRectangle(x, y, 10, 10, seg.color),
			svgLabel(x+16, y+9, seg.label))
	}
	return canvas.Render("Free " + MarkdownText(asset) + " across general funds and lane earmarks")
}

func CapMeterSVG(label string, used, limit int64, colorHex, asset string, decimals int) string {
	RequireMemo(label)
	color := strings.TrimPrefix(colorHex, "#")
	if _, err := hex.DecodeString(color); err != nil || len(color) != 6 {
		color = "2563eb"
	}
	usedText, capText := formatQuantity(used, decimals), formatQuantity(limit, decimals)
	title := label + " · " + usedText + " / " + capText
	// Long realm denoms remain in the accessible label and the surrounding page.
	if len(asset) <= 24 {
		title += " " + asset
	}
	canvasWidth := 436
	if textWidth := len(title)*8 + 24; textWidth > canvasWidth {
		canvasWidth = textWidth
	}
	barWidth := canvasWidth - 24
	canvas := svg.NewCanvas(canvasWidth, 56).WithViewBox(0, 0, canvasWidth, 56)
	width := scaledWidth(nonnegative(min64(used, limit)), limit, barWidth)
	canvas.Append(svg.NewRectangle(0, 0, canvasWidth, 56, "#f8fafc"),
		svgLabel(12, 20, title),
		svg.NewRectangle(12, 31, barWidth, 13, "#e2e8f0"))
	if width > 0 {
		canvas.Append(svg.NewRectangle(12, 31, width, 13, "#"+color))
	}
	return canvas.Render(MarkdownText(label) + " · " + usedText + " of " + capText + " " + MarkdownText(asset) + " used")
}

func svgLabel(x, y int, text string) svgText {
	text = strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;").Replace(text)
	return svgText{x: x, y: y, text: text}
}

func scaledWidth(amount, total int64, width int) int {
	if total <= 0 {
		return 0
	}
	// Use a 128-bit product so large ledgers retain exact pixel boundaries.
	hi, lo := bits.Mul64(uint64(amount), uint64(width))
	pixels, _ := bits.Div64(hi, lo, uint64(total))
	return int(pixels)
}
