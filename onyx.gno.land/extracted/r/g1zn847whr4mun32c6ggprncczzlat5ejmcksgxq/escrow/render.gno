package escrow

import (
	"chain/runtime"
	"sort"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g1zn847whr4mun32c6ggprncczzlat5ejmcksgxq/pactmath"
)

// Render serves a multi-view gnoweb-native Markdown application directly from
// on-chain state. Supports both query routes (?view=pacts, ?view=pact&id=1,
// ?view=builders, ?view=disputes, ?view=stats) and clean path routes.
func Render(path string) string {
	view, idStr := parseRoute(path)

	switch view {
	case "", "home":
		return renderHome()
	case "pacts":
		return renderPacts()
	case "pact":
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return renderNav("pacts") + "\n> Invalid pact ID.\n"
		}
		return renderPactDetail(id)
	case "builders":
		return renderBuilders()
	case "disputes":
		return renderDisputes()
	case "stats":
		return renderStats()
	default:
		return renderNav("") + ufmt.Sprintf("\n## 404 — Unknown View `%s`\n\nReturn to [PactForge Home](?).\n", sanitizeMD(path))
	}
}

func parseRoute(path string) (view string, id string) {
	p := strings.TrimSpace(path)
	if p == "" {
		return "home", ""
	}

	// Query-string route (e.g. "?view=pact&id=1" or "view=pact&id=1")
	if strings.HasPrefix(p, "?") || strings.Contains(p, "=") {
		q := strings.TrimPrefix(p, "?")
		for _, pair := range strings.Split(q, "&") {
			kv := strings.SplitN(pair, "=", 2)
			if len(kv) != 2 {
				continue
			}
			switch kv[0] {
			case "view":
				view = kv[1]
			case "id":
				id = kv[1]
			}
		}
		if view == "" {
			view = "home"
		}
		return view, id
	}

	// Slash route (e.g. "pacts", "pact/1", "builders", "disputes", "stats")
	p = strings.TrimPrefix(p, "/")
	parts := strings.Split(p, "/")
	if len(parts) >= 2 && parts[0] == "pact" {
		return "pact", parts[1]
	}
	return parts[0], ""
}

