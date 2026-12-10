package milestonevault

import (
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-khanglvm001/escrow/v0"
)

const (
	pageSize      = 20
	userScanLimit = 200
)

// Render serves the gnoweb pages:
//
//	""            dashboard with totals and the latest vaults
//	"open", "active", "closed"   dashboard filtered by state
//	"v/<id>"      one vault: milestones, votes, audit and actions
//	"u/<addr>"    vaults where the address is funder, builder or reviewer
//	"guide"       how it works and gnokey commands
//	"json", "json/v/<id>"  machine-readable state for the CLI and web page
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if i := strings.Index(path, "?"); i >= 0 {
		path = path[:i]
	}
	switch {
	case path == "" || path == "open" || path == "active" || path == "closed":
		return renderHome(path)
	case path == "guide":
		return renderGuide()
	case strings.HasPrefix(path, "v/"):
		id, err := strconv.Atoi(path[2:])
		if v, ok := getVault(id); err == nil && ok {
			return renderVault(v)
		}
		return "# Vault not found\n\n[Back to all vaults](" + base() + ")\n"
	case strings.HasPrefix(path, "u/"):
		return renderUser(address(path[2:]))
	case path == "json":
		return jsonAll()
	case strings.HasPrefix(path, "json/v/"):
		id, err := strconv.Atoi(path[7:])
		if v, ok := getVault(id); err == nil && ok {
			return jsonVault(v)
		}
		return `{"error":"vault not found"}`
	}
	return "# Page not found\n\n[Back to all vaults](" + base() + ")\n"
}

// base is the gnoweb path of this realm, e.g. "/r/nym-khanglvm001/milestonevault".
func base() string {
	return strings.TrimPrefix(selfPath, runtime.ChainDomain())
}

func tx(fn string, args ...string) string { return txlink.Realm(selfPath).Call(fn, args...) }

func link(sub string) string { return base() + ":" + sub }

func renderHome(filter string) string {
	var b strings.Builder
	b.WriteString("# MilestoneVault\n\n")
	b.WriteString("Milestone escrow for grants, bounties and freelance work. The funder locks the full budget up front, and each payout moves only when a quorum of reviewers approves the delivered milestone.\n\n")

	b.WriteString("| Locked now | Paid to builders | Refunded | Vaults |\n|---:|---:|---:|---:|\n")
	b.WriteString("| " + escrow.FormatGNOT(Escrowed()) + " | " + escrow.FormatGNOT(released) + " | " +
		escrow.FormatGNOT(refunded) + " | " + strconv.Itoa(vaults.Size()) + " |\n\n")

	b.WriteString(`<gno-button href="` + createLink() + `" label="Create a vault" />` + "\n")
	b.WriteString(`<gno-button href="` + link("guide") + `" label="How it works" variant="outline" />` + "\n\n")

	b.WriteString("## Vaults\n\n")
	tabs := []struct{ key, label string }{{"", "All"}, {"open", "Open"}, {"active", "Active"}, {"closed", "Closed"}}
	for i, tab := range tabs {
		if i > 0 {
			b.WriteString(" · ")
		}
		if tab.key == filter {
			b.WriteString("**" + tab.label + "**")
		} else if tab.key == "" {
			b.WriteString("[" + tab.label + "](" + base() + ")")
		} else {
			b.WriteString("[" + tab.label + "](" + link(tab.key) + ")")
		}
	}
	b.WriteString("\n\n")

	rows := 0
	now := time.Now()
	var tb strings.Builder
	tb.WriteString("| Vault | Escrowed | Progress | State | Deadline |\n|---|---:|---|---|---|\n")
	vaults.ReverseIterate("", "", func(_ string, raw any) bool {
		v := raw.(*escrow.Vault)
		if !matches(v, filter) {
			return false
		}
		tb.WriteString(summaryRow(v, now))
		rows++
		return rows >= pageSize
	})
	if rows == 0 {
		b.WriteString("No vaults here yet. Create the first one with the button above.\n")
	} else {
		b.WriteString(tb.String())
		if rows >= pageSize {
			b.WriteString("\nShowing the latest " + strconv.Itoa(pageSize) + ". Older vaults stay reachable at `" + link("v/<id>") + "`.\n")
		}
	}
	b.WriteString("\n---\n\nLook up your own vaults and pending reviews: `" + link("u/<your g1 address>") + "`\n")
	return b.String()
}

