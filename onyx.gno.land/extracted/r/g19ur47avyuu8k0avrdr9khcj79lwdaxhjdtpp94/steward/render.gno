package steward

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g19ur47avyuu8k0avrdr9khcj79lwdaxhjdtpp94/steward/policy"
	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/seqid/v0"
)

const pageSize = 15

var router = initRouter()

func initRouter() *mux.Router {
	r := mux.NewRouter()
	r.HandleFunc("", renderHome)
	r.HandleFunc("vault/{id}", renderVault)
	r.HandleFunc("vault/{id}/mandate/{mid}", renderMandate)
	r.HandleFunc("escrow/{eid}", renderEscrow)
	r.HandleFunc("audit", renderAudit)
	return r
}

// Render serves Steward's interactive gnoweb interface.
func Render(path string) string {
	return router.Render(path)
}

const defaultRealmPath = "gno.land/r/g19ur47avyuu8k0avrdr9khcj79lwdaxhjdtpp94/steward"

func realmRelPrefix() string {
	pkg := unsafe.CurrentRealm().PkgPath()
	if pkg == "" {
		pkg = defaultRealmPath
	}
	domain := runtime.ChainDomain()
	if strings.HasPrefix(pkg, domain+"/") {
		return "/" + strings.TrimPrefix(pkg, domain+"/")
	}
	return "/" + pkg
}

func renderNav(active string) string {
	base := realmRelPrefix()
	return md.Paragraph(
		md.Link("Dashboard", base) + " · " +
			md.Link("Audit Log", base+":audit") + " · " +
			md.Link("Create Vault", txlink.NewLink("CreateVault").AddArgs("label", "Ops Treasury", "guardian", "", "defaultTimelockBlocks", "10").SetSend("1000000ugnot").URL()) + " · " +
			"View: " + md.InlineCode(active),
	)
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var sb strings.Builder
	sb.WriteString(md.H1("Steward — Policy-Bounded Treasury Firewalls & Milestone Escrows"))
	sb.WriteString(md.Paragraph("Non-custodial spending guardrails, native `GetSessionInfo()` session-key caps, timelock escalations, and hash-verified milestone escrows for Gno.land DAOs and autonomous agents."))
	sb.WriteString(renderNav("dashboard"))

	// KPI strip rendered cleanly in gnoweb columns.
	sb.WriteString(md.ColumnsN([]string{
		md.Bold("Vaults Guarded") + "\n\n" + strconv.Itoa(vaults.Size()),
		md.Bold("TVL (ugnot)") + "\n\n" + strconv.FormatInt(totalTrackedUgnot, 10),
		md.Bold("Active Mandates") + "\n\n" + strconv.Itoa(mandates.Size()),
		md.Bold("Escrows / Disbursed") + "\n\n" + strconv.Itoa(escrows.Size()) + " / " + strconv.FormatInt(totalDisbursed, 10) + " ugnot",
	}, 4, false))
	sb.WriteString("\n")

	sb.WriteString(md.H2("Vault Directory"))
	if vaults.Size() == 0 {
		sb.WriteString(md.Paragraph("No vaults created yet. " + md.Link("Create the first Steward Vault", txlink.NewLink("CreateVault").AddArgs("label", "DAO Ops Vault", "guardian", "", "defaultTimelockBlocks", "10").SetSend("5000000ugnot").URL())))
		res.Write(sb.String())
		return
	}

	page := parsePage(req.Query.Get("page"))
	offset := (page - 1) * pageSize
	base := realmRelPrefix()

	sb.WriteString("| ID | Vault | Owner | Status | Available (ugnot) | Escrow Locked | Timelock Locked | Mandates |\n")
	sb.WriteString("|---:|---|---|---|---|---|---|---:|\n")

	vaults.ReverseIterateByOffset(offset, pageSize, func(_ string, val any) bool {
		v := val.(*Vault)
		status := "ACTIVE"
		if v.Frozen {
			status = "FROZEN"
		}
		vLink := md.Link("#"+strconv.FormatUint(v.ID, 10)+" "+v.Label, base+":vault/"+strconv.FormatUint(v.ID, 10))
		sb.WriteString("| " + strconv.FormatUint(v.ID, 10) +
			" | " + vLink +
			" | " + sanitize.TableCell(shortAddr(v.Ownership.Owner())) +
			" | " + status +
			" | " + strconv.FormatInt(v.Available, 10) +
			" | " + strconv.FormatInt(v.EscrowLocked, 10) +
			" | " + strconv.FormatInt(v.TimelockLocked, 10) +
			" | " + strconv.Itoa(len(v.MandateIDs)) + " |\n")
		return false
	})
	sb.WriteString("\n")
	sb.WriteString(renderPagination(base, page, vaults.Size()))
	res.Write(sb.String())
}

