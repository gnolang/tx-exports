package fund

import (
	"time"

	"gno.land/p/nt/ufmt/v0"
)

// Replacing a role holder's key (v14). A key can be lost or stolen; without
// this the fund would stall for good. Two of the four operating roles
// (manager, administrator, reviewer, compliance officer), neither of them the
// holder being replaced, may replace any role (those four or the auditor)
// with a new address. The change takes effect only after a notice period,
// shown on the factsheet and the trail, so investors can see it coming and
// redeem if they object. The holder being replaced cannot block it: a lost
// key cannot sign. Two holders acting together could replace a third; the
// notice period is the investors' protection, as with a change of directors.

// DefaultRoleChangeNoticeDays applies unless set otherwise before launch.
const DefaultRoleChangeNoticeDays int64 = 30

var roleNames = []string{"manager", "administrator", "reviewer", "compliance officer", "auditor"}

var (
	roleChangeNoticeDays int64 = DefaultRoleChangeNoticeDays
	roleSeq              int64
	pendingRole          *roleChange
)

type roleChange struct {
	seq         int64
	role        string
	newAddr     address
	proposer    address
	approver    address
	effectiveAt int64 // unix seconds; 0 until approved
}

// deskNote is shown at the top of the factsheet (for example, that a sandbox
// fund's roles are run by a script). Set before launch.
var deskNote string

// SetDeskNote sets the factsheet note (at most 300 characters, plain text).
// Deployer only, before Launch.
func SetDeskNote(cur realm, note string) {
	onlyDeployerInSetup(cur)
	if len(note) > 300 {
		panic("note: at most 300 characters")
	}
	for _, r := range note {
		if r == '\n' || r == '\r' || r == '<' || r == '>' || r == '[' || r == ']' || r == '(' || r == ')' || r == '`' || r == '*' || r == '_' || r == '#' || r == '|' {
			panic("note: plain text only")
		}
	}
	deskNote = note
}

// SetRoleChangeNoticeDays sets the notice period for a role change (0 to 90
// days; default 30). Deployer only, before Launch; shown on the terms page.
func SetRoleChangeNoticeDays(cur realm, days int64) {
	onlyDeployerInSetup(cur)
	if days < 0 || days > 90 {
		panic("days must be 0 to 90")
	}
	roleChangeNoticeDays = days
}

func roleHolder(role string) address {
	switch role {
	case "manager":
		return manager
	case "administrator":
		return administrator
	case "reviewer":
		return reviewer
	case "compliance officer":
		return officer
	case "auditor":
		return auditor
	}
	panic("role must be manager, administrator, reviewer, compliance officer or auditor")
}

// operator returns the caller's operating role, or panics.
func operator(cur realm) address {
	assertMasterKey()
	if !launched {
		panic("fund not launched")
	}
	requireNotClosed()
	a := cur.Previous().Address()
	if a != manager && a != administrator && a != reviewer && a != officer {
		panic("manager, administrator, reviewer or compliance officer only")
	}
	return a
}

func checkNewRoleAddress(role string, a address) {
	if !a.IsValid() {
		panic("invalid address")
	}
	if a == deployer {
		panic("a role holder cannot be the deployer")
	}
	if isFundAccount(a) {
		panic("a role holder cannot be one of the fund's own accounts")
	}
	if a == manager || a == administrator || a == reviewer || a == officer || a == auditor {
		panic("each role needs its own address")
	}
	if a == agentSession {
		panic("a role holder cannot be the screening agent's session key")
	}
	if h := getHolder(a); h != nil && h.shares > 0 {
		panic("an investor cannot hold a role")
	}
	if isEligible(a) || requests.Has(a.String()) {
		panic("an investor cannot hold a role")
	}
	if isSubAccount(a) {
		panic("an investor cannot hold a role")
	}
	for _, n := range instrOrder {
		if getInstrument(n).payTo == a {
			panic("a role holder cannot be an instrument's payment address")
		}
	}
	for _, n := range providerOrd {
		if getProvider(n) != a {
			continue
		}
		if (role == "administrator" && n == "ADMIN") || (role == "auditor" && n == "AUDIT") {
			continue
		}
		panic("a role holder may be paid only its own fee")
	}
}

// ProposeRoleChange proposes to replace the holder of role with newAddr.
// Any operating role holder other than the one being replaced may propose;
// one change at a time.
func ProposeRoleChange(cur realm, role string, newAddr address) int64 {
	who := operator(cur)
	old := roleHolder(role)
	if who == old {
		panic("a role holder cannot propose its own replacement")
	}
	if pendingRole != nil {
		panic(ufmt.Sprintf("role change #%d is pending", pendingRole.seq))
	}
	checkNewRoleAddress(role, newAddr)
	roleSeq++
	pendingRole = &roleChange{seq: roleSeq, role: role, newAddr: newAddr, proposer: who}
	addTrail(roleOf(who), ufmt.Sprintf("Role change #%d proposed: the %s's key to be replaced by %s. A second role holder must approve; it then takes effect after %s notice.", roleSeq, role, newAddr.String(), noticeWords()))
	return roleSeq
}