func renderNav(active string) string {
	item := func(label, key, href string) string {
		if key == active {
			return "**" + label + "**"
		}
		return "[" + label + "](" + href + ")"
	}
	var sb strings.Builder
	sb.WriteString("# ⚒️ PactForge — Decentralized Milestone Escrow & Arbiter Ledger\n\n")
	sb.WriteString(item("Dashboard", "home", "?") + " · ")
	sb.WriteString(item("Pacts", "pacts", "?view=pacts") + " · ")
	sb.WriteString(item("Builder Reputation", "builders", "?view=builders") + " · ")
	sb.WriteString(item("Arbiter Disputes", "disputes", "?view=disputes") + " · ")
	sb.WriteString(item("Protocol Stats", "stats", "?view=stats") + "\n\n")
	sb.WriteString("---\n\n")
	return sb.String()
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString(renderNav("home"))
	sb.WriteString("Trust-minimized milestone custody in native `ugnot`, verifiable proof-of-delivery hashes, ")
	sb.WriteString("independent 2-of-3 / majority arbiter juries, and deterministic on-chain Builder Trust Scores (`0–1000`).\n\n")

	// Live KPI snapshot.
	sb.WriteString("## Live Protocol Telemetry\n\n")
	sb.WriteString("| Active TVL (Locked) | Total Released | Total Refunded | Pacts (Active / Total) | Open Disputes | Builders |\n")
	sb.WriteString("| :--- | :--- | :--- | :---: | :---: | :---: |\n")
	sb.WriteString(ufmt.Sprintf("| **%s** | **%s** | %s | %d / %d | %d | %d |\n\n",
		pactmath.FormatGNOT(stats.TotalLocked),
		pactmath.FormatGNOT(stats.TotalReleased),
		pactmath.FormatGNOT(stats.TotalRefunded),
		stats.ActivePacts,
		stats.TotalPacts,
		stats.ActiveDisputes,
		stats.UniqueBuilders,
	))

	// Recent Pacts (up to 6 most recent).
	sb.WriteString("## Recent Pacts\n\n")
	if pacts.Size() == 0 {
		sb.WriteString("_No pacts funded yet. Create the first escrow pact using the `gnokey` command below!_\n\n")
	} else {
		sb.WriteString("| ID | Pact | Builder | Funded | Progress | Status |\n")
		sb.WriteString("| :---: | :--- | :--- | :---: | :--- | :---: |\n")
		shown := 0
		pacts.ReverseIterate("", "", func(_ string, v any) bool {
			p := v.(*Pact)
			bar := pactmath.ProgressBar(p.SettledCount(), len(p.Milestones), 8)
			sb.WriteString(ufmt.Sprintf("| [#%d](?view=pact&id=%d) | [%s](?view=pact&id=%d) | `%s` | %s | `%s` | %s |\n",
				p.ID, p.ID, sanitizeMD(p.Title), p.ID, shortAddr(p.Builder),
				pactmath.FormatGNOT(p.TotalAmount), bar, p.Status.String(),
			))
			shown++
			return shown >= 6
		})
		sb.WriteString("\n[View all pacts →](?view=pacts)\n\n")
	}

	// Quickstart CLI block.
	sb.WriteString("## Quickstart (`gnokey`)\n\n")
	sb.WriteString("```bash\n")
	sb.WriteString("gnokey maketx call \\\n")
	sb.WriteString("  -pkgpath \"gno.land/r/g1zn847whr4mun32c6ggprncczzlat5ejmcksgxq/escrow\" \\\n")
	sb.WriteString("  -func \"CreatePact\" \\\n")
	sb.WriteString("  -args \"<BUILDER_ADDR>\" \\\n")
	sb.WriteString("  -args \"Core SDK Audit & Delivery\" \\\n")
	sb.WriteString("  -args \"sha256:9f86d081884c7d659a2feaa0c55ad015\" \\\n")
	sb.WriteString("  -args \"Architecture Spec,Smart Contracts,Audit Fixes\" \\\n")
	sb.WriteString("  -args \"2500,5000,2500\" \\\n")
	sb.WriteString("  -args \"<ARB1_ADDR>,<ARB2_ADDR>,<ARB3_ADDR>\" \\\n")
	sb.WriteString("  -args \"100000\" \\\n")
	sb.WriteString("  -send \"10000000ugnot\" \\\n")
	sb.WriteString("  -gas-fee 1000000ugnot -gas-wanted 5000000 \\\n")
	sb.WriteString("  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <YOUR_KEY>\n")
	sb.WriteString("```\n")

	return sb.String()
}

func renderPacts() string {
	var sb strings.Builder
	sb.WriteString(renderNav("pacts"))
	sb.WriteString(ufmt.Sprintf("## All Escrow Pacts (%d)\n\n", pacts.Size()))

	if pacts.Size() == 0 {
		sb.WriteString("_No pacts have been created yet._\n")
		return sb.String()
	}

	sb.WriteString("| ID | Title | Client | Builder | Locked / Total | Progress | Deadline | Status |\n")
	sb.WriteString("| :---: | :--- | :--- | :--- | :---: | :--- | :---: | :---: |\n")

	pacts.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Pact)
		bar := pactmath.ProgressBar(p.SettledCount(), len(p.Milestones), 8)
		sb.WriteString(ufmt.Sprintf("| [#%d](?view=pact&id=%d) | [%s](?view=pact&id=%d) | `%s` | `%s` | %s / %s | `%s` | #%d | %s |\n",
			p.ID, p.ID, sanitizeMD(p.Title), p.ID,
			shortAddr(p.Client), shortAddr(p.Builder),
			pactmath.FormatGNOT(p.LockedAmount()), pactmath.FormatGNOT(p.TotalAmount),
			bar, p.DeadlineHeight, p.Status.String(),
		))
		return false
	})

	return sb.String()
}