func renderVault(res *mux.ResponseWriter, req *mux.Request) {
	id, ok := parseUint64(req.GetVar("id"))
	if !ok {
		res.Write(md.H1("Invalid Vault ID"))
		return
	}
	v := getVault(id)
	if v == nil {
		res.Write(md.H1("Vault #" + strconv.FormatUint(id, 10) + " Not Found"))
		return
	}

	base := realmRelPrefix()
	status := "ACTIVE"
	if v.Frozen {
		status = "FROZEN (Circuit Breaker Active)"
	}

	var sb strings.Builder
	sb.WriteString(md.H1("Vault #" + strconv.FormatUint(v.ID, 10) + ": " + sanitize.InlineText(v.Label)))
	sb.WriteString(renderNav("vault/" + strconv.FormatUint(v.ID, 10)))

	// Actions bar
	actions := []string{
		md.Link("Deposit ugnot", txlink.NewLink("Deposit").AddArgs("vaultID", strconv.FormatUint(v.ID, 10)).SetSend("1000000ugnot").URL()),
		md.Link("Create Mandate", txlink.NewLink("CreateMandate").AddArgs("vaultID", strconv.FormatUint(v.ID, 10)).URL()),
		md.Link("Create Escrow", txlink.NewLink("CreateEscrow").AddArgs("vaultID", strconv.FormatUint(v.ID, 10)).URL()),
	}
	if v.Frozen {
		actions = append(actions, md.Link("Unfreeze Vault", txlink.NewLink("UnfreezeVault").AddArgs("vaultID", strconv.FormatUint(v.ID, 10)).URL()))
	} else {
		actions = append(actions, md.Link("Emergency Freeze", txlink.NewLink("FreezeVault").AddArgs("vaultID", strconv.FormatUint(v.ID, 10)).URL()))
	}
	sb.WriteString(md.Paragraph(strings.Join(actions, " · ")))

	sb.WriteString(md.ColumnsN([]string{
		md.Bold("Status") + "\n\n" + status,
		md.Bold("Available") + "\n\n" + strconv.FormatInt(v.Available, 10) + " ugnot",
		md.Bold("Escrow Locked") + "\n\n" + strconv.FormatInt(v.EscrowLocked, 10) + " ugnot",
		md.Bold("Timelock Reserved") + "\n\n" + strconv.FormatInt(v.TimelockLocked, 10) + " ugnot",
	}, 4, false))
	sb.WriteString("\n")

	guardianStr := "(none)"
	if v.Guardian != "" {
		guardianStr = v.Guardian.String()
	}
	sb.WriteString(md.BulletList([]string{
		md.Bold("Owner:") + " " + sanitize.InlineCode(v.Ownership.Owner().String()),
		md.Bold("Guardian:") + " " + sanitize.InlineCode(guardianStr),
		md.Bold("Timelock Delay:") + " " + strconv.FormatInt(v.DefaultTimelockBlocks, 10) + " blocks",
		md.Bold("Total Deposited / Spent:") + " " + strconv.FormatInt(v.TotalDeposited, 10) + " / " + strconv.FormatInt(v.TotalSpent, 10) + " ugnot",
	}))
	sb.WriteString("\n")

	// Mandates table
	sb.WriteString(md.H2("Delegated Mandates"))
	if len(v.MandateIDs) == 0 {
		sb.WriteString(md.Paragraph("No mandates configured on this vault."))
	} else {
		h := runtime.ChainHeight()
		sb.WriteString("| ID | Label | Delegate | Max/Tx | Window Used / Cap | Resets In | Session Mode | State |\n")
		sb.WriteString("|---:|---|---|---:|---|---:|---|---|\n")
		for _, mid := range v.MandateIDs {
			m := getMandate(mid)
			if m == nil {
				continue
			}
			spent, _, resetsIn := m.Tracker.EffectiveWindowState(m.Rule, h)
			state := "ACTIVE"
			if m.Revoked {
				state = "REVOKED"
			} else if m.Rule.ExpiryHeight > 0 && h > m.Rule.ExpiryHeight {
				state = "EXPIRED"
			}
			mLink := md.Link("#"+strconv.FormatUint(m.ID, 10)+" "+m.Label, base+":vault/"+strconv.FormatUint(v.ID, 10)+"/mandate/"+strconv.FormatUint(m.ID, 10))
			sb.WriteString("| " + strconv.FormatUint(m.ID, 10) +
				" | " + mLink +
				" | " + sanitize.TableCell(shortAddr(m.Delegate)) +
				" | " + strconv.FormatInt(m.Rule.MaxPerTx, 10) +
				" | " + strconv.FormatInt(spent, 10) + " / " + strconv.FormatInt(m.Rule.WindowCap, 10) +
				" | " + strconv.FormatInt(resetsIn, 10) + " blks" +
				" | " + sessionModeLabel(m.Rule.SessionMode) +
				" | " + state + " |\n")
		}
		sb.WriteString("\n")
	}

	// Queued Timelock Proposals
	sb.WriteString(md.H2("Timelock Spend Queue"))
	if len(v.ProposalIDs) == 0 {
		sb.WriteString(md.Paragraph("No timelocked spend proposals."))
	} else {
		h := runtime.ChainHeight()
		sb.WriteString("| Proposal | Mandate | Recipient | Amount (ugnot) | Ready At | Status | Actions |\n")
		sb.WriteString("|---:|---:|---|---:|---:|---|---|\n")
		for i := len(v.ProposalIDs) - 1; i >= 0; i-- {
			p := getProposal(v.ProposalIDs[i])
			if p == nil {
				continue
			}
			act := "-"
			if p.Status == ProposalPending {
				execLink := md.Link("Execute", txlink.NewLink("ExecuteQueuedSpend").AddArgs("proposalID", strconv.FormatUint(p.ID, 10)).URL())
				vetoLink := md.Link("Veto", txlink.NewLink("VetoQueuedSpend").AddArgs("proposalID", strconv.FormatUint(p.ID, 10), "reason", "Guardian veto").URL())
				if h >= p.ExecuteAfterHeight {
					act = execLink + " / " + vetoLink
				} else {
					act = "Wait " + strconv.FormatInt(p.ExecuteAfterHeight-h, 10) + " blks / " + vetoLink
				}
			}
			sb.WriteString("| #" + strconv.FormatUint(p.ID, 10) +
				" | #" + strconv.FormatUint(p.MandateID, 10) +
				" | " + sanitize.TableCell(shortAddr(p.To)) +
				" | " + strconv.FormatInt(p.Amount, 10) +
				" | " + strconv.FormatInt(p.ExecuteAfterHeight, 10) +
				" | " + p.Status +
				" | " + act + " |\n")
		}
		sb.WriteString("\n")
	}

	// Escrows table
	sb.WriteString(md.H2("Milestone Escrows"))
	if len(v.EscrowIDs) == 0 {
		sb.WriteString(md.Paragraph("No escrows funded from this vault."))
	} else {
		sb.WriteString("| ID | Milestone | Worker | Amount (ugnot) | Deadline | Status |\n")
		sb.WriteString("|---:|---|---|---:|---:|---|\n")
		for i := len(v.EscrowIDs) - 1; i >= 0; i-- {
			e := getEscrow(v.EscrowIDs[i])
			if e == nil {
				continue
			}
			eLink := md.Link("#"+strconv.FormatUint(e.ID, 10)+" "+e.Title, base+":escrow/"+strconv.FormatUint(e.ID, 10))
			sb.WriteString("| " + strconv.FormatUint(e.ID, 10) +
				" | " + eLink +
				" | " + sanitize.TableCell(shortAddr(e.Worker)) +
				" | " + strconv.FormatInt(e.Amount, 10) +
				" | " + strconv.FormatInt(e.DeadlineHeight, 10) +
				" | " + e.Status + " |\n")
		}
		sb.WriteString("\n")
	}

	res.Write(sb.String())
}

