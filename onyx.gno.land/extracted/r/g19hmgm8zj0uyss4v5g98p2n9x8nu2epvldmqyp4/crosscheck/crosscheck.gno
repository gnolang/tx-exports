package crosscheck

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	EventAuditRegistered   = "AuditRegistered"
	EventAuditChallenged   = "AuditChallenged"
	EventChallengeResolved = "ChallengeResolved"
	EventAuditorUpdated    = "AuditorUpdated"
	EventOwnerProposed     = "OwnerProposed"
	EventOwnerAccepted     = "OwnerAccepted"

	maxRenderRows = 25
)

// AuditRecord stores an on-chain Interrealm Phase-3 security attestation.
type AuditRecord struct {
	TargetPkg      string
	Digest         string
	Score          int
	Status         string
	PreviousStatus string
	Critical       int
	High           int
	Medium         int
	Low            int
	Summary        string
	Auditor        address
	Height         int64
	Revision       int
	ChallengeOpen  bool
}

// Challenge stores an active or resolved community counterexample dispute.
type Challenge struct {
	TargetPkg      string
	Challenger     address
	RuleID         string
	Evidence       string
	OpenedAtHeight int64
	Resolved       bool
	Upheld         bool
	ResolutionNote string
	ResolvedBy     address
}

var (
	owner        address
	pendingOwner address
	auditors     = avl.NewTree() // addr.String() -> bool
	records      = avl.NewTree() // targetPkg -> *AuditRecord
	challenges   = avl.NewTree() // targetPkg -> *Challenge
)

func init(cur realm) {
	owner = cur.Previous().Address()
	auditors.Set(owner.String(), true)
}

func assertOwner(caller address) {
	if caller != owner {
		panic("crosscheck: caller is not registry owner")
	}
}

func assertAuthorizedAuditor(caller address) {
	if caller == owner {
		return
	}
	raw := auditors.Get(caller.String())
	if raw == nil {
		panic("crosscheck: caller is not an authorized auditor")
	}
	if active, ok := raw.(bool); !ok || !active {
		panic("crosscheck: auditor authorization revoked")
	}
}

func computeVerdict(score, critical, high, medium int) string {
	if critical > 0 || score < 60 {
		return StatusBlock
	}
	if high > 0 || medium > 0 || score < 90 {
		return StatusWarn
	}
	return StatusVerified
}

// Owner returns the current registry owner address.
func Owner() address {
	return owner
}

// PendingOwner returns the proposed next owner awaiting acceptance.
func PendingOwner() address {
	return pendingOwner
}

// ProposeOwner initiates a two-step ownership transfer.
func ProposeOwner(cur realm, next address) {
	caller := cur.Previous().Address()
	assertOwner(caller)
	if !next.IsValid() {
		panic("crosscheck: invalid next owner address")
	}
	pendingOwner = next
	chain.Emit(EventOwnerProposed, "owner", caller.String(), "pending", next.String())
}

// AcceptOwnership completes the two-step ownership transfer by the proposed owner.
func AcceptOwnership(cur realm) {
	caller := cur.Previous().Address()
	if pendingOwner == "" || caller != pendingOwner {
		panic("crosscheck: caller is not pending owner")
	}
	prev := owner
	owner = pendingOwner
	pendingOwner = ""
	auditors.Set(owner.String(), true)
	chain.Emit(EventOwnerAccepted, "previous", prev.String(), "owner", owner.String())
}

// AuthorizeAuditor grants or revokes audit-registration rights for an address.
func AuthorizeAuditor(cur realm, auditor address, active bool) {
	caller := cur.Previous().Address()
	assertOwner(caller)
	if !auditor.IsValid() {
		panic("crosscheck: invalid auditor address")
	}
	auditors.Set(auditor.String(), active)
	state := "revoked"
	if active {
		state = "active"
	}
	chain.Emit(EventAuditorUpdated, "auditor", auditor.String(), "state", state)
}

// IsAuthorizedAuditor reports whether addr may submit or resolve audits.
func IsAuthorizedAuditor(addr address) bool {
	if addr == owner {
		return true
	}
	raw := auditors.Get(addr.String())
	if raw == nil {
		return false
	}
	active, ok := raw.(bool)
	return ok && active
}

// RegisterAudit publishes or updates a deterministic CrossCheck security attestation on-chain.
func RegisterAudit(
	cur realm,
	targetPkg string,
	digest string,
	score int,
	critical int,
	high int,
	medium int,
	low int,
	summary string,
) {
	caller := cur.Previous().Address()
	assertAuthorizedAuditor(caller)

	targetPkg = strings.TrimSpace(targetPkg)
	if targetPkg == "" || !strings.HasPrefix(targetPkg, "gno.land/") {
		panic("crosscheck: targetPkg must start with gno.land/")
	}
	if !strings.HasPrefix(digest, "sha256:") || len(digest) < 15 {
		panic("crosscheck: digest must be a sha256:<hex> attestation hash")
	}
	if score < 0 || score > 100 {
		panic("crosscheck: score must be between 0 and 100")
	}
	if critical < 0 || high < 0 || medium < 0 || low < 0 {
		panic("crosscheck: finding counts must be non-negative")
	}

	rev := 1
	if prev := GetRecord(targetPkg); prev != nil {
		rev = prev.Revision + 1
	}

	status := computeVerdict(score, critical, high, medium)
	rec := &AuditRecord{
		TargetPkg:      targetPkg,
		Digest:         digest,
		Score:          score,
		Status:         status,
		PreviousStatus: status,
		Critical:       critical,
		High:           high,
		Medium:         medium,
		Low:            low,
		Summary:        strings.TrimSpace(summary),
		Auditor:        caller,
		Height:         runtime.ChainHeight(),
		Revision:       rev,
		ChallengeOpen:  false,
	}
	records.Set(targetPkg, rec)
	chain.Emit(
		EventAuditRegistered,
		"pkg", targetPkg,
		"status", status,
		"score", ufmt.Sprintf("%d", score),
		"digest", digest,
	)
}