func matches(v *escrow.Vault, filter string) bool {
	switch filter {
	case "open":
		return v.Status == escrow.VaultOpen
	case "active":
		return v.Status == escrow.VaultActive
	case "closed":
		return v.Status.IsClosed()
	}
	return true
}

func summaryRow(v *escrow.Vault, now time.Time) string {
	deadline := escrow.FormatRemaining(v.Deadline, now)
	if v.Status.IsClosed() {
		deadline = "closed " + v.ClosedAt.UTC().Format("2006-01-02")
	}
	return "| [#" + strconv.Itoa(v.ID) + " " + escrow.SafeCell(v.Title) + "](" + link("v/"+strconv.Itoa(v.ID)) + ") | " +
		escrow.FormatGNOT(v.Escrowed()) + " | `" + escrow.ProgressBar(v.Released, v.Total, 10) + "` " +
		strconv.Itoa(v.ReleasedCount()) + "/" + strconv.Itoa(len(v.Milestones)) + " | " +
		v.Status.Badge() + " | " + deadline + " |\n"
}

func renderVault(v *escrow.Vault) string {
	now := time.Now()
	id := strconv.Itoa(v.ID)
	var b strings.Builder

	b.WriteString("[All vaults](" + base() + ") / Vault #" + id + "\n\n")
	b.WriteString("# " + escrow.SafeText(v.Title) + "\n\n")
	b.WriteString(v.Status.Badge() + " · " + escrow.FormatGNOT(v.Total) + " · ")
	if v.Status.IsClosed() {
		b.WriteString("closed " + v.ClosedAt.UTC().Format("2006-01-02 15:04 UTC"))
	} else {
		b.WriteString(escrow.FormatRemaining(v.Deadline, now) + " (deadline " + v.Deadline.UTC().Format("2006-01-02 15:04 UTC") + ")")
	}
	b.WriteString("\n\n")

	b.WriteString("**Paid out** `" + escrow.ProgressBar(v.Released, v.Total, 20) + "` · " +
		strconv.Itoa(v.ReleasedCount()) + " of " + strconv.Itoa(len(v.Milestones)) + " milestones\n\n")
	b.WriteString(escrow.Track(v) + "\n\n")

	b.WriteString(renderActions(v, now))

	b.WriteString("## Milestones\n\n")
	cur := v.CurrentIndex()
	for i, m := range v.Milestones {
		n := strconv.Itoa(i + 1)
		b.WriteString("### " + n + ". " + escrow.SafeText(m.Title) + "\n\n")
		b.WriteString(m.Status.Badge() + " · " + escrow.FormatGNOT(m.Amount))
		if m.Round > 1 {
			b.WriteString(" · round " + strconv.Itoa(m.Round))
		}
		if i == cur && !v.Status.IsClosed() {
			b.WriteString(" · current")
		}
		b.WriteString("\n\n")
		if m.Proof != "" {
			b.WriteString("Proof: " + escrow.ProofLink(m.Proof) + "\n\n")
		}
		if m.Status == escrow.MilestoneSubmitted || m.Status == escrow.MilestoneReleased {
			b.WriteString("Approvals: `" + escrow.QuorumMeter(len(m.Approvals), v.Quorum) + "`")
			for _, a := range m.Approvals {
				b.WriteString(" " + addrLink(a))
			}
			b.WriteString("\n\n")
		}
		if m.Status == escrow.MilestoneDisputed && m.Note != "" {
			b.WriteString("> [!WARNING] Revision requested\n> " + escrow.SafeText(m.Note) + "\n\n")
		}
	}

	b.WriteString("## Payout schedule\n\n")
	b.WriteString(escrow.Waterfall(v) + "\n")

	b.WriteString("## People\n\n| Role | Address |\n|---|---|\n")
	b.WriteString("| Funder | " + addrLink(v.Funder) + " |\n")
	if v.Builder == "" {
		b.WriteString("| Builder | Unclaimed. Anyone except the funder and reviewers can claim. |\n")
	} else {
		b.WriteString("| Builder | " + addrLink(v.Builder) + " |\n")
	}
	for i, r := range v.Reviewers {
		role := ""
		if i == 0 {
			role = "Reviewers (" + strconv.Itoa(v.Quorum) + " of " + strconv.Itoa(len(v.Reviewers)) + " must approve)"
		}
		b.WriteString("| " + role + " | " + addrLink(r) + " |\n")
	}
	b.WriteString("\n")

	b.WriteString("## Escrow audit\n\n| | Amount |\n|---|---:|\n")
	b.WriteString("| Locked at creation | " + escrow.FormatGNOT(v.Total) + " |\n")
	b.WriteString("| Paid to builder | " + escrow.FormatGNOT(v.Released) + " |\n")
	b.WriteString("| Refunded to funder | " + escrow.FormatGNOT(v.Refunded) + " |\n")
	b.WriteString("| **Still escrowed** | **" + escrow.FormatGNOT(v.Escrowed()) + "** |\n\n")
	bal := banker.NewReadonlyBanker().GetCoins(selfAddr).AmountOf(denom)
	if v.CheckInvariants() == nil && bal >= Escrowed() {
		b.WriteString("Checks pass: the milestone amounts add up, every payout had a quorum, and the realm holds " +
			escrow.FormatGNOT(bal) + " against " + escrow.FormatGNOT(Escrowed()) + " escrowed across all vaults.\n")
	} else {
		b.WriteString("> [!CAUTION] Audit failed\n> Accounting does not reconcile. Do not send funds.\n")
	}
	return b.String()
}

