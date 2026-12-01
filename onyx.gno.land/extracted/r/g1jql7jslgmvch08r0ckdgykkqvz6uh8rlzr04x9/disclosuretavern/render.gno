package disclosuretavern

import (
	"strconv"
	"strings"
	"time"

	sanitize "gno.land/p/nt/markdown/sanitize/v0"
)

// Render renders the board. Paths (append after the realm URL with ":"):
//   ""              -> board (open reports)
//   "report/<id>"   -> report detail
//   "leaderboard"   -> researcher leaderboard
//   "howto"         -> how to play
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderBoard()
	}
	parts := strings.Split(path, "/")
	switch parts[0] {
	case "report":
		if len(parts) != 2 {
			return "# Disclosure Tavern\n\nUsage: append `:report/<id>` to the realm URL.\n"
		}
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return "# Disclosure Tavern\n\nInvalid report id: " + sanitize.InlineText(parts[1]) + "\n"
		}
		return renderReport(id)
	case "leaderboard":
		return renderLeaderboard()
	case "howto":
		return renderHowto()
	default:
		return renderBoard()
	}
}

// shortAddr shortens a bech32 address for display.
func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 18 {
		return s
	}
	return s[:10] + "…" + s[len(s)-6:]
}

// formatDuration renders seconds as "45s", "12m", "3h 20m" or "2d 5h".
func formatDuration(sec int64) string {
	if sec < 0 {
		return "—"
	}
	if sec < 60 {
		return strconv.FormatInt(sec, 10) + "s"
	}
	if sec < 3600 {
		return strconv.FormatInt(sec/60, 10) + "m"
	}
	if sec < 86400 {
		return strconv.FormatInt(sec/3600, 10) + "h " + strconv.FormatInt((sec%3600)/60, 10) + "m"
	}
	return strconv.FormatInt(sec/86400, 10) + "d " + strconv.FormatInt((sec%86400)/3600, 10) + "h"
}

// ago renders a unix timestamp as a relative duration.
func ago(unixSec int64) string {
	if unixSec <= 0 {
		return "—"
	}
	return formatDuration(time.Now().Unix()-unixSec) + " ago"
}

func renderBoard() string {
	st := Stats()
	out := "# 🍺 Disclosure Tavern\n\n"
	out += "Coordinated vulnerability disclosure, on-chain. Researchers commit a SHA-256 hash of their report — the vulnerability itself never goes on-chain. The keeper triages, validates, and pays bounties from the escrowed pot.\n\n"
	out += "**Bounty pot:** " + strconv.FormatInt(st.Pot, 10) + " ugnot"
	out += " · **Funded total:** " + strconv.FormatInt(st.TotalFunded, 10) + " ugnot"
	out += " · **Awarded total:** " + strconv.FormatInt(st.TotalAwarded, 10) + " ugnot\n\n"
	out += "**Reports:** " + strconv.Itoa(st.TotalReports) + " total"
	out += " · " + strconv.Itoa(st.OpenReports) + " open"
	out += " · " + strconv.Itoa(st.ValidatedTotal) + " validated"
	out += " · " + strconv.Itoa(st.DisclosedTotal) + " disclosed\n\n"
	if st.MedianTriage >= 0 {
		out += "**Median time to triage:** " + formatDuration(st.MedianTriage) + "\n\n"
	}
	out += "Pages: append `:report/<id>`, `:leaderboard` or `:howto` to the realm URL. "
	out += "Keeper: `" + keeper.String() + "`\n\n"
	out += "## Open reports\n\n"
	open := ListReports("")
	shown := 0
	out += "| ID | Title | Severity | Status | Reporter |\n"
	out += "|----|-------|----------|--------|----------|\n"
	for _, r := range open {
		if !r.Status.IsOpen() {
			continue
		}
		shown++
		out += "| " + strconv.Itoa(r.ID) + " | " + sanitize.InlineText(r.Title) +
			" | " + r.Severity.String() + " | " + r.Status.String() +
			" | " + shortAddr(r.Reporter) + " |\n"
	}
	if shown == 0 {
		out += "| — | No open reports yet. Be the first to submit one — see `:howto`. | | | |\n"
	}
	return out
}

