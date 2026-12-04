package oathvault

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1y0llaukthdxqpgs8s35nrwknyx94sd0vm9n94s/oathmath"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/mux/v0"
)

var router *mux.Router

func initRouter() {
	router = mux.NewRouter()
	router.HandleFunc("", renderOverview)
	router.HandleFunc("active", renderActive)
	router.HandleFunc("disputed", renderDisputed)
	router.HandleFunc("settled", renderSettled)
	router.HandleFunc("arbiter", renderArbiterDocket)
	router.HandleFunc("escrow/{id}", renderEscrowDetail)
	router.HandleFunc("api/state.json", renderStateJSON)
	router.SetNotFoundHandler(func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write("# OathVault: Route Not Found\n\n")
		res.Write("Unknown path `" + req.Path + "`. [Return to OathVault Ledger](" + realmURLPath + ")\n")
	})
}

// Render serves OathVault's multi-route gnoweb interface and JSON state endpoint.
//
// Routes:
//   - ""             : Full ledger dashboard with live solvency verification
//   - "active"       : Active milestone escrows
//   - "disputed"     : Frozen escrows awaiting arbitration
//   - "settled"      : Completed, resolved, or refunded escrows
//   - "arbiter"      : Neutral arbiter resolution docket with txlink actions
//   - "escrow/{id}"  : Full contract dossier, SHA-256 proofs, and audit log
//   - "api/state.json": Live RFC 8259 JSON snapshot for companion dApps
func Render(path string) string {
	return router.Render(strings.TrimPrefix(strings.TrimSpace(path), "/"))
}

func linkTo(fn string) *txlink.TxBuilder {
	return txlink.Realm(realmPkgPath).NewLink(fn)
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-6:]
}

func countByStatus() (active, disputed, settled int) {
	for _, e := range escrows {
		switch e.Status {
		case StatusActive:
			active++
		case StatusDisputed:
			disputed++
		default:
			settled++
		}
	}
	return active, disputed, settled
}

func renderHeader(filter string) string {
	active, disputed, settled := countByStatus()
	vaultBal := VaultBalance()
	locked := TotalLocked()
	solvency := "SOLVENT (100% BACKED)"
	if vaultBal < locked {
		solvency = "DEFICIT WARNING"
	}

	createURL := linkTo("CreateEscrow").
		AddArgs(
			"contractor", "g1n07dt3kr7d6k6rucyrvcukcl0m46jtevt8tqcr",
			"arbiter", "g1xzwyzev3mnrepjcy77fcgnz29290a96y2zhdxu",
			"title", "Protocol Security Review",
			"summary", "Two-tranche milestone engagement with neutral arbiter",
			"durationBlocks", "50000",
			"milestoneSpecs", "Threat Model:1000000|Final Audit Report:2000000",
		).
		SetSend("3000000ugnot").
		URL()

	var b strings.Builder
	b.WriteString("# OathVault\n\n")
	b.WriteString("Milestone-gated native `ugnot` escrow on Gno.land with on-chain SHA-256 deliverable proofs, basis-point arbiter splits, and block-height timeout refunds.\n\n")

	b.WriteString("[All (" + strconv.Itoa(len(escrows)) + ")](" + realmURLPath + ") | ")
	b.WriteString("[Active (" + strconv.Itoa(active) + ")](" + realmURLPath + ":active) | ")
	b.WriteString("[Disputed (" + strconv.Itoa(disputed) + ")](" + realmURLPath + ":disputed) | ")
	b.WriteString("[Settled (" + strconv.Itoa(settled) + ")](" + realmURLPath + ":settled) | ")
	b.WriteString("[Arbiter Docket](" + realmURLPath + ":arbiter) | ")
	b.WriteString("[Live JSON API](" + realmURLPath + ":api/state.json) | ")
	b.WriteString("[+ New Escrow (txlink)](" + createURL + ")\n\n")

	b.WriteString("| Metric | Live Value |\n")
	b.WriteString("| --- | --- |\n")
	b.WriteString("| On-Chain Solvency | **" + solvency + "** |\n")
	b.WriteString("| Vault Bank Balance | `" + oathmath.FormatGNOT(vaultBal) + "` (`" + strconv.FormatInt(vaultBal, 10) + " ugnot`) |\n")
	b.WriteString("| Locked Liabilities (TVL) | `" + oathmath.FormatGNOT(locked) + "` (`" + strconv.FormatInt(locked, 10) + " ugnot`) |\n")
	b.WriteString("| Cumulative Released | `" + oathmath.FormatGNOT(totalReleased) + "` |\n")
	b.WriteString("| Cumulative Refunded | `" + oathmath.FormatGNOT(totalRefunded) + "` |\n")
	b.WriteString("| Current Block Height | `" + strconv.FormatInt(runtime.ChainHeight(), 10) + "` |\n")
	b.WriteString("| Vault Address | `" + chain.PackageAddress(realmPkgPath).String() + "` |\n\n")

	if filter != "" {
		b.WriteString("## Filter: " + filter + "\n\n")
	} else {
		b.WriteString("## Escrow Ledger\n\n")
	}
	return b.String()
}

