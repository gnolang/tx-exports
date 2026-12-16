package casefile

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render is the public register of the case office.
//
//	""          totals and the latest cases
//	"case/<id>" one case, with links to its records
func Render(path string) string {
	if strings.HasPrefix(path, "case/") {
		return renderCase(strings.TrimPrefix(path, "case/"))
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Envydia Case Office: Public Register\n\n")
	b.WriteString("ARIA can rewrite any file at Envydia. She can't rewrite the chain.\n\n")
	b.WriteString("Cases opened: **" + strconv.Itoa(nextID) + "** · Solved: **" + strconv.Itoa(solved) +
		"** · Failed: **" + strconv.Itoa(failed) + "**\n\n")
	b.WriteString("Every answer is sealed here before the detective starts, and checked against the seal after they accuse. " +
		"Archive cases need no seal: the rule in `Accuse` judges them. [Play one in gnoweb](archive).\n\n")
	b.WriteString("## Latest cases\n\n")
	b.WriteString("| Case | Title | Detective | Clearance | Status |\n|---|---|---|---|---|\n")
	start := nextID - 20
	if start < 0 {
		start = 0
	}
	for n := nextID; n > start; n-- {
		id := "c" + strconv.Itoa(n)
		c, ok := GetCase(id)
		if !ok {
			continue
		}
		b.WriteString("| [" + id + "](/r/" + nsRel() + "casefile:case/" + id + ") | " + orDash(c.Title) + " | `" + shortAddr(c.Player.String()) +
			"` | " + strconv.Itoa(c.Level) + " | " + c.Status + " |\n")
	}
	return b.String()
}

func renderCase(id string) string {
	c, ok := GetCase(id)
	if !ok {
		return "# Case " + sanitize.InlineText(id) + "\n\nNo such case."
	}
	var b strings.Builder
	b.WriteString("# Case " + sanitize.InlineText(id) + ": " + orDash(c.Title) + "\n\n")
	b.WriteString("- Detective: `" + c.Player.String() + "`\n")
	b.WriteString("- Status: **" + c.Status + "**\n")
	if c.Archive {
		b.WriteString("- Archive case: judged on chain by `casefile.Accuse`, no seal and no operator. [Documents](/r/" + nsRel() + "archive:case/" + id + ")\n")
	} else {
		b.WriteString("- Seal: `" + orDash(c.Seal) + "`\n")
	}
	if c.Accused != "" {
		b.WriteString("- Accused: " + sanitize.InlineText(c.Accused) + ", pointing to trail entry #" + strconv.Itoa(c.Evidence) + "\n")
	}
	if c.Culprit != "" {
		b.WriteString("- Revealed answer: " + sanitize.InlineText(c.Culprit) + ", proved by trail entry #" + strconv.Itoa(c.KeySeq) + "\n")
		if !c.Archive {
			b.WriteString("- Check it yourself: `SealOf(\"" + strings.ReplaceAll(c.Culprit, "`", "") + "\", " + strconv.Itoa(c.KeySeq) + ", salt)` equals the seal above.\n")
		}
	}
	b.WriteString("\n[Read this case's records trail](/r/" + nsRel() + "records:case/" + id + ")\n")
	return b.String()
}

// nsRel is this realm's namespace without "gno.land/r/", e.g. "g1abc.../".
var nsRelCache string

func nsRel() string { return nsRelCache }

func orDash(s string) string {
	if s == "" {
		return "-"
	}
	return sanitize.InlineText(strings.ReplaceAll(s, "|", "/"))
}

func shortAddr(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "…" + a[len(a)-4:]
}