func renderMandate(res *mux.ResponseWriter, req *mux.Request) {
	vid, ok1 := parseUint64(req.GetVar("id"))
	mid, ok2 := parseUint64(req.GetVar("mid"))
	if !ok1 || !ok2 {
		res.Write(md.H1("Invalid Vault or Mandate ID"))
		return
	}
	v := getVault(vid)
	m := getMandate(mid)
	if v == nil || m == nil || m.VaultID != vid {
		res.Write(md.H1("Mandate Not Found"))
		return
	}

	h := runtime.ChainHeight()
	spent, txs, resetsIn := m.Tracker.EffectiveWindowState(m.Rule, h)
	base := realmRelPrefix()

	var sb strings.Builder
	sb.WriteString(md.H1("Mandate #" + strconv.FormatUint(m.ID, 10) + ": " + sanitize.InlineText(m.Label)))
	sb.WriteString(renderNav("vault/" + strconv.FormatUint(vid, 10) + "/mandate/" + strconv.FormatUint(mid, 10)))
	sb.WriteString(md.Paragraph(md.Link("Back to Vault #"+strconv.FormatUint(vid, 10), base+":vault/"+strconv.FormatUint(vid, 10)) + " · " +
		md.Link("Spend via Mandate", txlink.NewLink("Spend").AddArgs("vaultID", strconv.FormatUint(vid, 10), "mandateID", strconv.FormatUint(mid, 10)).URL()) + " · " +
		md.Link("Revoke Mandate", txlink.NewLink("RevokeMandate").AddArgs("vaultID", strconv.FormatUint(vid, 10), "mandateID", strconv.FormatUint(mid, 10)).URL())))

	sb.WriteString(md.BulletList([]string{
		md.Bold("Delegate:") + " " + sanitize.InlineCode(m.Delegate.String()),
		md.Bold("Revoked:") + " " + boolStr(m.Revoked),
		md.Bold("Per-Tx Cap:") + " " + strconv.FormatInt(m.Rule.MaxPerTx, 10) + " ugnot",
		md.Bold("Rolling Window Spend:") + " " + strconv.FormatInt(spent, 10) + " / " + strconv.FormatInt(m.Rule.WindowCap, 10) + " ugnot (every " + strconv.FormatInt(m.Rule.WindowBlocks, 10) + " blocks, resets in " + strconv.FormatInt(resetsIn, 10) + ")",
		md.Bold("Window Tx Count:") + " " + strconv.FormatInt(txs, 10) + " / " + strconv.FormatInt(m.Rule.MaxTxsPerWindow, 10),
		md.Bold("Timelock Threshold:") + " " + strconv.FormatInt(m.Rule.TimelockThreshold, 10) + " ugnot",
		md.Bold("Expiry Height:") + " " + strconv.FormatInt(m.Rule.ExpiryHeight, 10) + " (current " + strconv.FormatInt(h, 10) + ")",
		md.Bold("Destination Policy:") + " " + destModeLabel(m.Rule.DestMode),
		md.Bold("Allowlist:") + " " + sanitize.InlineCode(policy.FormatAddressCSV(m.Rule.Allowlist)),
		md.Bold("Denylist:") + " " + sanitize.InlineCode(policy.FormatAddressCSV(m.Rule.Denylist)),
		md.Bold("Session-Key Mode:") + " " + sessionModeLabel(m.Rule.SessionMode) + " (per-tx " + strconv.FormatInt(m.Rule.SessionPerTxCap, 10) + ", cumulative " + strconv.FormatInt(m.Rule.SessionTotalCap, 10) + ")",
		md.Bold("Lifetime Total Spent:") + " " + strconv.FormatInt(m.Tracker.TotalSpent, 10) + " ugnot across " + strconv.FormatInt(m.Tracker.TotalTxCount, 10) + " txs",
	}))
	res.Write(sb.String())
}