func renderLedgerTable(statusFilter string) string {
	var b strings.Builder
	b.WriteString("| ID | Engagement | Status | Progress | Locked | Parties | View |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")

	rows := 0
	for i := len(escrows) - 1; i >= 0; i-- {
		e := escrows[i]
		if statusFilter == "active" && e.Status != StatusActive {
			continue
		}
		if statusFilter == "disputed" && e.Status != StatusDisputed {
			continue
		}
		if statusFilter == "settled" && (e.Status == StatusActive || e.Status == StatusDisputed) {
			continue
		}
		rows++
		idStr := strconv.Itoa(e.ID)
		b.WriteString("| #" + idStr + " | **" + e.Title + "** | `" + e.Status + "` | `" +
			oathmath.ProgressBar(e.ReleasedAmount, e.TotalAmount) + "` | `" +
			oathmath.FormatGNOT(e.Remaining()) + "` | B:`" + shortAddr(e.Buyer) + "` C:`" + shortAddr(e.Contractor) +
			"` | [Inspect](" + realmURLPath + ":escrow/" + idStr + ") |\n")
	}

	if rows == 0 {
		b.WriteString("| - | No escrows match this filter yet. | - | - | - | - | - |\n")
	}
	return b.String()
}

func renderOverview(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(renderHeader(""))
	res.Write(renderLedgerTable(""))
}

func renderActive(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(renderHeader("ACTIVE"))
	res.Write(renderLedgerTable("active"))
}

func renderDisputed(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(renderHeader("DISPUTED"))
	res.Write(renderLedgerTable("disputed"))
}

func renderSettled(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(renderHeader("SETTLED"))
	res.Write(renderLedgerTable("settled"))
}

func renderArbiterDocket(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(renderHeader("ARBITER DOCKET"))

	found := 0
	for i := len(escrows) - 1; i >= 0; i-- {
		e := escrows[i]
		if e.Status != StatusDisputed {
			continue
		}
		found++
		idStr := strconv.Itoa(e.ID)
		r100 := linkTo("ResolveDispute").AddArgs("escrowID", idStr, "contractorBps", "10000", "ruling", "Deliverable verified complete; 100% released to contractor").URL()
		r70 := linkTo("ResolveDispute").AddArgs("escrowID", idStr, "contractorBps", "7000", "ruling", "Substantial completion; 70/30 split settlement").URL()
		r50 := linkTo("ResolveDispute").AddArgs("escrowID", idStr, "contractorBps", "5000", "ruling", "Shared scope variance; 50/50 split settlement").URL()
		r0 := linkTo("ResolveDispute").AddArgs("escrowID", idStr, "contractorBps", "0", "ruling", "Deliverable undelivered; 100% refunded to buyer").URL()

		res.Write("### Escrow #" + idStr + ": " + e.Title + "\n\n")
		res.Write("- **Arbiter:** `" + e.Arbiter.String() + "`\n")
		res.Write("- **Remaining Locked:** `" + oathmath.FormatGNOT(e.Remaining()) + "`\n")
		res.Write("- **Raised By:** `" + e.DisputeRaisedBy.String() + "`\n")
		res.Write("- **Dispute Reason:** " + e.DisputeReason + "\n")
		res.Write("- **Quick Arbiter Rulings:** [100% Contractor](" + r100 + ") | [70/30 Split](" + r70 + ") | [50/50 Split](" + r50 + ") | [100% Buyer Refund](" + r0 + ") | [Open Dossier](" + realmURLPath + ":escrow/" + idStr + ")\n\n")
	}

	if found == 0 {
		res.Write("No open disputes require arbitration right now. [Back to Ledger](" + realmURLPath + ")\n")
	}
}