func renderActions(v *escrow.Vault, now time.Time) string {
	id := strconv.Itoa(v.ID)
	var b strings.Builder
	switch v.Status {
	case escrow.VaultOpen:
		b.WriteString("## Actions\n\n")
		if v.IsExpired(now) {
			b.WriteString("**Funder:** the deadline passed before anyone claimed this vault.\n\n")
			b.WriteString(`<gno-button href="` + tx("ClawbackExpired", "id", id) + `" label="Reclaim funds" variant="warning" />` + "\n\n")
			break
		}
		if v.Builder == "" {
			b.WriteString("**Builders:** claim this vault to start on milestone 1.\n\n")
		} else {
			b.WriteString("**Builder " + escrow.ShortAddr(v.Builder) + ":** accept the work to start on milestone 1.\n\n")
		}
		b.WriteString(`<gno-button href="` + tx("ClaimVault", "id", id) + `" label="Claim vault" variant="success" />` + "\n\n")
		b.WriteString("**Funder:** until someone claims it, you can cancel for a full refund.\n\n")
		b.WriteString(`<gno-button href="` + tx("CancelUnclaimed", "id", id) + `" label="Cancel and refund" variant="outline" />` + "\n\n")
	case escrow.VaultActive:
		b.WriteString("## Actions\n\n")
		idx := v.CurrentIndex()
		m := v.Milestones[idx]
		n := strconv.Itoa(idx + 1)
		switch m.Status {
		case escrow.MilestonePending, escrow.MilestoneDisputed:
			if v.IsExpired(now) {
				b.WriteString("Submissions are closed because the deadline passed.\n\n")
				break
			}
			b.WriteString("**Builder:** submit proof for milestone " + n + ".\n\n")
			b.WriteString("<gno-form exec=\"SubmitMilestone\">\n")
			b.WriteString("  <gno-input name=\"id\" type=\"number\" value=\"" + id + "\" readonly=\"true\" />\n")
			b.WriteString("  <gno-input name=\"milestone\" type=\"number\" value=\"" + n + "\" readonly=\"true\" />\n")
			b.WriteString("  <gno-input name=\"proof\" type=\"text\" placeholder=\"Link to the PR, release or demo\" />\n")
			b.WriteString("</gno-form>\n\n")
		case escrow.MilestoneSubmitted:
			b.WriteString("**Reviewers:** milestone " + n + " is waiting for you. Approvals `" +
				escrow.QuorumMeter(len(m.Approvals), v.Quorum) + "`.\n\n")
			b.WriteString(`<gno-button href="` + tx("ApproveMilestone", "id", id, "milestone", n) + `" label="Approve milestone ` + n + `" variant="success" />` + "\n\n")
			b.WriteString("<gno-form exec=\"RequestRevision\">\n")
			b.WriteString("  <gno-input name=\"id\" type=\"number\" value=\"" + id + "\" readonly=\"true\" />\n")
			b.WriteString("  <gno-input name=\"milestone\" type=\"number\" value=\"" + n + "\" readonly=\"true\" />\n")
			b.WriteString("  <gno-input name=\"note\" type=\"text\" placeholder=\"What needs to change\" />\n")
			b.WriteString("</gno-form>\n\n")
		}
		if v.IsExpired(now) {
			if v.CanClawback(now) {
				b.WriteString("**Funder:** the deadline passed. You can reclaim the " + escrow.FormatGNOT(v.Escrowed()) + " still in escrow.\n\n")
				b.WriteString(`<gno-button href="` + tx("ClawbackExpired", "id", id) + `" label="Reclaim unreleased funds" variant="warning" />` + "\n\n")
			} else {
				until := v.Deadline.Add(escrow.ReviewGrace).UTC().Format("2006-01-02 15:04 UTC")
				b.WriteString("> [!NOTE] Review grace window\n> Milestone " + n + " was submitted on time, so reviewers can settle it until " + until + ". Clawback opens after that.\n\n")
			}
		}
	}
	return b.String()
}