func renderEscrow(res *mux.ResponseWriter, req *mux.Request) {
	eid, ok := parseUint64(req.GetVar("eid"))
	if !ok {
		res.Write(md.H1("Invalid Escrow ID"))
		return
	}
	e := getEscrow(eid)
	if e == nil {
		res.Write(md.H1("Escrow Not Found"))
		return
	}

	h := runtime.ChainHeight()
	base := realmRelPrefix()
	remBlocks := e.DeadlineHeight - h
	if remBlocks < 0 {
		remBlocks = 0
	}

	var sb strings.Builder
	sb.WriteString(md.H1("Escrow #" + strconv.FormatUint(e.ID, 10) + ": " + sanitize.InlineText(e.Title)))
	sb.WriteString(renderNav("escrow/" + strconv.FormatUint(e.ID, 10)))

	actions := []string{
		md.Link("Back to Vault #"+strconv.FormatUint(e.VaultID, 10), base+":vault/"+strconv.FormatUint(e.VaultID, 10)),
	}
	if e.Status == EscrowOpen {
		actions = append(actions,
			md.Link("Submit Deliverable", txlink.NewLink("SubmitDeliverable").AddArgs("escrowID", strconv.FormatUint(e.ID, 10)).URL()),
			md.Link("Dispute", txlink.NewLink("DisputeEscrow").AddArgs("escrowID", strconv.FormatUint(e.ID, 10)).URL()),
		)
		if h > e.DeadlineHeight {
			actions = append(actions, md.Link("Reclaim Expired", txlink.NewLink("ReclaimExpiredEscrow").AddArgs("escrowID", strconv.FormatUint(e.ID, 10)).URL()))
		}
	} else if e.Status == EscrowSubmitted {
		actions = append(actions,
			md.Link("Approve & Release", txlink.NewLink("ApproveEscrow").AddArgs("escrowID", strconv.FormatUint(e.ID, 10)).URL()),
			md.Link("Dispute", txlink.NewLink("DisputeEscrow").AddArgs("escrowID", strconv.FormatUint(e.ID, 10)).URL()),
		)
	} else if e.Status == EscrowDisputed {
		actions = append(actions,
			md.Link("Award Worker (Arbiter)", txlink.NewLink("ResolveDispute").AddArgs("escrowID", strconv.FormatUint(e.ID, 10), "awardToWorker", "true").URL()),
			md.Link("Refund Vault (Arbiter)", txlink.NewLink("ResolveDispute").AddArgs("escrowID", strconv.FormatUint(e.ID, 10), "awardToWorker", "false").URL()),
		)
	}
	sb.WriteString(md.Paragraph(strings.Join(actions, " · ")))

	proofStr := "(not submitted)"
	if e.ProofHash != "" {
		proofStr = sanitize.InlineCode(e.ProofHash)
	}
	artifactLine := "(none)"
	if e.ArtifactURI != "" {
		artifactLine = md.Link(e.ArtifactURI, e.ArtifactURI)
	}

	sb.WriteString(md.BulletList([]string{
		md.Bold("Status:") + " " + e.Status,
		md.Bold("Amount Locked:") + " " + strconv.FormatInt(e.Amount, 10) + " ugnot",
		md.Bold("Worker:") + " " + sanitize.InlineCode(e.Worker.String()),
		md.Bold("Arbiter:") + " " + sanitize.InlineCode(e.Arbiter.String()),
		md.Bold("Spec Hash:") + " " + sanitize.InlineCode(e.SpecHash),
		md.Bold("Deliverable Proof Hash:") + " " + proofStr,
		md.Bold("Artifact URI:") + " " + artifactLine,
		md.Bold("Deadline Height:") + " " + strconv.FormatInt(e.DeadlineHeight, 10) + " (" + strconv.FormatInt(remBlocks, 10) + " blocks remaining)",
	}))
	if e.DisputeReason != "" {
		sb.WriteString(md.H3("Dispute Reason"))
		sb.WriteString(md.Blockquote(e.DisputeReason))
	}
	res.Write(sb.String())
}