func renderPactDetail(id uint64) string {
	var sb strings.Builder
	sb.WriteString(renderNav("pacts"))

	p := GetPact(id)
	if p == nil {
		sb.WriteString(ufmt.Sprintf("## Pact #%d Not Found\n\n[← Back to Pacts](?view=pacts)\n", id))
		return sb.String()
	}

	now := runtime.ChainHeight()
	bar := pactmath.ProgressBar(p.SettledCount(), len(p.Milestones), 12)
	quorum := pactmath.QuorumThreshold(len(p.Arbiters))

	sb.WriteString(ufmt.Sprintf("## Pact #%d — %s\n\n", p.ID, sanitizeMD(p.Title)))
	sb.WriteString(ufmt.Sprintf("**Progress:** `%s` (%d/%d milestones settled) · **Status:** `%s`\n\n",
		bar, p.SettledCount(), len(p.Milestones), p.Status.String()))

	sb.WriteString("| Field | Value |\n")
	sb.WriteString("| :--- | :--- |\n")
	sb.WriteString(ufmt.Sprintf("| **Client** | `%s` |\n", p.Client.String()))
	sb.WriteString(ufmt.Sprintf("| **Builder** | `%s` |\n", p.Builder.String()))
	sb.WriteString(ufmt.Sprintf("| **Spec Hash** | `%s` |\n", sanitizeMD(p.SpecHash)))
	sb.WriteString(ufmt.Sprintf("| **Total Escrow** | **%s** (`%d ugnot`) |\n", pactmath.FormatGNOT(p.TotalAmount), p.TotalAmount))
	sb.WriteString(ufmt.Sprintf("| **Released / Refunded / Locked** | %s / %s / **%s** |\n",
		pactmath.FormatGNOT(p.ReleasedAmount), pactmath.FormatGNOT(p.RefundedAmount), pactmath.FormatGNOT(p.LockedAmount())))
	sb.WriteString(ufmt.Sprintf("| **Deadline Height** | Block `#%d` (current `#%d`) |\n", p.DeadlineHeight, now))
	sb.WriteString(ufmt.Sprintf("| **Arbiter Jury** | %d arbiters (%d-of-%d majority quorum) |\n\n", len(p.Arbiters), quorum, len(p.Arbiters)))

	sb.WriteString("### Milestone Schedule & Proof Ledger\n\n")
	sb.WriteString("| # | Milestone | Share | Payout | Status | Deliverable Proof |\n")
	sb.WriteString("| :---: | :--- | :---: | :---: | :---: | :--- |\n")

	for _, ms := range p.Milestones {
		pctStr := formatBPS(ms.BPS)
		proofCell := "—"
		if ms.ProofHash != "" {
			proofCell = ufmt.Sprintf("`%s` (%s)", sanitizeMD(ms.ProofHash), sanitizeMD(ms.ProofURI))
		}
		sb.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %s | %s |\n",
			ms.Index, sanitizeMD(ms.Title), pctStr, pactmath.FormatGNOT(ms.Amount), ms.Status.Badge(), proofCell))
	}
	sb.WriteString("\n")

	// Render any dispute dockets on this pact.
	hasDisputes := false
	for _, ms := range p.Milestones {
		if ms.Dispute != nil {
			if !hasDisputes {
				sb.WriteString("### Dispute & Jury Ledger\n\n")
				hasDisputes = true
			}
			d := ms.Dispute
			sb.WriteString(ufmt.Sprintf("- **Milestone #%d (%s)** — Opened by `%s` at block `#%d`: _%s_\n",
				ms.Index, sanitizeMD(ms.Title), shortAddr(d.OpenedBy), d.OpenedHeight, sanitizeMD(d.Reason)))
			sb.WriteString(ufmt.Sprintf("  - Tally: **%d Release** vs **%d Refund** (quorum: %d) · Outcome: **%s**\n",
				d.YesVotes, d.NoVotes, quorum, d.Outcome.String()))
			for _, v := range d.Votes {
				side := "Refund Client"
				if v.ReleaseToBuilder {
					side = "Release Builder"
				}
				sb.WriteString(ufmt.Sprintf("  - Arbiter `%s` → **%s** (block `#%d`): _%s_\n",
					shortAddr(v.Arbiter), side, v.Height, sanitizeMD(v.Rationale)))
			}
		}
	}
	if hasDisputes {
		sb.WriteString("\n")
	}

	// Arbiters list.
	sb.WriteString("### Registered Arbiters\n\n")
	for i, a := range p.Arbiters {
		sb.WriteString(ufmt.Sprintf("%d. `%s`\n", i+1, a.String()))
	}
	sb.WriteString("\n")

	// Contextual CLI snippet.
	sb.WriteString("### Next Action (`gnokey`)\n\n")
	sb.WriteString("```bash\n")
	sb.WriteString(ufmt.Sprintf("# Builder submits deliverable for Milestone #0:\n"))
	sb.WriteString(ufmt.Sprintf("gnokey maketx call -pkgpath \"gno.land/r/g1zn847whr4mun32c6ggprncczzlat5ejmcksgxq/escrow\" -func \"SubmitDeliverable\" -args \"%d\" -args \"0\" -args \"sha256:<HASH>\" -args \"ipfs://<CID>\" <BUILDER_KEY>\n\n", p.ID))
	sb.WriteString(ufmt.Sprintf("# Client approves submitted Milestone #0:\n"))
	sb.WriteString(ufmt.Sprintf("gnokey maketx call -pkgpath \"gno.land/r/g1zn847whr4mun32c6ggprncczzlat5ejmcksgxq/escrow\" -func \"ApproveMilestone\" -args \"%d\" -args \"0\" <CLIENT_KEY>\n", p.ID))
	sb.WriteString("```\n\n")
	sb.WriteString("[← Back to All Pacts](?view=pacts)\n")

	return sb.String()
}