func renderUser(a address) string {
	var b strings.Builder
	b.WriteString("[All vaults](" + base() + ")\n\n")
	if !a.IsValid() {
		b.WriteString("# Not a valid address\n\nUse `" + link("u/g1...") + "` with a full g1 address.\n")
		return b.String()
	}
	b.WriteString("# Vaults for " + escrow.ShortAddr(a) + "\n\n")
	now := time.Now()
	var review, mine strings.Builder
	nReview, nMine, scanned := 0, 0, 0
	truncated := false
	vaults.ReverseIterate("", "", func(_ string, raw any) bool {
		if nMine >= pageSize || scanned >= userScanLimit {
			truncated = true
			return true
		}
		scanned++
		v := raw.(*escrow.Vault)
		role := []string{}
		if v.Funder == a {
			role = append(role, "funder")
		}
		if v.Builder == a {
			role = append(role, "builder")
		}
		if v.IsReviewer(a) {
			role = append(role, "reviewer")
			if i := v.CurrentIndex(); v.Status == escrow.VaultActive && i >= 0 {
				m := v.Milestones[i]
				if m.Status == escrow.MilestoneSubmitted && !hasApproved(m, a) {
					review.WriteString("- [#" + strconv.Itoa(v.ID) + " " + escrow.SafeText(v.Title) + ", milestone " +
						strconv.Itoa(i+1) + "](" + link("v/"+strconv.Itoa(v.ID)) + ")\n")
					nReview++
				}
			}
		}
		if len(role) > 0 {
			mine.WriteString(strings.TrimSuffix(summaryRow(v, now), " |\n") + " | " + strings.Join(role, ", ") + " |\n")
			nMine++
		}
		return false
	})
	b.WriteString("## Waiting for your review\n\n")
	if nReview == 0 {
		b.WriteString("Nothing to review right now.\n\n")
	} else {
		b.WriteString(review.String() + "\n")
	}
	b.WriteString("## Your vaults\n\n")
	if nMine == 0 {
		b.WriteString("This address has no vaults yet.\n")
	} else {
		b.WriteString("| Vault | Escrowed | Progress | State | Deadline | Role |\n|---|---:|---|---|---|---|\n")
		b.WriteString(mine.String())
	}
	if truncated {
		b.WriteString("\nShowing up to " + strconv.Itoa(pageSize) + " matches from the latest " +
			strconv.Itoa(userScanLimit) + " vaults. Older vaults stay reachable at `" + link("v/<id>") + "`.\n")
	}
	return b.String()
}