// ChallengeAudit allows any user or realm to submit a counterexample disputing an audited realm.
func ChallengeAudit(cur realm, targetPkg, ruleID, evidence string) {
	caller := cur.Previous().Address()
	targetPkg = strings.TrimSpace(targetPkg)
	ruleID = strings.TrimSpace(ruleID)
	evidence = strings.TrimSpace(evidence)

	rec := GetRecord(targetPkg)
	if rec == nil {
		panic("crosscheck: cannot challenge unaudited package")
	}
	if rec.ChallengeOpen {
		panic("crosscheck: an active challenge is already open for this package")
	}
	if ruleID == "" || evidence == "" {
		panic("crosscheck: ruleID and evidence are required")
	}

	rec.PreviousStatus = rec.Status
	rec.Status = StatusDisputed
	rec.ChallengeOpen = true
	records.Set(targetPkg, rec)

	ch := &Challenge{
		TargetPkg:      targetPkg,
		Challenger:     caller,
		RuleID:         ruleID,
		Evidence:       evidence,
		OpenedAtHeight: runtime.ChainHeight(),
		Resolved:       false,
	}
	challenges.Set(targetPkg, ch)

	chain.Emit(
		EventAuditChallenged,
		"pkg", targetPkg,
		"challenger", caller.String(),
		"rule", ruleID,
	)
}

// ResolveChallenge closes an open challenge: upheld disputes downgrade the realm to BLOCK;
// dismissed disputes restore its prior certification status.
func ResolveChallenge(cur realm, targetPkg string, upheld bool, resolutionNote string) {
	caller := cur.Previous().Address()
	assertAuthorizedAuditor(caller)

	targetPkg = strings.TrimSpace(targetPkg)
	rec := GetRecord(targetPkg)
	if rec == nil || !rec.ChallengeOpen {
		panic("crosscheck: no active challenge for package")
	}
	ch := GetChallenge(targetPkg)
	if ch == nil {
		panic("crosscheck: challenge record missing")
	}

	ch.Resolved = true
	ch.Upheld = upheld
	ch.ResolutionNote = strings.TrimSpace(resolutionNote)
	ch.ResolvedBy = caller
	challenges.Set(targetPkg, ch)

	rec.ChallengeOpen = false
	if upheld {
		rec.Status = StatusBlock
		rec.Score = 0
		rec.Critical++
	} else {
		rec.Status = rec.PreviousStatus
	}
	records.Set(targetPkg, rec)

	outcome := "dismissed"
	if upheld {
		outcome = "upheld"
	}
	chain.Emit(
		EventChallengeResolved,
		"pkg", targetPkg,
		"outcome", outcome,
		"status", rec.Status,
	)
}

// GetRecord returns the latest on-chain AuditRecord for targetPkg, or nil if unaudited.
func GetRecord(targetPkg string) *AuditRecord {
	raw := records.Get(strings.TrimSpace(targetPkg))
	if raw == nil {
		return nil
	}
	rec, _ := raw.(*AuditRecord)
	return rec
}

// GetChallenge returns the latest Challenge for targetPkg, or nil if none exists.
func GetChallenge(targetPkg string) *Challenge {
	raw := challenges.Get(strings.TrimSpace(targetPkg))
	if raw == nil {
		return nil
	}
	ch, _ := raw.(*Challenge)
	return ch
}

// TotalAudits returns the number of realms registered in the CrossCheck ledger.
func TotalAudits() int {
	return records.Size()
}