func renderAudit(res *mux.ResponseWriter, req *mux.Request) {
	var sb strings.Builder
	sb.WriteString(md.H1("Steward Global Audit Log"))
	sb.WriteString(renderNav("audit"))

	if audits.Size() == 0 {
		sb.WriteString(md.Paragraph("No audit events recorded yet."))
		res.Write(sb.String())
		return
	}

	page := parsePage(req.Query.Get("page"))
	offset := (page - 1) * pageSize
	base := realmRelPrefix()

	sb.WriteString("| # | Height | Vault | Event | Actor | Target | Amount (ugnot) | Summary |\n")
	sb.WriteString("|---:|---:|---:|---|---|---|---:|---|\n")

	audits.ReverseIterateByOffset(offset, pageSize, func(_ string, val any) bool {
		a := val.(*AuditEntry)
		vLink := md.Link("#"+strconv.FormatUint(a.VaultID, 10), base+":vault/"+strconv.FormatUint(a.VaultID, 10))
		targetDisp := shortString(a.Target)
		sb.WriteString("| " + strconv.FormatUint(a.ID, 10) +
			" | " + strconv.FormatInt(a.Height, 10) +
			" | " + vLink +
			" | " + sanitize.TableCell(a.Kind) +
			" | " + sanitize.TableCell(shortAddr(a.Actor)) +
			" | " + sanitize.TableCell(targetDisp) +
			" | " + strconv.FormatInt(a.Amount, 10) +
			" | " + sanitize.TableCell(a.Summary) + " |\n")
		return false
	})
	sb.WriteString("\n")
	sb.WriteString(renderPagination(base+":audit", page, audits.Size()))
	res.Write(sb.String())
}