func hasApproved(m *escrow.Milestone, a address) bool {
	for _, x := range m.Approvals {
		if x == a {
			return true
		}
	}
	return false
}

func addrLink(a address) string {
	return "[" + escrow.ShortAddr(a) + "](" + link("u/"+a.String()) + ")"
}

func createLink() string {
	return txlink.Realm(selfPath).NewLink("CreateVault").
		AddArgs(
			"title", "Docs sprint",
			"builder", "",
			"reviewers", "g1...",
			"quorum", "1",
			"milestones", "Outline=1000000|Final draft=2000000",
			"deadlineHours", "168",
		).
		SetSend("3000000ugnot").
		URL()
}

func renderGuide() string {
	pkg := selfPath
	call := func(fn, args, send string) string {
		s := "gnokey maketx call -pkgpath " + pkg + " -func " + fn + args
		if send != "" {
			s += " -send " + send
		}
		return s + " \\\n  -gas-fee 1000000ugnot -gas-wanted 20000000 -broadcast \\\n  -chainid " + runtime.ChainID() + " -remote <rpc> <key>"
	}
	var b strings.Builder
	b.WriteString("[All vaults](" + base() + ") / Guide\n\n# How MilestoneVault works\n\n")
	b.WriteString("1. **Fund.** The funder lists milestones with a payout each, names 1 to 7 reviewers and a quorum, sets a deadline, and sends exactly the total. The coins sit in this realm.\n")
	b.WriteString("2. **Claim.** A builder claims the vault. The funder can name the builder up front; otherwise anyone except the funder and reviewers can claim.\n")
	b.WriteString("3. **Deliver.** Milestones go in order. The builder submits a proof link for the current one.\n")
	b.WriteString("4. **Review.** Each reviewer approves or requests a revision. A revision request clears the tally, and the builder resubmits.\n")
	b.WriteString("5. **Release.** The approval that reaches the quorum pays that milestone to the builder in the same transaction.\n")
	b.WriteString("6. **Expire.** After the deadline the funder can reclaim whatever was not released. A milestone submitted before the deadline gets " +
		strconv.Itoa(int(escrow.ReviewGrace/time.Hour)) + " more hours for review first.\n\n")
	b.WriteString("Every coin movement re-checks the books: each vault's amounts must add up, and the realm's balance must cover every open vault, or the transaction aborts.\n\n")

	b.WriteString("## Commands\n\nMilestone numbers start at 1. Amounts are in ugnot (1 GNOT = 1,000,000 ugnot).\n\n")
	b.WriteString("Create a vault with two milestones, one reviewer, and a 7-day deadline:\n\n```sh\n" +
		call("CreateVault", " \\\n  -args \"Docs sprint\" -args \"\" -args \"g1reviewer...\" -args 1 \\\n  -args \"Outline=1000000|Final draft=2000000\" -args 168", "3000000ugnot") + "\n```\n\n")
	steps := []struct{ title, fn, args string }{
		{"Claim vault 1", "ClaimVault", " -args 1"},
		{"Submit proof for milestone 1", "SubmitMilestone", " -args 1 -args 1 -args \"https://github.com/org/repo/pull/7\""},
		{"Approve milestone 1", "ApproveMilestone", " -args 1 -args 1"},
		{"Request a revision", "RequestRevision", " -args 1 -args 1 -args \"Please add tests\""},
		{"Cancel before anyone claims", "CancelUnclaimed", " -args 1"},
		{"Reclaim after the deadline", "ClawbackExpired", " -args 1"},
	}
	for _, s := range steps {
		b.WriteString(s.title + ":\n\n```sh\n" + call(s.fn, s.args, "") + "\n```\n\n")
	}
	b.WriteString("## Read state\n\n")
	b.WriteString("```sh\ngnokey query vm/qrender -data \"" + pkg + ":v/1\" -remote <rpc>\ngnokey query vm/qrender -data \"" + pkg + ":json\" -remote <rpc>\n```\n\n")
	b.WriteString("## Build on it\n\nThe rules live in a pure package that any realm can import: `gno.land/p/nym-khanglvm001/escrow/v0`. It holds no coins; every transition returns the exact amount your realm should move. Reviewers can be realm addresses, so a DAO can sit on a review panel.\n")
	return b.String()
}

