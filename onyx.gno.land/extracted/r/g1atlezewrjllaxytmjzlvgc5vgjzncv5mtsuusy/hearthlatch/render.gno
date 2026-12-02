package hearthlatch

import (
	"strconv"
	"strings"
	"time"
)

// Render is the gnoweb UI and the agent-readable surface.
//
// Paths:
//
//	""              home board
//	open            open pacts
//	live            claimed, submitted, or disputed
//	settled         paid or refunded
//	pact/{id}       pact detail
//	pact/{id}/agent machine-readable pact
//	u/{address}     reputation profile
//	help            how to use the realm
//	agent           compact index
//	stats           headline numbers
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "open":
		return renderList("Open pacts", isOpen)
	case path == "live":
		return renderList("Live pacts", isLive)
	case path == "settled":
		return renderList("Settled pacts", isSettled)
	case path == "help":
		return renderHelp()
	case path == "agent":
		return renderAgentIndex()
	case path == "stats":
		return renderStats()
	case strings.HasPrefix(path, "pact/"):
		rest := strings.TrimPrefix(path, "pact/")
		if strings.HasSuffix(rest, "/agent") {
			id, ok := parseID(strings.TrimSuffix(rest, "/agent"))
			if !ok {
				return "# Not found\n\nUnknown pact.\n"
			}
			return renderPactAgent(id)
		}
		id, ok := parseID(rest)
		if !ok {
			return "# Not found\n\nUnknown pact.\n"
		}
		return renderPact(id)
	case strings.HasPrefix(path, "u/"):
		addr := address(strings.TrimPrefix(path, "u/"))
		if !addr.IsValid() {
			return "# Not found\n\nInvalid address.\n"
		}
		return renderProfile(addr)
	default:
		return "# Not found\n\nTry the [board](" + link("") + ") or [help](" + link("help") + ").\n"
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Hearthlatch\n\n")
	b.WriteString("**Latch payment to proof.** A public micro-bounty escrow on this chain: lock ugnot, name a brief, and release the reward only after a delivery is accepted, a referee decides, or a review window lapses unchallenged.\n\n")
	b.WriteString(nav())
	b.WriteString("\n")
	b.WriteString(renderStatsBody())
	b.WriteString("\n## Open now\n\n")
	b.WriteString(pactTable(isOpen, 8))
	b.WriteString("\n## Recently settled\n\n")
	b.WriteString(pactTable(isSettled, 5))
	b.WriteString("\n---\n\n")
	b.WriteString("_Hearthlatch is an independent community project. It is not affiliated with or endorsed by Gno.land._\n")
	return b.String()
}

func renderList(title string, keep func(*Pact) bool) string {
	var b strings.Builder
	b.WriteString("# " + title + "\n\n")
	b.WriteString(nav())
	b.WriteString("\n")
	b.WriteString(pactTable(keep, 0))
	return b.String()
}