func parsePage(raw string) int {
	if raw == "" {
		return 1
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n < 1 {
		return 1
	}
	return n
}

func parseUint64(raw string) (uint64, bool) {
	n, err := strconv.ParseUint(raw, 10, 64)
	if err != nil || n == 0 {
		return 0, false
	}
	return n, true
}

func renderPagination(base string, page int, total int) string {
	var parts []string
	if page > 1 {
		parts = append(parts, md.Link("Prev", base+"?page="+strconv.Itoa(page-1)))
	}
	if page*pageSize < total {
		parts = append(parts, md.Link("Next", base+"?page="+strconv.Itoa(page+1)))
	}
	if len(parts) == 0 {
		return ""
	}
	return md.Paragraph(strings.Join(parts, " · "))
}

func shortAddr(a address) string {
	return shortString(a.String())
}

func shortString(s string) string {
	if len(s) <= 18 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func destModeLabel(mode uint8) string {
	switch mode {
	case policy.DestOpen:
		return "OPEN"
	case policy.DestAllowlist:
		return "ALLOWLIST"
	case policy.DestDenylist:
		return "DENYLIST"
	default:
		return "UNKNOWN"
	}
}

func sessionModeLabel(mode uint8) string {
	switch mode {
	case policy.SessionForbidden:
		return "FORBIDDEN"
	case policy.SessionBounded:
		return "BOUNDED"
	case policy.SessionAny:
		return "ANY"
	default:
		return "UNKNOWN"
	}
}

// Keep seqid imported cleanly in render if needed for ID checks.
var _ = seqid.ID(0)
