package heistkit

import (
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Text escapes untrusted text for inline markdown. sanitize leaves "$" alone,
// which gnoweb would render as math, so it is escaped here too.
func Text(s string) string {
	return noMath(sanitize.InlineText(s))
}

// Cell escapes untrusted text for a table cell.
func Cell(s string) string {
	return noMath(sanitize.TableCell(s))
}

func noMath(s string) string {
	return strings.ReplaceAll(s, "$", `\$`)
}

// Code renders s as an inline code span.
func Code(s string) string {
	return sanitize.InlineCode(s)
}

// TxLink is a gnoweb transaction link ("$help" form) to call fn on a realm,
// with args given as alternating name, value pairs.
func TxLink(pkgPath, fn string, args ...string) string {
	q := WebPath(pkgPath) + "$help&func=" + url.QueryEscape(fn)
	for i := 0; i+1 < len(args); i += 2 {
		q += "&" + url.QueryEscape(args[i]) + "=" + url.QueryEscape(args[i+1])
	}
	return q
}

// Button renders a gnoweb button. Both attributes are HTML-escaped.
func Button(label, href string) string {
	return `<gno-button href="` + sanitize.HTMLEscape(href) + `" label="` + sanitize.HTMLEscape(label) + `" />`
}

// SourceLink links to a realm file's source view.
func SourceLink(pkgPath, file string) string {
	return WebPath(pkgPath) + "$source&file=" + url.QueryEscape(file)
}

// Hints renders a hint ladder: hints[0..n) unlocked up to `shown` (1-based),
// the rest as links to /hint/<n>.
// TRUSTED: hint text is realm-authored markdown only.
func Hints(pkgPath string, hints []string, shown int) string {
	var b strings.Builder
	b.WriteString("## Hints\n\n")
	for i, h := range hints {
		n := strconv.Itoa(i + 1)
		if i < shown {
			b.WriteString(n + ". " + h + "\n")
			continue
		}
		b.WriteString(n + ". [Blow out candle " + n + "](" + WebPath(pkgPath) + ":hint/" + n + ")\n")
	}
	return b.String()
}

// Ugnot formats an ugnot amount as GNOT with six decimals.
func Ugnot(amount int64) string {
	neg := amount < 0
	if neg {
		amount = -amount
	}
	frac := strconv.FormatInt(amount%1_000_000, 10)
	for len(frac) < 6 {
		frac = "0" + frac
	}
	s := strconv.FormatInt(amount/1_000_000, 10) + "." + frac + " GNOT"
	if neg {
		return "-" + s
	}
	return s
}