func renderPact(id int) string {
	p, ok := pacts[id]
	if !ok {
		return "# Not found\n\nNo pact with that id.\n"
	}
	var b strings.Builder
	b.WriteString("# Pact #" + itoa(p.ID) + " — " + oneLine(p.Title) + "\n\n")
	b.WriteString(nav())
	b.WriteString("\n")
	b.WriteString("| Field | Value |\n| --- | --- |\n")
	b.WriteString("| Status | **" + statusName(p.Status) + "** |\n")
	b.WriteString("| Poster | " + addrLink(p.Poster) + " |\n")
	if p.Solver != address("") {
		b.WriteString("| Solver | " + addrLink(p.Solver) + " |\n")
	} else {
		b.WriteString("| Solver | _unawarded_ |\n")
	}
	b.WriteString("| Reward | `" + ugnot(p.Reward) + "` |\n")
	b.WriteString("| Required bond | `" + ugnot(p.BondRequired) + "` |\n")
	b.WriteString("| Mode | " + modeName(p.Mode) + " |\n")
	if p.Category != "" {
		b.WriteString("| Category | " + oneLine(p.Category) + " |\n")
	}
	if p.Tags != "" {
		b.WriteString("| Tags | " + oneLine(p.Tags) + " |\n")
	}
	b.WriteString("| Deadline | " + ts(p.Deadline) + " |\n")
	b.WriteString("| Review window | " + strconv.FormatInt(p.ReviewSecs, 10) + "s |\n")
	if p.Referee != address("") {
		b.WriteString("| Referee | " + addrLink(p.Referee) + " |\n")
	} else {
		b.WriteString("| Referee | _none (silent review auto-finalizes)_ |\n")
	}
	b.WriteString("| Created | " + ts(p.CreatedAt) + " |\n")
	if p.AwardedAt > 0 {
		b.WriteString("| Awarded | " + ts(p.AwardedAt) + " |\n")
	}
	if p.SubmittedAt > 0 {
		b.WriteString("| Submitted | " + ts(p.SubmittedAt) + " |\n")
		b.WriteString("| Review ends | " + ts(p.SubmittedAt+p.ReviewSecs) + " |\n")
	}
	if p.SettledAt > 0 {
		b.WriteString("| Settled | " + ts(p.SettledAt) + " (" + oneLine(p.Settlement) + ") |\n")
	}
	b.WriteString("\n## Brief\n\n")
	b.WriteString(block(p.Brief))
	b.WriteString("\n")
	if p.ProofURI != "" {
		b.WriteString("## Proof\n\n")
		b.WriteString("- URI: " + oneLine(p.ProofURI) + "\n")
		if p.ProofHash != "" {
			b.WriteString("- Hash: `" + oneLine(p.ProofHash) + "`\n")
		}
		if p.ProofNotes != "" {
			b.WriteString("\n" + block(p.ProofNotes) + "\n")
		}
		b.WriteString("\n")
	}
	if p.RejectReason != "" {
		b.WriteString("## Rejection\n\n")
		b.WriteString(block(p.RejectReason))
		b.WriteString("\n")
	}
	if p.DecisionNote != "" {
		b.WriteString("## Referee note\n\n")
		b.WriteString(block(p.DecisionNote))
		b.WriteString("\n")
	}
	b.WriteString("## Applications\n\n")
	if len(p.Apps) == 0 {
		b.WriteString("_No applications yet._\n\n")
	} else {
		b.WriteString("| Solver | Bond | Pitch | State |\n| --- | --- | --- | --- |\n")
		for _, app := range p.Apps {
			state := "active"
			if app.Withdrawn {
				state = "withdrawn"
			} else if app.RefundedAt != 0 {
				state = "bond-returned"
			} else if p.Solver == app.Solver && p.Status != StatusOpen {
				state = "awarded"
			}
			b.WriteString("| " + addrLink(app.Solver) + " | `" + ugnot(app.Bond) + "` | " + oneLine(app.Pitch) + " | " + state + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("## Next steps\n\n")
	b.WriteString(nextSteps(p))
	b.WriteString("\n[Agent view](" + link("pact/"+itoa(p.ID)+"/agent") + ")\n")
	return b.String()
}

func renderPactAgent(id int) string {
	p, ok := pacts[id]
	if !ok {
		return "error: not found\n"
	}
	var b strings.Builder
	writeKV(&b, "id", itoa(p.ID))
	writeKV(&b, "status", statusName(p.Status))
	writeKV(&b, "title", p.Title)
	writeKV(&b, "poster", p.Poster.String())
	writeKV(&b, "solver", p.Solver.String())
	writeKV(&b, "reward_ugnot", itoa64(p.Reward))
	writeKV(&b, "bond_ugnot", itoa64(p.BondRequired))
	writeKV(&b, "mode", modeName(p.Mode))
	writeKV(&b, "category", p.Category)
	writeKV(&b, "tags", p.Tags)
	writeKV(&b, "deadline_unix", itoa64(p.Deadline))
	writeKV(&b, "review_secs", itoa64(p.ReviewSecs))
	writeKV(&b, "referee", p.Referee.String())
	writeKV(&b, "created_unix", itoa64(p.CreatedAt))
	writeKV(&b, "awarded_unix", itoa64(p.AwardedAt))
	writeKV(&b, "submitted_unix", itoa64(p.SubmittedAt))
	writeKV(&b, "settled_unix", itoa64(p.SettledAt))
	writeKV(&b, "settlement", p.Settlement)
	writeKV(&b, "proof_uri", p.ProofURI)
	writeKV(&b, "proof_hash", p.ProofHash)
	writeKV(&b, "active_apps", itoa(countActiveApps(p)))
	writeKV(&b, "pkg", pkgPath)
	return b.String()
}

func renderAgentIndex() string {
	var b strings.Builder
	writeKV(&b, "realm", "Hearthlatch")
	writeKV(&b, "pkg", pkgPath)
	writeKV(&b, "pact_count", itoa(len(order)))
	writeKV(&b, "escrowed_ugnot", itoa64(escrowed))
	writeKV(&b, "next_id", itoa(nextID))
	b.WriteString("pacts:\n")
	// newest first
	for i := len(order) - 1; i >= 0; i-- {
		p := pacts[order[i]]
		b.WriteString("- id=" + itoa(p.ID) +
			" status=" + statusName(p.Status) +
			" reward=" + itoa64(p.Reward) +
			" deadline=" + itoa64(p.Deadline) +
			" title=" + oneLine(p.Title) + "\n")
	}
	return b.String()
}

func renderStats() string {
	return "# Stats\n\n" + nav() + "\n" + renderStatsBody()
}

func renderStatsBody() string {
	open, live, paid, refunded := 0, 0, 0, 0
	var volume int64
	for _, id := range order {
		p := pacts[id]
		volume += p.Reward
		switch p.Status {
		case StatusOpen:
			open++
		case StatusClaimed, StatusSubmitted, StatusDisputed:
			live++
		case StatusPaid:
			paid++
		case StatusRefunded:
			refunded++
		}
	}
	var b strings.Builder
	b.WriteString("| | |\n| --- | --- |\n")
	b.WriteString("| Pacts | " + itoa(len(order)) + " |\n")
	b.WriteString("| Open / live / paid / refunded | " + itoa(open) + " / " + itoa(live) + " / " + itoa(paid) + " / " + itoa(refunded) + " |\n")
	b.WriteString("| Reward volume | `" + ugnot(volume) + "` |\n")
	b.WriteString("| Currently escrowed | `" + ugnot(escrowed) + "` |\n")
	return b.String()
}

func renderProfile(addr address) string {
	pr := profile(addr)
	var b strings.Builder
	b.WriteString("# " + addr.String() + "\n\n")
	b.WriteString(nav())
	b.WriteString("\n")
	b.WriteString("| | |\n| --- | --- |\n")
	b.WriteString("| Posted | " + itoa(pr.Posted) + " |\n")
	b.WriteString("| Applied | " + itoa(pr.Applied) + " |\n")
	b.WriteString("| Solved | " + itoa(pr.Solved) + " |\n")
	b.WriteString("| Disputed | " + itoa(pr.Disputed) + " |\n")
	b.WriteString("| Volume posted | `" + ugnot(pr.VolumePosted) + "` |\n")
	b.WriteString("| Volume earned | `" + ugnot(pr.VolumeEarned) + "` |\n")
	b.WriteString("| Bond returned | `" + ugnot(pr.BondReturned) + "` |\n")
	b.WriteString("| Bond slashed | `" + ugnot(pr.BondSlashed) + "` |\n")
	b.WriteString("\n## Pacts\n\n")
	b.WriteString(pactTable(func(p *Pact) bool {
		if p.Poster == addr || p.Solver == addr {
			return true
		}
		for _, app := range p.Apps {
			if app.Solver == addr {
				return true
			}
		}
		return false
	}, 0))
	return b.String()
}

func renderHelp() string {
	root := webRoot()
	return `# How Hearthlatch works

` + nav() + `

Hearthlatch is an escrowed micro-bounty board. The poster locks a reward in this realm. A solver locks a bond, delivers a proof, and is paid only when the poster accepts, a named referee rules in their favour, or the review window ends in silence.

## Lifecycle

1. **Post** a pact, attaching at least ` + ugnot(minReward) + ` as the reward. Set a deadline (at least one hour out) and a review window (at least ten minutes). Optionally name a referee and choose first-come mode.
2. **Apply** with a pitch, attaching the required bond (5% of the reward, at least ` + ugnot(minBond) + `). Withdraw freely while the pact is still open. In first-come mode the first valid application is awarded automatically.
3. The poster **Award**s one applicant (manual mode). Other bonds are returned immediately.
4. The solver **SubmitProof**s a URI, optional hash, and notes before the deadline.
5. The poster **Accept**s (reward + bond go to the solver) or **Reject**s. With a referee, reject opens a dispute; without one, the reward is refunded and the bond is returned.
6. If the poster stays silent, anyone may **Finalize** after the review window and the solver is paid.
7. A referee **Decide**s a dispute. A referee no-show can be **TimeoutDispute**d after twice the review window (refund + bond returned).
8. Missed deadlines: **Expire** an open pact; **Lapse** a claimed pact with no proof (half the bond goes to the poster). The poster may **Reopen**; the solver may **GiveUp** (half the bond to the poster).

Every funding call must be a direct user transaction (` + "`maketx call`" + `) with ugnot attached. The amount attached to Post is the reward (it must meet the minimum). Apply refunds any bond overpayment in the same transaction. Cross-realm calls cannot post or apply on someone else's behalf.

## Call with gnokey

Replace ` + "`$PKG`" + ` with ` + "`" + pkgPath + "`" + ` and point ` + "`-remote`" + ` / ` + "`-chainid`" + ` at the network you are using.

` + "```" + `
# Post a manual-award pact (review window 1 hour, deadline 3 days out)
DEADLINE=$(date -d '+3 days' +%s)
gnokey maketx call -pkgpath $PKG -func Post \
  -args "Write a Render() typography pass" \
  -args "Polish headings, tables and help copy." \
  -args "docs" -args "ui,markdown" \
  -args $DEADLINE -args 3600 \
  -args "g1..." -args 0 \
  -send 1000000ugnot \
  -gas-fee 200000ugnot -gas-wanted 5000000 \
  -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <key>

# Apply (bond is 5% of the reward)
gnokey maketx call -pkgpath $PKG -func Apply \
  -args 1 -args "I will ship a clean typography pass today." \
  -send 50000ugnot \
  -gas-fee 200000ugnot -gas-wanted 5000000 \
  -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <key>
` + "```" + `

Read-only queries do not cost gas:

` + "```" + `
gnokey query vm/qrender -data "$PKG:" -remote https://rpc.onyx.testnets.gno.land:443
gnokey query vm/qrender -data "$PKG:pact/1" -remote https://rpc.onyx.testnets.gno.land:443
gnokey query vm/qrender -data "$PKG:agent" -remote https://rpc.onyx.testnets.gno.land:443
` + "```" + `

Stable gnoweb paths: ` + root + `, ` + root + `:open, ` + root + `:pact/{id}, ` + root + `:u/{address}, ` + root + `:help, ` + root + `:agent.

## Agent surface

` + link("agent") + ` lists every pact as a compact line. ` + link("pact/1/agent") + ` is a key-value record for a single pact (id, status, reward, deadlines, proof, settlement). All state changes also emit chain events (` + "`PactPosted`" + `, ` + "`PactApplied`" + `, ` + "`PactAwarded`" + `, ` + "`ProofSubmitted`" + `, ` + "`PactPaid`" + `, ` + "`PactRefunded`" + `, ` + "`PactDisputed`" + `, ` + "`PactLapsed`" + `, ` + "`PactReopened`" + `, ` + "`SolverGaveUp`" + `, ` + "`AppWithdrawn`" + `).
`
}

func nextSteps(p *Pact) string {
	switch p.Status {
	case StatusOpen:
		if time.Now().Unix() >= p.Deadline {
			return "- Deadline has passed. Anyone may call `Expire`.\n"
		}
		if p.Mode == ModeFirstCome {
			return "- Solvers may `Apply` with the required bond; the first valid application is awarded.\n- The poster may `Cancel` while it is still unawarded.\n"
		}
		return "- Solvers may `Apply` with the required bond.\n- The poster may `Award` an applicant, or `Cancel` the pact.\n"
	case StatusClaimed:
		if time.Now().Unix() >= p.Deadline {
			return "- Delivery deadline has passed. Anyone may call `Lapse` (half the bond goes to the poster).\n"
		}
		return "- The awarded solver should `SubmitProof` before the deadline, or `GiveUp` (half the bond goes to the poster).\n- The poster may `Reopen` to return the bond and look for another solver.\n"
	case StatusSubmitted:
		if time.Now().Unix() >= p.SubmittedAt+p.ReviewSecs {
			return "- Review window has ended. Anyone may call `Finalize` to pay the solver, unless the poster already accepted or rejected.\n"
		}
		return "- The poster may `Accept` (pay the solver) or `Reject`.\n- If the poster stays silent, anyone may `Finalize` after the review window.\n"
	case StatusDisputed:
		return "- The named referee should `Decide(id, release, note)`.\n- If they do not, anyone may `TimeoutDispute` after twice the review window.\n"
	case StatusPaid:
		return "- Settled: the solver was paid. Settlement reason: `" + oneLine(p.Settlement) + "`.\n"
	case StatusRefunded:
		return "- Settled: the reward was returned to the poster. Settlement reason: `" + oneLine(p.Settlement) + "`.\n"
	default:
		return ""
	}
}

func pactTable(keep func(*Pact) bool, limit int) string {
	rows := 0
	var b strings.Builder
	b.WriteString("| # | Title | Reward | Status | Deadline | Poster |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	for i := len(order) - 1; i >= 0; i-- {
		p := pacts[order[i]]
		if !keep(p) {
			continue
		}
		b.WriteString("| [" + itoa(p.ID) + "](" + link("pact/"+itoa(p.ID)) + ") | " +
			oneLine(p.Title) + " | `" + ugnot(p.Reward) + "` | " +
			statusName(p.Status) + " | " + ts(p.Deadline) + " | " +
			addrLink(p.Poster) + " |\n")
		rows++
		if limit > 0 && rows >= limit {
			break
		}
	}
	if rows == 0 {
		return "_None yet._\n"
	}
	return b.String()
}

func nav() string {
	return "[Board](" + link("") + ") · [Open](" + link("open") + ") · [Live](" + link("live") + ") · [Settled](" + link("settled") + ") · [Stats](" + link("stats") + ") · [Agents](" + link("agent") + ") · [Help](" + link("help") + ")\n"
}

func link(path string) string {
	root := webRoot()
	if path == "" {
		return root
	}
	return root + ":" + path
}

func webRoot() string {
	return strings.TrimPrefix(pkgPath, "gno.land")
}

func addrLink(addr address) string {
	if addr == address("") {
		return "_"
	}
	s := addr.String()
	return "[" + shortAddr(s) + "](" + link("u/"+s) + ")"
}

func shortAddr(s string) string {
	if len(s) <= 16 {
		return s
	}
	return s[:8] + "…" + s[len(s)-6:]
}

func ugnot(n int64) string {
	return itoa64(n) + "ugnot"
}

func ts(unix int64) string {
	if unix <= 0 {
		return "—"
	}
	return time.Unix(unix, 0).UTC().Format(time.RFC3339)
}

func oneLine(s string) string {
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "`", "'")
	s = strings.TrimSpace(s)
	if s == "" {
		return "_"
	}
	return s
}

func block(s string) string {
	s = strings.ReplaceAll(s, "```", "'''")
	return "```\n" + s + "\n```\n"
}

func parseID(s string) (int, bool) {
	s = strings.TrimSpace(s)
	n, err := strconv.Atoi(s)
	if err != nil || n <= 0 {
		return 0, false
	}
	return n, true
}

func writeKV(b *strings.Builder, k, v string) {
	b.WriteString(k)
	b.WriteString(": ")
	b.WriteString(strings.ReplaceAll(v, "\n", " "))
	b.WriteString("\n")
}

func modeName(m int) string {
	if m == ModeFirstCome {
		return "first-come"
	}
	return "award"
}

func isOpen(p *Pact) bool { return p.Status == StatusOpen }
func isLive(p *Pact) bool {
	return p.Status == StatusClaimed || p.Status == StatusSubmitted || p.Status == StatusDisputed
}
func isSettled(p *Pact) bool {
	return p.Status == StatusPaid || p.Status == StatusRefunded
}