func renderBuilders() string {
	var sb strings.Builder
	sb.WriteString(renderNav("builders"))
	sb.WriteString(ufmt.Sprintf("## Builder Reputation Leaderboard (%d Builders)\n\n", builders.Size()))

	if builders.Size() == 0 {
		sb.WriteString("_No builders indexed yet._\n")
		return sb.String()
	}

	list := make([]*BuilderProfile, 0, builders.Size())
	builders.Iterate("", "", func(_ string, v any) bool {
		list = append(list, v.(*BuilderProfile))
		return false
	})

	sort.Sort(builderRankList(list))

	sb.WriteString("| Rank | Builder | Trust Score | Tier | Completed Volume | Milestones | On-Time | Disputes (W/L) |\n")
	sb.WriteString("| :---: | :--- | :---: | :---: | :---: | :---: | :---: | :---: |\n")

	for i, bp := range list {
		score := bp.TrustScore()
		sb.WriteString(ufmt.Sprintf("| #%d | `%s` | **%d / 1000** | %s | %s | %d | %d%% | %d / %d |\n",
			i+1, shortAddr(bp.Address), score, bp.Tier(),
			pactmath.FormatGNOT(bp.CompletedVolume),
			bp.MilestonesCompleted, bp.OnTimePct(),
			bp.DisputesWon, bp.DisputesLost,
		))
	}

	return sb.String()
}

func renderDisputes() string {
	var sb strings.Builder
	sb.WriteString(renderNav("disputes"))
	sb.WriteString(ufmt.Sprintf("## Arbiter Jury Dispute Docket (Open: %d · Resolved: %d)\n\n",
		stats.ActiveDisputes, stats.ResolvedDisputes))

	var rows strings.Builder
	count := 0
	pacts.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Pact)
		quorum := pactmath.QuorumThreshold(len(p.Arbiters))
		for _, ms := range p.Milestones {
			if ms.Dispute == nil {
				continue
			}
			d := ms.Dispute
			count++
			rows.WriteString(ufmt.Sprintf("| [#%d](?view=pact&id=%d) | #%d %s | %s | `%s` | %dY / %dN (q=%d) | **%s** |\n",
				p.ID, p.ID, ms.Index, sanitizeMD(ms.Title),
				pactmath.FormatGNOT(ms.Amount), shortAddr(d.OpenedBy),
				d.YesVotes, d.NoVotes, quorum, d.Outcome.String(),
			))
		}
		return false
	})

	if count == 0 {
		sb.WriteString("_Zero disputes filed — all escrows operating smoothly._\n")
		return sb.String()
	}

	sb.WriteString("| Pact | Milestone | Locked Amount | Opened By | Jury Tally | Verdict |\n")
	sb.WriteString("| :---: | :--- | :---: | :--- | :---: | :---: |\n")
	sb.WriteString(rows.String())
	return sb.String()
}

