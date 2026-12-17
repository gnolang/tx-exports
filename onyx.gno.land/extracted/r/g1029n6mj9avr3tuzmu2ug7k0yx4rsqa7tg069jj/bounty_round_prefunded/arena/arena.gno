package arena

import (
	"chain"
	"strconv"
	"time"

	"gno.land/r/g1029n6mj9avr3tuzmu2ug7k0yx4rsqa7tg069jj/canary_groq_20261212/mockusdc"
)

const Path = "gno.land/r/g1029n6mj9avr3tuzmu2ug7k0yx4rsqa7tg069jj/bounty_round_prefunded/arena"
const tokenPath = "gno.land/r/g1029n6mj9avr3tuzmu2ug7k0yx4rsqa7tg069jj/canary_groq_20261212/mockusdc"

type reservationKey struct {
	owner   address
	draft   string
	version int
}

type reservation struct {
	proposal        string
	amount, expires int64
	state           string
}

type approval struct {
	draft, manifest, report                 string
	version                                 int
	creator                                 address
	amount, cutoff, grading, claim, expires int64
	state                                   string
}

type entry struct {
	artifact, source  string
	version, sequence int
}

type round struct {
	approval      *approval
	entries       map[address]entry
	usedArtifacts map[string]bool
	sequence      int
	winner        address
	report        string
	balance       int64
	state         string
}

var operator, acc, evaluator address
var approvals = map[string]*approval{}
var current = map[string]string{}
var rounds = map[string]*round{}
var reservations = map[reservationKey]*reservation{}

func init(cur realm) { operator = cur.Previous().Address() }

func Configure(cur realm, approvalSigner, verdictSigner address) {
	require(signer(cur) == operator && acc == "", "configuration denied")
	require(approvalSigner.IsValid() && verdictSigner.IsValid() && approvalSigner != verdictSigner && approvalSigner != operator && verdictSigner != operator, "invalid signers")
	acc, evaluator = approvalSigner, verdictSigner
}

func EscrowAddress(cur realm) address { return cur.Address() }

func ApproveRevision(cur realm, draft string, version int, creator address, manifest, report string, amount, cutoff, grading, claim, expires int64) {
	approveRevision(cur, draft, version, creator, manifest, report, amount, cutoff, grading, claim, expires)
}

func ApproveFundedRevision(cur realm, draft string, version int, creator address, manifest, report string, amount, cutoff, grading, claim, expires int64, proposal string) {
	id, a := approveRevision(cur, draft, version, creator, manifest, report, amount, cutoff, grading, claim, expires)
	r := reservations[reservationKey{creator, draft, version}]
	require(r != nil && r.state == "reserved" && r.proposal == proposal && r.amount == amount && expires <= r.expires, "reservation mismatch or expired")
	r.state = "activated"
	openRound(id, a)
	chain.Emit("OpenFunded", "id", id, "signer", string(acc), "draftId", draft, "revision", strconv.Itoa(version), "creator", string(creator), "proposalSha256", proposal, "manifestSha256", manifest, "tokenPath", tokenPath, "amountAtomic", strconv.FormatInt(amount, 10), "expires", strconv.FormatInt(expires, 10))
}

func approveRevision(cur realm, draft string, version int, creator address, manifest, report string, amount, cutoff, grading, claim, expires int64) (string, *approval) {
	require(acc != "" && signer(cur) == acc, "ACC signer required")
	now := time.Now().Unix()
	require(draft != "" && len(draft) <= 64 && version > 0 && creator.IsValid() && digest(manifest) && digest(report), "invalid approval")
	require(amount > 0 && now < expires && expires <= cutoff && cutoff < grading && grading < claim, "invalid timing or amount")
	id := draft + ":" + strconv.Itoa(version)
	require(approvals[id] == nil, "approval already issued")
	old := approvals[current[draft]]
	require(old == nil || (old.version < version && (old.state == "revoked" || (old.state == "approved" && now >= old.expires))), "prior approval unresolved")
	a := &approval{draft, manifest, report, version, creator, amount, cutoff, grading, claim, expires, "approved"}
	approvals[id], current[draft] = a, id
	chain.Emit("Approval", "id", id, "signer", string(acc), "draftId", draft, "revision", strconv.Itoa(version), "creator", string(creator), "manifestSha256", manifest, "reportSha256", report, "tokenPath", tokenPath, "amountAtomic", strconv.FormatInt(amount, 10), "cutoff", strconv.FormatInt(cutoff, 10), "grading", strconv.FormatInt(grading, 10), "claim", strconv.FormatInt(claim, 10), "expires", strconv.FormatInt(expires, 10))
	return id, a
}

func ReservePrize(cur realm, draft string, version int, proposal string, amount, expires int64) {
	owner := signer(cur)
	require(draft != "" && len(draft) <= 64 && version > 0 && digest(proposal) && amount > 0 && time.Now().Unix() < expires, "invalid reservation")
	key := reservationKey{owner, draft, version}
	require(reservations[key] == nil, "reservation already exists")
	require(approvals[draft+":"+strconv.Itoa(version)] == nil, "approval already issued")
	r := &reservation{proposal, amount, expires, "reserved"}
	reservations[key] = r
	lockPrize(cur, owner, amount)
	reservationEvent("PrizeReserved", key, r, owner, cur.Address())
}

func CancelPrizeReservation(cur realm, draft string, version int) {
	owner := signer(cur)
	key := reservationKey{owner, draft, version}
	r := reservations[key]
	require(r != nil && r.state == "reserved", "reservation refund denied")
	r.state = "refunded"
	returnPrize(cur, owner, r.amount)
	reservationEvent("PrizeReservationRefunded", key, r, cur.Address(), owner)
}

