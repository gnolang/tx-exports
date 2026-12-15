package core

import (
	"chain"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/codeproof/v1"
	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/registry/v1"
)

// PayeeRec holds a subject's active payee and any pending change.
type PayeeRec struct {
	Active      address
	ActiveBank  string // hex commitment of bank details (salted, off-chain)
	Pending     address
	PendingBank string
	ProposedAt  int64 // unix seconds
	Approved    bool
	HasPending  bool
}

var payees = bptree.NewBPTreeN(fanout) // subject -> PayeeRec

func getPayee(a address) (PayeeRec, bool) {
	v := payees.Get(string(a))
	if v == nil {
		return PayeeRec{}, false
	}
	return v.(PayeeRec), true
}

// BindPayee sets the first payee for the caller. Later changes use Propose/Approve/Finalize.
// @auth active issuer, outlet or collector
func BindPayee(cur realm, payeeAddr address, bankCommitHex string) {
	by := caller(cur)
	if !registry.IsActiveActor(by) {
		fail("NOT_ALLOWED")
	}
	if !payeeAddr.IsValid() || !codeproof.IsHashHex(bankCommitHex) {
		fail("BAD_INPUT")
	}
	if _, ok := getPayee(by); ok {
		fail("EXISTS")
	}
	payees.Set(string(by), PayeeRec{Active: payeeAddr, ActiveBank: bankCommitHex})
	chain.Emit("PayeeBound", "subject", string(by), "payee", string(payeeAddr))
}

// ProposePayee starts a payee change with a 24-hour cooling period.
// @auth the subject
func ProposePayee(cur realm, newPayee address, bankCommitHex string) {
	by := caller(cur)
	rec, ok := getPayee(by)
	if !ok || !registry.IsActiveActor(by) {
		fail("NOT_ALLOWED")
	}
	if !newPayee.IsValid() || !codeproof.IsHashHex(bankCommitHex) {
		fail("BAD_INPUT")
	}
	rec.Pending, rec.PendingBank, rec.ProposedAt = newPayee, bankCommitHex, now()
	rec.Approved, rec.HasPending = false, true
	payees.Set(string(by), rec)
	chain.Emit("PayeeProposed", "subject", string(by), "payee", string(newPayee))
}

// ApprovePayee is called by the subject's issuer (for an issuer subject: the registry admin).
// @auth the subject's issuer; admin when the subject is an issuer
func ApprovePayee(cur realm, subject address) {
	by := caller(cur)
	rec, ok := getPayee(subject)
	if !ok || !rec.HasPending {
		fail("NO_PENDING")
	}
	issuer := registry.IssuerOf(subject)
	allowed := false
	if issuer == subject { // subject is itself an issuer: cannot self-approve
		allowed = by == registry.Admin() && by != subject
	} else {
		allowed = by == issuer && registry.IsActiveIssuer(by)
	}
	if !allowed {
		fail("NOT_ALLOWED")
	}
	rec.Approved = true
	payees.Set(string(subject), rec)
	chain.Emit("PayeeApproved", "subject", string(subject), "by", string(by))
}

// FinalizePayee activates the pending payee. Subject only, after approval and the cooling period.
// @auth the subject
func FinalizePayee(cur realm) {
	by := caller(cur)
	rec, ok := getPayee(by)
	if !ok || !rec.HasPending {
		fail("NO_PENDING")
	}
	if !registry.IsActiveActor(by) {
		fail("NOT_ALLOWED")
	}
	if !rec.Approved {
		fail("NOT_APPROVED")
	}
	if now() < rec.ProposedAt+CoolingSeconds {
		fail("COOLING")
	}
	rec.Active, rec.ActiveBank = rec.Pending, rec.PendingBank
	rec.Pending, rec.PendingBank, rec.ProposedAt, rec.Approved, rec.HasPending = "", "", 0, false, false
	payees.Set(string(by), rec)
	chain.Emit("PayeeFinalized", "subject", string(by), "payee", string(rec.Active))
}

// PayeeOf returns the active payee of an active subject, else "". Pending payees are never used.
// @public
func PayeeOf(subject address) address {
	rec, ok := getPayee(subject)
	if !ok || !registry.IsActiveActor(subject) {
		return ""
	}
	return rec.Active
}

// VerifyPayee compares a bank commitment to the subject's active one.
// Returns MATCH, NO_MATCH, CHANGED_PENDING, REVOKED or UNKNOWN.
// @public
func VerifyPayee(subject address, bankCommitHex string) string {
	rec, ok := getPayee(subject)
	if !ok {
		return "UNKNOWN"
	}
	if !registry.IsActiveActor(subject) {
		return "REVOKED"
	}
	if rec.HasPending {
		return "CHANGED_PENDING"
	}
	if rec.ActiveBank == bankCommitHex {
		return "MATCH"
	}
	return "NO_MATCH"
}