func renderStats() string {
	var sb strings.Builder
	sb.WriteString(renderNav("stats"))

	actualBal := GetRealmBalanceUgnot()
	solvent := actualBal >= stats.TotalLocked
	solvencyLabel := "✅ PASS (100% Backed)"
	if !solvent {
		solvencyLabel = "⚠️ MISMATCH"
	}

	sb.WriteString("## Protocol Telemetry & Invariant Audit\n\n")
	sb.WriteString("| Metric | Value |\n")
	sb.WriteString("| :--- | :--- |\n")
	sb.WriteString(ufmt.Sprintf("| **Chain ID / Height** | `%s` / `#%d` |\n", runtime.ChainID(), runtime.ChainHeight()))
	sb.WriteString(ufmt.Sprintf("| **Realm Custody Address** | `%s` |\n", realmAddr.String()))
	sb.WriteString(ufmt.Sprintf("| **Total Escrow Funded** | **%s** (`%d ugnot`) |\n", pactmath.FormatGNOT(stats.TotalFunded), stats.TotalFunded))
	sb.WriteString(ufmt.Sprintf("| **Active Locked TVL** | **%s** (`%d ugnot`) |\n", pactmath.FormatGNOT(stats.TotalLocked), stats.TotalLocked))
	sb.WriteString(ufmt.Sprintf("| **Total Released to Builders** | %s (`%d ugnot`) |\n", pactmath.FormatGNOT(stats.TotalReleased), stats.TotalReleased))
	sb.WriteString(ufmt.Sprintf("| **Total Refunded to Clients** | %s (`%d ugnot`) |\n", pactmath.FormatGNOT(stats.TotalRefunded), stats.TotalRefunded))
	sb.WriteString(ufmt.Sprintf("| **Live Realm Bank Balance** | **%s** (`%d ugnot`) |\n", pactmath.FormatGNOT(actualBal), actualBal))
	sb.WriteString(ufmt.Sprintf("| **Solvency Invariant (`Bank >= Locked`)** | **%s** |\n", solvencyLabel))
	sb.WriteString(ufmt.Sprintf("| **Conservation Check (`Funded == Locked + Released + Refunded`)** | **%t** |\n",
		stats.TotalFunded == stats.TotalLocked+stats.TotalReleased+stats.TotalRefunded))
	sb.WriteString(ufmt.Sprintf("| **Pacts (Active / Completed / Total)** | %d / %d / %d |\n",
		stats.ActivePacts, stats.CompletedPacts, stats.TotalPacts))
	sb.WriteString(ufmt.Sprintf("| **Milestones Settled** | %d |\n", stats.MilestonesSettled))
	sb.WriteString(ufmt.Sprintf("| **Disputes (Open / Resolved)** | %d / %d |\n", stats.ActiveDisputes, stats.ResolvedDisputes))
	sb.WriteString(ufmt.Sprintf("| **Unique Builders / Arbiters** | %d / %d |\n\n", stats.UniqueBuilders, stats.UniqueArbiters))

	sb.WriteString("### Security Invariants\n\n")
	sb.WriteString("- **Origin-Call Payment Guard:** `CreatePact` enforces `runtime.AssertOriginCall()` and single-denom `ugnot` deposits.\n")
	sb.WriteString("- **Zero-Dust Conservation:** Overflow-safe basis-point splitting guarantees `sum(milestones) == deposit` down to `1 ugnot`.\n")
	sb.WriteString("- **Checks-Effects-Interactions (CEI):** Every release, jury settlement, and refund commits state before invoking `banker.SendCoins`.\n")
	sb.WriteString("- **Conflict-Free Jury:** Odd arbiter counts (`1/3/5/7`), no duplicates, and strict exclusion of client & builder from jury.\n")
	sb.WriteString("- **Anti-Griefing Timeout Valve:** Permissionless `ClaimExpiredRefund` refunds unsubmitted milestones while protecting submitted deliverables.\n")

	return sb.String()
}

type builderRankList []*BuilderProfile

func (b builderRankList) Len() int      { return len(b) }
func (b builderRankList) Swap(i, j int) { b[i], b[j] = b[j], b[i] }
func (b builderRankList) Less(i, j int) bool {
	si, sj := b[i].TrustScore(), b[j].TrustScore()
	if si != sj {
		return si > sj
	}
	if b[i].CompletedVolume != b[j].CompletedVolume {
		return b[i].CompletedVolume > b[j].CompletedVolume
	}
	return b[i].Address.String() < b[j].Address.String()
}

func formatBPS(bps int64) string {
	whole := bps / 100
	frac := bps % 100
	fracStr := strconv.FormatInt(frac, 10)
	if len(fracStr) < 2 {
		fracStr = "0" + fracStr
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr + "%"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func sanitizeMD(s string) string {
	r := strings.ReplaceAll(s, "|", "\\|")
	r = strings.ReplaceAll(r, "\r", " ")
	r = strings.ReplaceAll(r, "\n", " ")
	return r
}