// ApproveRoleChange countersigns the pending change. The approver must be a
// different operating role holder from the proposer, and not the holder
// being replaced. With no notice period the change takes effect at once.
func ApproveRoleChange(cur realm, seq int64) {
	who := operator(cur)
	p := mustPendingRole(seq)
	if p.effectiveAt != 0 {
		panic("already approved")
	}
	if who == p.proposer {
		panic("the proposer cannot approve its own proposal")
	}
	if who == roleHolder(p.role) {
		panic("a role holder cannot approve its own replacement")
	}
	checkNewRoleAddress(p.role, p.newAddr)
	p.approver = who
	p.effectiveAt = now() + roleChangeNoticeDays*86400
	if roleChangeNoticeDays == 0 {
		addTrail(roleOf(who), ufmt.Sprintf("Role change #%d approved.", seq))
		applyRoleChange(p)
		return
	}
	addTrail(roleOf(who), ufmt.Sprintf("Role change #%d approved. It takes effect from %s UTC.", seq, time.Unix(p.effectiveAt, 0).UTC().Format("2 Jan 2006 15:04")))
}

// WithdrawRoleChange cancels the pending change. The proposer or the
// approver may withdraw it until it takes effect.
func WithdrawRoleChange(cur realm, seq int64) {
	who := operator(cur)
	p := mustPendingRole(seq)
	if who != p.proposer && who != p.approver {
		panic("only the proposer or the approver may withdraw it")
	}
	pendingRole = nil
	addTrail(roleOf(who), ufmt.Sprintf("Role change #%d withdrawn.", seq))
}

// CompleteRoleChange puts an approved change into effect once its notice
// period has passed. Anyone may call it.
func CompleteRoleChange(cur realm, seq int64) {
	requireLaunched()
	p := mustPendingRole(seq)
	if p.effectiveAt == 0 {
		panic("not approved yet")
	}
	if now() < p.effectiveAt {
		panic("the notice period has not passed: effective from " + time.Unix(p.effectiveAt, 0).UTC().Format("2 Jan 2006 15:04") + " UTC")
	}
	checkNewRoleAddress(p.role, p.newAddr)
	applyRoleChange(p)
}

// PendingRoleChange describes the pending change ("" when none).
func PendingRoleChange() string {
	if pendingRole == nil {
		return ""
	}
	return describeRoleChange(pendingRole)
}

func describeRoleChange(p *roleChange) string {
	s := ufmt.Sprintf("Role change #%d: the %s's key to be replaced by %s", p.seq, p.role, p.newAddr.String())
	if p.effectiveAt == 0 {
		return s + "; waiting for a second role holder's approval."
	}
	return s + "; approved, effective from " + time.Unix(p.effectiveAt, 0).UTC().Format("2 Jan 2006 15:04") + " UTC."
}

func mustPendingRole(seq int64) *roleChange {
	if pendingRole == nil || pendingRole.seq != seq {
		panic("no such pending role change")
	}
	return pendingRole
}

func applyRoleChange(p *roleChange) {
	old := roleHolder(p.role)
	switch p.role {
	case "manager":
		manager = p.newAddr
	case "administrator":
		administrator = p.newAddr
	case "reviewer":
		reviewer = p.newAddr
	case "compliance officer":
		officer = p.newAddr
		// The agent's session belonged to the old officer: it no longer counts.
		agentSession, agentExpiry = "", 0
	case "auditor":
		auditor = p.newAddr
	}
	pendingRole = nil
	extra := ""
	if p.role == "compliance officer" {
		extra = " The screening agent's session key was the old officer's and is no longer registered."
	}
	addTrail("fund", ufmt.Sprintf("Role change #%d done: the %s is now %s (was %s).%s", p.seq, p.role, p.newAddr.String(), old.String(), extra))
}

func roleOf(a address) string {
	switch a {
	case manager:
		return "manager"
	case administrator:
		return "administrator"
	case reviewer:
		return "reviewer"
	case officer:
		return "compliance"
	}
	return "fund"
}

// noticeWords gives the notice period in words: "30 days'", "1 day's", "no".
func noticeWords() string {
	switch roleChangeNoticeDays {
	case 0:
		return "no"
	case 1:
		return "1 day's"
	}
	return ufmt.Sprintf("%d days'", roleChangeNoticeDays)
}