func reservationEvent(kind string, key reservationKey, r *reservation, from, to address) {
	revision := strconv.Itoa(key.version)
	chain.Emit(kind, "id", key.draft+":"+revision, "draftId", key.draft, "revision", revision, "creator", string(key.owner), "proposalSha256", r.proposal, "tokenPath", tokenPath, "amountAtomic", strconv.FormatInt(r.amount, 10), "expires", strconv.FormatInt(r.expires, 10), "from", string(from), "to", string(to))
}

func RevokeApproval(cur realm, id string) {
	a := approvals[id]
	caller := signer(cur)
	require(a != nil && a.state == "approved" && (caller == operator || caller == a.creator), "revocation denied")
	a.state = "revoked"
	chain.Emit("Revocation", "id", id, "signer", string(caller), "manifestSha256", a.manifest)
}

func FundAndOpen(cur realm, id, manifest string) {
	a := approvals[id]
	caller := signer(cur)
	require(a != nil && a.state == "approved" && caller == a.creator && manifest == a.manifest && time.Now().Unix() < a.expires, "funding denied")
	r := reservations[reservationKey{caller, a.draft, a.version}]
	require(r == nil || r.state != "reserved", "active prize reservation")
	lockPrize(cur, caller, a.amount)
	openRound(id, a)
	transferEvent("Funding", id, a, caller, cur.Address())
}

func lockPrize(cur realm, owner address, amount int64) {
	escrow := cur.Address()
	before := mockusdc.BalanceOf(escrow)
	mockusdc.TransferFrom(cross(cur), owner, escrow, amount)
	require(mockusdc.BalanceOf(escrow)-before == amount, "escrow balance mismatch")
}

func openRound(id string, a *approval) {
	a.state = "funded"
	rounds[id] = &round{approval: a, entries: map[address]entry{}, usedArtifacts: map[string]bool{}, balance: a.amount, state: "open"}
}

func RegisterEntry(cur realm, id, artifact, source string, version int) {
	r := rounds[id]
	wallet := signer(cur)
	require(r != nil && r.state == "open" && time.Now().Unix() < r.approval.cutoff && wallet != r.approval.creator, "registration closed")
	require(artifact != "" && len(artifact) <= 64 && digest(source) && !r.usedArtifacts[artifact] && version == r.entries[wallet].version+1, "invalid entry revision")
	r.sequence++
	r.entries[wallet] = entry{artifact, source, version, r.sequence}
	r.usedArtifacts[artifact] = true
	chain.Emit("Registration", "id", id, "wallet", string(wallet), "artifactId", artifact, "sourceSha256", source, "revision", strconv.Itoa(version), "sequence", strconv.Itoa(r.sequence))
}

func PublishVerdict(cur realm, id string, winner address, version int, source, report string) {
	require(evaluator != "" && signer(cur) == evaluator, "evaluator signer required")
	r := rounds[id]
	now := time.Now().Unix()
	require(r != nil && r.state == "open" && r.approval.cutoff <= now && now < r.approval.grading && digest(report), "verdict denied")
	if winner != "" {
		e := r.entries[winner]
		require(e.version > 0 && e.version == version && e.source == source, "winner entry mismatch")
	} else {
		require(version == 0 && source == "", "unexpected winner reference")
	}
	r.state, r.winner, r.report = "verdict", winner, report
	chain.Emit("Verdict", "id", id, "signer", string(evaluator), "wallet", string(winner), "revision", strconv.Itoa(version), "sourceSha256", source, "reportSha256", report)
}

func ClaimPrize(cur realm, id string) {
	r := rounds[id]
	caller := signer(cur)
	require(r != nil && r.state == "verdict" && caller == r.winner && time.Now().Unix() < r.approval.claim, "claim denied")
	settle(cur, id, r, caller, "paid", "Claim")
}

func Refund(cur realm, id string) {
	r := rounds[id]
	caller := signer(cur)
	require(r != nil && caller == r.approval.creator, "refund denied")
	now := time.Now().Unix()
	require((r.state == "open" && now >= r.approval.grading) || (r.state == "verdict" && (r.winner == "" || now >= r.approval.claim)), "refund unavailable")
	settle(cur, id, r, caller, "refunded", "Refund")
}

func settle(cur realm, id string, r *round, recipient address, state, event string) {
	require(r.balance == r.approval.amount, "round balance mismatch")
	amount := r.balance
	// Explicit settlement before the cross-realm token call: the round reaches
	// its terminal state with zero escrow accounting first. A panic in
	// Transfer or in the balance check below aborts the transaction, and Gno
	// rollback discards every write from this call, token movement included,
	// so the round stays claimable/refundable instead of half-settled.
	r.balance, r.state = 0, state
	returnPrize(cur, recipient, amount)
	transferEvent(event, id, r.approval, cur.Address(), recipient)
}

func returnPrize(cur realm, recipient address, amount int64) {
	before := mockusdc.BalanceOf(recipient)
	mockusdc.Transfer(cross(cur), recipient, amount)
	require(mockusdc.BalanceOf(recipient)-before == amount, "recipient balance mismatch")
}

func transferEvent(kind, id string, a *approval, from, to address) {
	chain.Emit(kind, "id", id, "manifestSha256", a.manifest, "tokenPath", tokenPath, "amountAtomic", strconv.FormatInt(a.amount, 10), "from", string(from), "to", string(to))
}

func signer(cur realm) address {
	prev := cur.Previous()
	require(prev.IsUserCall() || prev.IsUser(), "wallet call required")
	return prev.Address()
}

func digest(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func require(ok bool, message string) {
	if !ok {
		panic(message)
	}
}

func Render(id string) string {
	r := rounds[id]
	if r == nil {
		return "Round unavailable"
	}
	return r.state + " / escrow atomic: " + strconv.FormatInt(r.balance, 10)
}
