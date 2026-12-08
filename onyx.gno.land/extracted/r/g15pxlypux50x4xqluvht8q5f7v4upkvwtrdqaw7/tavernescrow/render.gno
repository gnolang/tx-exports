package tavernescrow

import (
	"strconv"
	"strings"
	"time"
)

// maxListItems bounds how many escrows the home page lists (newest first).
const maxListItems = 20

// Render is the realm's built-in frontend: gnoweb renders this Markdown
// in the browser. Render("") lists recent escrows; Render("<id>") shows
// one escrow in detail.
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(escrows) {
		return "# Tavern Escrow\n\nEscrow not found: " + sanitize(path) + "\n\n[Back to list](/r/" + realmPath() + ")\n"
	}
	return renderDetail(id)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Tavern Escrow\n\n")
	b.WriteString("Milestone escrow on Gno.land: a payer locks ugnot for a piece of work, ")
	b.WriteString("the payee marks it done, the payer releases the funds. Either side can ")
	b.WriteString("dispute; a neutral arbiter then splits the pot. If the payee never ")
	b.WriteString("delivers before the deadline, the payer reclaims the funds.\n\n")

	total := len(escrows)
	b.WriteString("**" + strconv.Itoa(total) + "** escrow(s) created so far.\n\n")
	if total == 0 {
		b.WriteString("_No escrows yet. Create the first one below._\n\n")
	} else {
		b.WriteString("| ID | Title | Amount | Status | Payer | Payee | Deadline (UTC) |\n")
		b.WriteString("|---|---|---|---|---|---|---|\n")
		shown := 0
		for i := total - 1; i >= 0 && shown < maxListItems; i-- {
			e := escrows[i]
			id := i + 1
			b.WriteString("| [" + strconv.Itoa(id) + "](/r/" + realmPath() + ":" + strconv.Itoa(id) + ")")
			b.WriteString(" | " + sanitize(e.title))
			b.WriteString(" | " + strconv.FormatInt(e.amount, 10) + "ugnot")
			b.WriteString(" | " + e.status.String())
			b.WriteString(" | `" + shortAddr(e.payer) + "`")
			b.WriteString(" | `" + shortAddr(e.payee) + "`")
			b.WriteString(" | " + e.deadline.UTC().Format("2006-01-02 15:04") + " |\n")
			shown++
		}
		if total > shown {
			b.WriteString("\n_Showing the " + strconv.Itoa(shown) + " most recent. Open `/r/" + realmPath() + ":<id>` for any escrow._\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## How to use\n\n")
	b.WriteString("With `gnokey` (replace the realm path and addresses):\n\n")
	b.WriteString("```sh\n")
	b.WriteString("# 1. Payer locks 1,000,000ugnot (1 GNOT) for the payee,\n")
	b.WriteString("#    arbitrated by a neutral third address, 7-day deadline.\n")
	b.WriteString("gnokey maketx call -pkgpath \"gno.land/r/" + realmPath() + "\" \\\n")
	b.WriteString("  -func CreateEscrow -send 1000000ugnot \\\n")
	b.WriteString("  -args <payee-address> -args <arbiter-address> \\\n")
	b.WriteString("  -args \"Logo design, first draft\" -args 604800 \\\n")
	b.WriteString("  -gas-fee 2000ugnot -gas-wanted 2000000 \\\n")
	b.WriteString("  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <payer-key>\n\n")
	b.WriteString("# 2. Payee marks the work done (escrow id 1).\n")
	b.WriteString("gnokey maketx call -pkgpath \"gno.land/r/" + realmPath() + "\" -func MarkDone -args 1 ... <payee-key>\n\n")
	b.WriteString("# 3. Payer releases the funds.\n")
	b.WriteString("gnokey maketx call -pkgpath \"gno.land/r/" + realmPath() + "\" -func Release -args 1 ... <payer-key>\n")
	b.WriteString("```\n\n")
	b.WriteString("Other entry points: `Dispute(id)` (payer or payee), ")
	b.WriteString("`Resolve(id, payeePercent)` (arbiter only), ")
	b.WriteString("`RefundTimeout(id)` (anyone, after the deadline, open escrows only).\n")
	return b.String()
}

func renderDetail(id int) string {
	e := escrows[id-1]
	var b strings.Builder
	b.WriteString("# Escrow #" + strconv.Itoa(id) + ": " + sanitize(e.title) + "\n\n")
	b.WriteString("- **Status:** " + e.status.String() + "\n")
	b.WriteString("- **Amount:** " + strconv.FormatInt(e.amount, 10) + "ugnot\n")
	b.WriteString("- **Payer:** `" + e.payer.String() + "`\n")
	b.WriteString("- **Payee:** `" + e.payee.String() + "`\n")
	b.WriteString("- **Arbiter:** `" + e.arbiter.String() + "`\n")
	b.WriteString("- **Deadline:** " + e.deadline.UTC().Format("2006-01-02 15:04:05") + " UTC")
	remaining := e.deadline.Unix() - time.Now().Unix()
	if remaining > 0 {
		b.WriteString(" (in " + humanDuration(remaining) + ")")
	} else if e.status == StatusOpen {
		b.WriteString(" (passed — refundable via `RefundTimeout`)")
	} else {
		b.WriteString(" (passed)")
	}
	b.WriteString("\n")
	if e.status == StatusResolved {
		b.WriteString("- **Arbiter split:** " + strconv.Itoa(e.payeePercent) + "% to payee, " +
			strconv.Itoa(100-e.payeePercent) + "% back to payer\n")
	}
	b.WriteString("\n[Back to list](/r/" + realmPath() + ")\n")
	return b.String()
}

// realmPath is this realm's path without the gno.land/r/ prefix, for
// building gnoweb links. Kept in sync with gnomod.toml by hand; the
// deploy step (Fase 2) verifies it against the live realm.
func realmPath() string {
	return "g15pxlypux50x4xqluvht8q5f7v4upkvwtrdqaw7/tavernescrow"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 13 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func humanDuration(seconds int64) string {
	if seconds < 60 {
		return strconv.FormatInt(seconds, 10) + "s"
	}
	if seconds < 3600 {
		return strconv.FormatInt(seconds/60, 10) + "m"
	}
	if seconds < 86400 {
		return strconv.FormatInt(seconds/3600, 10) + "h"
	}
	return strconv.FormatInt(seconds/86400, 10) + "d"
}

// sanitize strips Markdown-significant characters from user-supplied
// text so a title cannot inject links, headings or table breaks into
// the rendered page. Deliberately dependency-free: this realm imports
// only the standard library, so deployment never waits on another
// package being present on-chain.
func sanitize(s string) string {
	r := strings.NewReplacer(
		"\\", " ",
		"`", "'",
		"*", " ",
		"_", " ",
		"[", "(",
		"]", ")",
		"<", "(",
		">", ")",
		"|", "/",
		"#", " ",
		"\n", " ",
		"\r", " ",
	)
	return strings.TrimSpace(r.Replace(s))
}