func renderEscrowDetail(res *mux.ResponseWriter, req *mux.Request) {
	idStr := req.GetVar("id")
	id, err := strconv.Atoi(idStr)
	if err != nil {
		res.Write("# Invalid Escrow ID\n\n[Back to Ledger](" + realmURLPath + ")\n")
		return
	}
	e, ok := GetEscrow(id)
	if !ok {
		res.Write("# Escrow #" + idStr + " Not Found\n\n[Back to Ledger](" + realmURLPath + ")\n")
		return
	}

	nowH := runtime.ChainHeight()
	blocksLeft := e.DeadlineHeight - nowH
	deadlineNote := strconv.FormatInt(blocksLeft, 10) + " blocks remaining"
	if blocksLeft <= 0 {
		deadlineNote = "EXPIRED (timeout refund eligible if ACTIVE)"
	}

	var b strings.Builder
	b.WriteString("# Escrow #" + idStr + ": " + e.Title + "\n\n")
	b.WriteString("[Back to Ledger](" + realmURLPath + ") | [Arbiter Docket](" + realmURLPath + ":arbiter) | [JSON API](" + realmURLPath + ":api/state.json)\n\n")
	if e.Summary != "" {
		b.WriteString("> " + e.Summary + "\n\n")
	}

	b.WriteString("| Field | Value |\n")
	b.WriteString("| --- | --- |\n")
	b.WriteString("| Status | **" + e.Status + "** |\n")
	b.WriteString("| Progress | `" + oathmath.ProgressBar(e.ReleasedAmount, e.TotalAmount) + "` |\n")
	b.WriteString("| Total Funded | `" + oathmath.FormatGNOT(e.TotalAmount) + "` |\n")
	b.WriteString("| Released to Contractor | `" + oathmath.FormatGNOT(e.ReleasedAmount) + "` |\n")
	b.WriteString("| Refunded to Buyer | `" + oathmath.FormatGNOT(e.RefundedAmount) + "` |\n")
	b.WriteString("| Remaining Locked | `" + oathmath.FormatGNOT(e.Remaining()) + "` |\n")
	b.WriteString("| Buyer | `" + e.Buyer.String() + "` |\n")
	b.WriteString("| Contractor | `" + e.Contractor.String() + "` |\n")
	b.WriteString("| Arbiter | `" + e.Arbiter.String() + "` |\n")
	b.WriteString("| Block Window | Created `" + strconv.FormatInt(e.CreatedHeight, 10) + "` / Deadline `" + strconv.FormatInt(e.DeadlineHeight, 10) + "` (" + deadlineNote + ") |\n\n")

	if e.Status == StatusDisputed || e.Status == StatusResolved {
		b.WriteString("## Dispute & Arbitration Record\n\n")
		b.WriteString("- **Raised By:** `" + e.DisputeRaisedBy.String() + "`\n")
		b.WriteString("- **Reason:** " + e.DisputeReason + "\n")
		if e.Status == StatusResolved {
			b.WriteString("- **Arbiter Split:** `" + strconv.FormatInt(e.RulingContractorBps, 10) + " / 10000 bps` to contractor\n")
			b.WriteString("- **Arbiter Ruling:** " + e.RulingNote + "\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Milestones\n\n")
	b.WriteString("| # | Title | Amount | Status | Deliverable Proof & SHA-256 | Actions |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	for _, m := range e.Milestones {
		idxStr := strconv.Itoa(m.Index)
		proofCell := "Pending submission"
		if m.ProofURI != "" {
			proofCell = "`" + m.ProofURI + "`"
			if m.ArtifactSHA256 != "" {
				proofCell += " (sha256 `" + m.ArtifactSHA256[:12] + "...`)"
			}
		}

		actionCell := "Finalized"
		if e.Status == StatusActive && (m.Status == MilestonePending || m.Status == MilestoneSubmitted) {
			subURL := linkTo("SubmitDeliverable").AddArgs(
				"escrowID", idStr,
				"milestoneIdx", idxStr,
				"proofURI", "https://github.com/org/repo/releases/tag/v1",
				"artifactSHA256", "",
				"note", "Deliverable ready for review",
			).URL()
			relURL := linkTo("ReleaseMilestone").AddArgs(
				"escrowID", idStr,
				"milestoneIdx", idxStr,
			).URL()
			actionCell = "[Submit Proof](" + subURL + ") | [Release Funds](" + relURL + ")"
		}

		b.WriteString("| " + idxStr + " | " + m.Title + " | `" + oathmath.FormatGNOT(m.Amount) + "` | `" + m.Status + "` | " + proofCell + " | " + actionCell + " |\n")
	}
	b.WriteString("\n")

	if e.Status == StatusActive && e.Remaining() > 0 {
		dispURL := linkTo("RaiseDispute").AddArgs("escrowID", idStr, "reason", "Scope mismatch requiring neutral arbitration").URL()
		refURL := linkTo("ClaimTimeoutRefund").AddArgs("escrowID", idStr).URL()
		b.WriteString("## Contract Safeguards\n\n")
		b.WriteString("[Raise Dispute (Buyer/Contractor)](" + dispURL + ") | [Claim Timeout Refund (Buyer after deadline)](" + refURL + ")\n\n")
	}
	if e.Status == StatusDisputed {
		r70 := linkTo("ResolveDispute").AddArgs("escrowID", idStr, "contractorBps", "7000", "ruling", "70/30 settlement ruling").URL()
		b.WriteString("## Arbiter Action\n\n")
		b.WriteString("[Resolve Dispute via txlink](" + r70 + ")\n\n")
	}

	b.WriteString("## Immutable Audit Log\n\n")
	b.WriteString("| Block | Action | Actor | Amount | Note |\n")
	b.WriteString("| --- | --- | --- | --- | --- |\n")
	for _, ev := range e.Events {
		b.WriteString("| `" + strconv.FormatInt(ev.Height, 10) + "` | `" + ev.Action + "` | `" + shortAddr(ev.Actor) + "` | `" + oathmath.FormatGNOT(ev.Amount) + "` | " + ev.Note + " |\n")
	}

	res.Write(b.String())
}

func renderStateJSON(res *mux.ResponseWriter, _ *mux.Request) {
	active, disputed, settled := countByStatus()
	vaultBal := VaultBalance()
	locked := TotalLocked()
	solventStr := "false"
	if vaultBal >= locked {
		solventStr = "true"
	}

	var b strings.Builder
	b.WriteString("{")
	b.WriteString(`"realmPath":"` + oathmath.EscapeJSON(realmPkgPath) + `",`)
	b.WriteString(`"vaultAddress":"` + oathmath.EscapeJSON(chain.PackageAddress(realmPkgPath).String()) + `",`)
	b.WriteString(`"chainHeight":` + strconv.FormatInt(runtime.ChainHeight(), 10) + `,`)
	b.WriteString(`"totalEscrows":` + strconv.Itoa(len(escrows)) + `,`)
	b.WriteString(`"activeCount":` + strconv.Itoa(active) + `,`)
	b.WriteString(`"disputedCount":` + strconv.Itoa(disputed) + `,`)
	b.WriteString(`"settledCount":` + strconv.Itoa(settled) + `,`)
	b.WriteString(`"totalDeposited":` + strconv.FormatInt(totalDeposited, 10) + `,`)
	b.WriteString(`"totalReleased":` + strconv.FormatInt(totalReleased, 10) + `,`)
	b.WriteString(`"totalRefunded":` + strconv.FormatInt(totalRefunded, 10) + `,`)
	b.WriteString(`"totalLocked":` + strconv.FormatInt(locked, 10) + `,`)
	b.WriteString(`"vaultBalance":` + strconv.FormatInt(vaultBal, 10) + `,`)
	b.WriteString(`"solvent":` + solventStr + `,`)
	b.WriteString(`"escrows":[`)

	for i, e := range escrows {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString("{")
		b.WriteString(`"id":` + strconv.Itoa(e.ID) + `,`)
		b.WriteString(`"title":"` + oathmath.EscapeJSON(e.Title) + `",`)
		b.WriteString(`"summary":"` + oathmath.EscapeJSON(e.Summary) + `",`)
		b.WriteString(`"buyer":"` + oathmath.EscapeJSON(e.Buyer.String()) + `",`)
		b.WriteString(`"contractor":"` + oathmath.EscapeJSON(e.Contractor.String()) + `",`)
		b.WriteString(`"arbiter":"` + oathmath.EscapeJSON(e.Arbiter.String()) + `",`)
		b.WriteString(`"totalAmount":` + strconv.FormatInt(e.TotalAmount, 10) + `,`)
		b.WriteString(`"releasedAmount":` + strconv.FormatInt(e.ReleasedAmount, 10) + `,`)
		b.WriteString(`"refundedAmount":` + strconv.FormatInt(e.RefundedAmount, 10) + `,`)
		b.WriteString(`"remainingAmount":` + strconv.FormatInt(e.Remaining(), 10) + `,`)
		b.WriteString(`"createdHeight":` + strconv.FormatInt(e.CreatedHeight, 10) + `,`)
		b.WriteString(`"deadlineHeight":` + strconv.FormatInt(e.DeadlineHeight, 10) + `,`)
		b.WriteString(`"status":"` + oathmath.EscapeJSON(e.Status) + `",`)
		b.WriteString(`"disputeReason":"` + oathmath.EscapeJSON(e.DisputeReason) + `",`)
		b.WriteString(`"disputeRaisedBy":"` + oathmath.EscapeJSON(e.DisputeRaisedBy.String()) + `",`)
		b.WriteString(`"rulingNote":"` + oathmath.EscapeJSON(e.RulingNote) + `",`)
		b.WriteString(`"rulingContractorBps":` + strconv.FormatInt(e.RulingContractorBps, 10) + `,`)

		b.WriteString(`"milestones":[`)
		for j, m := range e.Milestones {
			if j > 0 {
				b.WriteByte(',')
			}
			b.WriteString("{")
			b.WriteString(`"index":` + strconv.Itoa(m.Index) + `,`)
			b.WriteString(`"title":"` + oathmath.EscapeJSON(m.Title) + `",`)
			b.WriteString(`"amount":` + strconv.FormatInt(m.Amount, 10) + `,`)
			b.WriteString(`"status":"` + oathmath.EscapeJSON(m.Status) + `",`)
			b.WriteString(`"proofURI":"` + oathmath.EscapeJSON(m.ProofURI) + `",`)
			b.WriteString(`"artifactSHA256":"` + oathmath.EscapeJSON(m.ArtifactSHA256) + `",`)
			b.WriteString(`"deliveryNote":"` + oathmath.EscapeJSON(m.DeliveryNote) + `",`)
			b.WriteString(`"submittedHeight":` + strconv.FormatInt(m.SubmittedHeight, 10) + `,`)
			b.WriteString(`"releasedHeight":` + strconv.FormatInt(m.ReleasedHeight, 10))
			b.WriteString("}")
		}
		b.WriteString(`],"events":[`)
		for k, ev := range e.Events {
			if k > 0 {
				b.WriteByte(',')
			}
			b.WriteString("{")
			b.WriteString(`"height":` + strconv.FormatInt(ev.Height, 10) + `,`)
			b.WriteString(`"actor":"` + oathmath.EscapeJSON(ev.Actor.String()) + `",`)
			b.WriteString(`"action":"` + oathmath.EscapeJSON(ev.Action) + `",`)
			b.WriteString(`"amount":` + strconv.FormatInt(ev.Amount, 10) + `,`)
			b.WriteString(`"note":"` + oathmath.EscapeJSON(ev.Note) + `"`)
			b.WriteString("}")
		}
		b.WriteString("]}")
	}
	b.WriteString("]}")
	res.Write(b.String())
}