// JSON output, written by hand to stay dependency-free.

func jsonAll() string {
	var b strings.Builder
	b.WriteString(`{"realm":` + jstr(selfPath))
	b.WriteString(`,"height":` + strconv.FormatInt(runtime.ChainHeight(), 10))
	b.WriteString(`,"now":` + strconv.FormatInt(time.Now().Unix(), 10))
	b.WriteString(ufmt.Sprintf(`,"stats":{"vaults":%d,"escrowed":%d,"released":%d,"refunded":%d,"deposited":%d}`,
		vaults.Size(), Escrowed(), released, refunded, deposited))
	b.WriteString(`,"vaults":[`)
	n := 0
	vaults.ReverseIterate("", "", func(_ string, raw any) bool {
		if n > 0 {
			b.WriteString(",")
		}
		b.WriteString(jsonVault(raw.(*escrow.Vault)))
		n++
		return n >= 50
	})
	b.WriteString("]}")
	return b.String()
}

func jsonVault(v *escrow.Vault) string {
	var b strings.Builder
	b.WriteString(`{"id":` + strconv.Itoa(v.ID))
	b.WriteString(`,"title":` + jstr(v.Title))
	b.WriteString(`,"status":` + jstr(v.Status.String()))
	b.WriteString(`,"funder":` + jstr(v.Funder.String()))
	b.WriteString(`,"builder":` + jstr(v.Builder.String()))
	b.WriteString(`,"reviewers":` + jaddrs(v.Reviewers))
	b.WriteString(`,"quorum":` + strconv.Itoa(v.Quorum))
	b.WriteString(ufmt.Sprintf(`,"total":%d,"released":%d,"refunded":%d,"escrowed":%d`, v.Total, v.Released, v.Refunded, v.Escrowed()))
	b.WriteString(`,"created":` + strconv.FormatInt(v.CreatedAt.Unix(), 10))
	b.WriteString(`,"deadline":` + strconv.FormatInt(v.Deadline.Unix(), 10))
	b.WriteString(`,"current":` + strconv.Itoa(v.CurrentIndex()+1))
	b.WriteString(`,"milestones":[`)
	for i, m := range v.Milestones {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"n":` + strconv.Itoa(i+1))
		b.WriteString(`,"title":` + jstr(m.Title))
		b.WriteString(`,"amount":` + strconv.FormatInt(m.Amount, 10))
		b.WriteString(`,"status":` + jstr(m.Status.String()))
		b.WriteString(`,"round":` + strconv.Itoa(m.Round))
		b.WriteString(`,"proof":` + jstr(m.Proof))
		b.WriteString(`,"note":` + jstr(m.Note))
		b.WriteString(`,"approvals":` + jaddrs(m.Approvals) + "}")
	}
	b.WriteString("]}")
	return b.String()
}

func jaddrs(list []address) string {
	parts := make([]string, len(list))
	for i, a := range list {
		parts[i] = jstr(a.String())
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func jstr(s string) string {
	const hex = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c < 0x20 || c == '<' || c == '>' || c == '&':
			b.WriteString(`\u00`)
			b.WriteByte(hex[c>>4])
			b.WriteByte(hex[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