func renderReport(id int) string {
	r, ok := reports[id]
	if !ok {
		return "# Disclosure Tavern\n\nReport #" + strconv.Itoa(id) + " not found.\n"
	}
	out := "# Report #" + strconv.Itoa(r.ID) + ": " + sanitize.InlineText(r.Title) + "\n\n"
	out += "| Field | Value |\n|-------|-------|\n"
	out += "| Status | **" + r.Status.String() + "** |\n"
	out += "| Severity | " + r.Severity.String() + " |\n"
	out += "| Scope | " + sanitize.InlineText(r.Scope) + " |\n"
	out += "| Reporter | `" + r.Reporter.String() + "` |\n"
	out += "| Submitted | " + ago(r.SubmittedAt) + " |\n"
	if d := r.TriageDuration(); d >= 0 {
		out += "| Time to triage | " + formatDuration(d) + " |\n"
	}
	if r.Awarded > 0 {
		out += "| Bounty awarded | " + strconv.FormatInt(r.Awarded, 10) + " ugnot |\n"
	}
	out += "\n**Report commitment (SHA-256 of the full off-chain report):**\n\n`" + r.ReportHash + "`\n\n"
	out += "Verify the hash yourself: `echo -n '<your report file>' | sha256sum` must match the commitment above. The report contents are never published on-chain.\n\n"
	out += "## History\n\n"
	out += "| Event | Note | When |\n|-------|------|------|\n"
	for _, h := range r.History {
		out += "| " + h.Status.String() + " | " + sanitize.InlineText(h.Note) + " | " + ago(h.At) + " |\n"
	}
	return out
}

func renderLeaderboard() string {
	board := Leaderboard()
	out := "# 🏆 Researcher Leaderboard\n\n"
	out += "Ranked by validated reports, then by bounty earned.\n\n"
	if len(board) == 0 {
		return out + "No validated reports yet.\n"
	}
	out += "| # | Researcher | Validated | Bounty earned |\n"
	out += "|---|------------|-----------|---------------|\n"
	for i, e := range board {
		out += "| " + strconv.Itoa(i+1) + " | `" + e.Reporter.String() + "` | " +
			strconv.Itoa(e.Validated) + " | " + strconv.FormatInt(e.Awarded, 10) + " ugnot |\n"
	}
	return out
}

func renderHowto() string {
	out := "# 🍺 How the Disclosure Tavern works\n\n"
	out += "## For researchers\n\n"
	out += "1. Write your full vulnerability report **off-chain** (a file on your machine).\n"
	out += "2. Commit its SHA-256 hash on-chain — the hash proves the report existed at this time, without leaking the vulnerability:\n\n"
	out += "```\n"
	out += "HASH=$(sha256sum report.md | cut -d' ' -f1)\n"
	out += "gnokey maketx call -pkgpath " + realmPath + " -func SubmitReport \\\n"
	out += "  -args \"SQL injection in login\" -args \"api.example.com\" -args High -args \"$HASH\" \\\n"
	out += "  -gas-fee 3000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n"
	out += "```\n\n"
	out += "3. The keeper triages your report. Statuses: Received → Triaged → Validated → Fixed → Disclosed.\n"
	out += "4. If it validates, the keeper awards a bounty from the pot. You can withdraw the report only while it is still Received.\n\n"
	out += "## For program owners\n\n"
	out += "- Fund the bounty pot (payable — the sent amount is the funding):\n\n"
	out += "```\n"
	out += "gnokey maketx call -pkgpath " + realmPath + " -func FundPot -send 1000000ugnot \\\n"
	out += "  -gas-fee 3000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n"
	out += "```\n\n"
	out += "- Triage, validate, fix and disclose with `Triage`, `Validate`, `MarkFixed`, `Disclose` (keeper only, each takes the report id and a note).\n"
	out += "- Pay a bounty with `AwardBounty` (keeper only, only for Validated reports, once per report).\n\n"
	out += "## Rules\n\n"
	out += "- Only the SHA-256 hash goes on-chain. Never paste vulnerability details into a transaction.\n"
	out += "- The keeper is `" + keeper.String() + "` (the realm deployer).\n"
	out += "- Test GNOT on Onyx has no real-world value.\n"
	return out
}