// Render displays the CrossCheck gnoweb ledger, single-realm audit report, or embeddable SVG trust badge.
func Render(path string) string {
	cleanPath := strings.TrimSpace(path)
	if strings.HasPrefix(cleanPath, "badge/") {
		target := strings.TrimPrefix(cleanPath, "badge/")
		return renderBadgePage(target)
	}
	if strings.HasPrefix(cleanPath, "audit/") {
		target := strings.TrimPrefix(cleanPath, "audit/")
		return renderAuditDetail(target)
	}
	return renderHome()
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# CrossCheck — Gno Interrealm Phase-3 Security Registry\n\n")
	sb.WriteString("On-chain attestation ledger, community challenge protocol, and embeddable `gnoweb` SVG trust badges for Gno.land realms.\n\n")
	sb.WriteString(ufmt.Sprintf("- **Registry Owner:** `%s`\n", sanitize.InlineText(owner.String())))
	sb.WriteString(ufmt.Sprintf("- **Audited Realms:** `%d`\n", records.Size()))
	sb.WriteString(ufmt.Sprintf("- **Page Cap:** `%d` rows per render (bounded AVL iteration)\n\n", maxRenderRows))

	if records.Size() == 0 {
		sb.WriteString("_No audit attestations registered yet. Run `crosscheck scan <dir>` and call `RegisterAudit`._\n")
		return sb.String()
	}

	sb.WriteString("## Certified Realms\n\n")
	sb.WriteString("| Realm Package | Trust Badge | Score | Findings (C/H/M/L) | Rev |\n")
	sb.WriteString("| :--- | :--- | :---: | :---: | :---: |\n")

	count := 0
	records.Iterate("", "", func(key string, val any) bool {
		if count >= maxRenderRows {
			return true
		}
		rec, ok := val.(*AuditRecord)
		if !ok {
			return false
		}
		pkgCell := sanitize.TableCell(rec.TargetPkg)
		badge := GetBadgeMarkdown(rec.TargetPkg)
		sb.WriteString(ufmt.Sprintf("| `%s` | %s | **%d/100** | %d/%d/%d/%d | v%d |\n",
			pkgCell, badge, rec.Score, rec.Critical, rec.High, rec.Medium, rec.Low, rec.Revision))
		count++
		return false
	})

	sb.WriteString("\n---\n")
	sb.WriteString("Embed any realm's live trust badge via `crosscheck.GetBadgeMarkdown(\"gno.land/r/...\")` or browse `:audit/<pkgPath>` and `:badge/<pkgPath>`.\n")
	return sb.String()
}

func renderBadgePage(targetPkg string) string {
	safePkg := sanitize.InlineText(targetPkg)
	badge := GetBadgeMarkdown(targetPkg)
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# CrossCheck Trust Badge — `%s`\n\n", safePkg))
	sb.WriteString(badge + "\n\n")
	sb.WriteString("### Embed inside any Gno Realm `Render()`\n\n")
	sb.WriteString(ufmt.Sprintf("```go\nimport \"gno.land/r/g19hmgm8zj0uyss4v5g98p2n9x8nu2epvldmqyp4/crosscheck\"\n\n// Inside Render(path string):\ncrosscheck.GetBadgeMarkdown(\"%s\")\n```\n", safePkg))
	return sb.String()
}

func renderAuditDetail(targetPkg string) string {
	safePkg := sanitize.InlineText(targetPkg)
	rec := GetRecord(targetPkg)
	if rec == nil {
		return ufmt.Sprintf("# Unaudited Realm: `%s`\n\n%s\n\nNo CrossCheck attestation has been submitted yet.\n",
			safePkg, GetBadgeMarkdown(targetPkg))
	}

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Audit Report — `%s`\n\n", sanitize.InlineText(rec.TargetPkg)))
	sb.WriteString(GetBadgeMarkdown(rec.TargetPkg) + "\n\n")
	sb.WriteString(ufmt.Sprintf("- **Status:** `%s`\n", sanitize.InlineText(rec.Status)))
	sb.WriteString(ufmt.Sprintf("- **Score:** `%d / 100`\n", rec.Score))
	sb.WriteString(ufmt.Sprintf("- **Attestation Digest:** `%s`\n", sanitize.InlineText(rec.Digest)))
	sb.WriteString(ufmt.Sprintf("- **Auditor:** `%s`\n", sanitize.InlineText(rec.Auditor.String())))
	sb.WriteString(ufmt.Sprintf("- **Findings:** `%d CRITICAL | %d HIGH | %d MEDIUM | %d LOW`\n", rec.Critical, rec.High, rec.Medium, rec.Low))
	sb.WriteString(ufmt.Sprintf("- **Block Height:** `%d` (Revision `v%d`)\n", rec.Height, rec.Revision))
	if rec.Summary != "" {
		sb.WriteString(ufmt.Sprintf("- **Summary:** %s\n", sanitize.InlineText(rec.Summary)))
	}

	if ch := GetChallenge(targetPkg); ch != nil {
		sb.WriteString("\n## Community Challenge\n\n")
		sb.WriteString(ufmt.Sprintf("- **Rule:** `%s`\n", sanitize.InlineText(ch.RuleID)))
		sb.WriteString(ufmt.Sprintf("- **Challenger:** `%s`\n", sanitize.InlineText(ch.Challenger.String())))
		sb.WriteString(ufmt.Sprintf("- **Evidence:** %s\n", sanitize.InlineText(ch.Evidence)))
		if ch.Resolved {
			outcome := "DISMISSED"
			if ch.Upheld {
				outcome = "UPHELD (DOWNGRADED TO BLOCK)"
			}
			sb.WriteString(ufmt.Sprintf("- **Resolution:** `%s` — %s\n", outcome, sanitize.InlineText(ch.ResolutionNote)))
		} else {
			sb.WriteString("- **Resolution:** `OPEN DISPUTE`\n")
		}
	}
	return sb.String()
}
