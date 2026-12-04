// Package promisebond implements Bond Your Promise, Build Your Name.
//
// A maker locks their own ugnot behind a commitment. A named verifier checks
// the submitted proof. Keeping the promise returns the bond and builds the
// maker's public record; breaking it pays the bond to the counterparty who
// relied on the promise. The realm takes no fee.
package promisebond

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	MinBondUgnot int64 = 10_000      // 0.01 GNOT
	MaxBondUgnot int64 = 100_000_000 // 100 GNOT safety cap for this testnet realm

	MinDurationSeconds int64 = 60
	MaxDurationSeconds int64 = 30 * 24 * 60 * 60
	VerifierGrace      int64 = 7 * 24 * 60 * 60
)

type Status int

const (
	StatusOpen Status = iota
	StatusProofSubmitted
	StatusFulfilled
	StatusBreached
	StatusCancelled
	StatusTimedOut
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusProofSubmitted:
		return "proof_submitted"
	case StatusFulfilled:
		return "fulfilled"
	case StatusBreached:
		return "breached"
	case StatusCancelled:
		return "cancelled"
	case StatusTimedOut:
		return "timed_out"
	}
	return "unknown"
}

// Pact is stored on-chain. Getters return copies or JSON, never this pointer.
type Pact struct {
	ID           int
	Maker        address
	Verifier     address
	Counterparty address
	Title        string
	Terms        string
	BondUgnot    int64
	CreatedUnix  int64
	DeadlineUnix int64
	Status       Status
	ProofHash    string
	ProofURI     string
	ProofUnix    int64
	ClosedUnix   int64
	PayoutTo     address
	CancelMaker  bool
	CancelVerify bool
}

// Profile is the maker's public promise record.
type Profile struct {
	Kept      int
	Broken    int
	Cancelled int
	TimedOut  int
	Bonded    int64
	Returned  int64
	Forfeited int64
}

var (
	pacts       avl.Tree // padded id -> *Pact
	profiles    avl.Tree // address -> *Profile
	pactSeq     int
	totalLocked int64
)

// CreatePact locks exactly the ugnot attached to this direct user call.
// Maker, verifier, and counterparty must be three distinct valid addresses.
func CreatePact(cur realm, verifier address, counterparty address, title string, terms string, deadlineUnix int64) int {
	caller := directCaller(cur)
	title = strings.TrimSpace(title)
	terms = strings.TrimSpace(terms)
	now := time.Now().Unix()

	require(verifier.IsValid(), "invalid verifier address")
	require(counterparty.IsValid(), "invalid counterparty address")
	require(verifier != caller, "verifier must differ from maker")
	require(counterparty != caller, "counterparty must differ from maker")
	require(counterparty != verifier, "counterparty must differ from verifier")
	require(len(title) >= 3 && len(title) <= 120, "title must be 3-120 bytes")
	require(len(terms) >= 3 && len(terms) <= 500, "terms must be 3-500 bytes")
	require(deadlineUnix >= now+MinDurationSeconds, "deadline is too soon")
	require(deadlineUnix <= now+MaxDurationSeconds, "deadline is too far")

	bond := requireSentBond()
	require(totalLocked <= MaxBondUgnot*1000-bond, "realm locked-bond cap reached")

	pactSeq++
	p := &Pact{
		ID:           pactSeq,
		Maker:        caller,
		Verifier:     verifier,
		Counterparty: counterparty,
		Title:        title,
		Terms:        terms,
		BondUgnot:    bond,
		CreatedUnix:  now,
		DeadlineUnix: deadlineUnix,
		Status:       StatusOpen,
	}
	pacts.Set(pactKey(p.ID), p)
	totalLocked += bond
	profileFor(caller).Bonded += bond
	return p.ID
}

// SubmitProof records a proof hash and URI before the deadline.
func SubmitProof(cur realm, id int, proofHash string, proofURI string) {
	caller := directCaller(cur)
	requireNoSend()
	p := mustPact(id)
	proofHash = strings.TrimSpace(proofHash)
	proofURI = strings.TrimSpace(proofURI)
	now := time.Now().Unix()

	require(caller == p.Maker, "only the maker can submit proof")
	require(p.Status == StatusOpen, "pact is not open for proof")
	require(now <= p.DeadlineUnix, "proof deadline has passed")
	require(len(proofHash) >= 8 && len(proofHash) <= 128, "proof hash must be 8-128 bytes")
	require(len(proofURI) >= 3 && len(proofURI) <= 300, "proof URI must be 3-300 bytes")

	p.ProofHash = proofHash
	p.ProofURI = proofURI
	p.ProofUnix = now
	p.Status = StatusProofSubmitted
}

// Fulfil is called by the verifier after checking timely proof. The full bond
// returns to the maker and the kept-promise record increases.
func Fulfil(cur realm, id int) {
	caller := directCaller(cur)
	requireNoSend()
	p := mustPact(id)
	now := time.Now().Unix()

	require(caller == p.Verifier, "only the verifier can fulfil")
	require(p.Status == StatusProofSubmitted, "proof has not been submitted")
	require(now <= p.DeadlineUnix+VerifierGrace, "verifier grace period has passed")

	closePact(p, StatusFulfilled, p.Maker, now)
	prof := profileFor(p.Maker)
	prof.Kept++
	prof.Returned += p.BondUgnot
	pay(cur, p.Maker, p.BondUgnot)
}

// Breach is called by the verifier when submitted proof is invalid, or after
// the deadline when no proof arrived. The bond compensates the counterparty.
func Breach(cur realm, id int) {
	caller := directCaller(cur)
	requireNoSend()
	p := mustPact(id)
	now := time.Now().Unix()

	require(caller == p.Verifier, "only the verifier can declare breach")
	require(p.Status == StatusOpen || p.Status == StatusProofSubmitted, "pact is already closed")
	require(p.Status != StatusProofSubmitted || now <= p.DeadlineUnix+VerifierGrace, "verifier grace period has passed")
	require(p.Status == StatusProofSubmitted || now > p.DeadlineUnix, "maker still has time to submit proof")

	closePact(p, StatusBreached, p.Counterparty, now)
	prof := profileFor(p.Maker)
	prof.Broken++
	prof.Forfeited += p.BondUgnot
	pay(cur, p.Counterparty, p.BondUgnot)
}

// ApproveCancel records mutual cancellation approval from maker and verifier.
// The second approval refunds the maker. Neither kept nor broken increases.
func ApproveCancel(cur realm, id int) {
	caller := directCaller(cur)
	requireNoSend()
	p := mustPact(id)
	now := time.Now().Unix()

	require(p.Status == StatusOpen || p.Status == StatusProofSubmitted, "pact is already closed")
	require(now <= p.DeadlineUnix, "cancellation deadline has passed")
	switch caller {
	case p.Maker:
		require(!p.CancelMaker, "maker already approved cancellation")
		p.CancelMaker = true
	case p.Verifier:
		require(!p.CancelVerify, "verifier already approved cancellation")
		p.CancelVerify = true
	default:
		panic("only maker or verifier can approve cancellation")
	}

	if p.CancelMaker && p.CancelVerify {
		closePact(p, StatusCancelled, p.Maker, now)
		prof := profileFor(p.Maker)
		prof.Cancelled++
		prof.Returned += p.BondUgnot
		pay(cur, p.Maker, p.BondUgnot)
	}
}

// ClaimTimeout settles silence deterministically:
// - no proof by deadline: bond goes to the counterparty, record is broken;
// - timely proof but verifier silent past grace: bond returns to maker.
func ClaimTimeout(cur realm, id int) {
	_ = directCaller(cur)
	requireNoSend()
	p := mustPact(id)
	now := time.Now().Unix()

	if p.Status == StatusOpen {
		require(now > p.DeadlineUnix, "deadline has not passed")
		closePact(p, StatusTimedOut, p.Counterparty, now)
		prof := profileFor(p.Maker)
		prof.Broken++
		prof.TimedOut++
		prof.Forfeited += p.BondUgnot
		pay(cur, p.Counterparty, p.BondUgnot)
		return
	}

	if p.Status == StatusProofSubmitted {
		require(now > p.DeadlineUnix+VerifierGrace, "verifier grace period has not passed")
		closePact(p, StatusTimedOut, p.Maker, now)
		prof := profileFor(p.Maker)
		prof.TimedOut++
		prof.Returned += p.BondUgnot
		pay(cur, p.Maker, p.BondUgnot)
		return
	}

	panic("pact is already closed")
}

func closePact(p *Pact, status Status, payoutTo address, now int64) {
	// Finalize state and accounting before moving coins.
	p.Status = status
	p.PayoutTo = payoutTo
	p.ClosedUnix = now
	totalLocked -= p.BondUgnot
}

func pay(cur realm, to address, amount int64) {
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.Coins{{"ugnot", amount}})
}

func directCaller(cur realm) address {
	require(cur.Previous().IsUserCall(), "only direct user calls accepted")
	return cur.Previous().Address()
}

func requireSentBond() int64 {
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == "ugnot", "send exactly one ugnot bond")
	require(sent[0].Amount >= MinBondUgnot, "bond is below the minimum")
	require(sent[0].Amount <= MaxBondUgnot, "bond exceeds the realm safety cap")
	return sent[0].Amount
}

func requireNoSend() {
	require(len(unsafe.OriginSend()) == 0, "do not send coins with this call")
}

func pactKey(id int) string {
	s := strconv.Itoa(id)
	if len(s) < 12 {
		s = strings.Repeat("0", 12-len(s)) + s
	}
	return s
}

func mustPact(id int) *Pact {
	require(id > 0, "invalid pact id")
	v := pacts.Get(pactKey(id))
	require(v != nil, "pact not found")
	return v.(*Pact)
}

func profileFor(a address) *Profile {
	if v := profiles.Get(a.String()); v != nil {
		return v.(*Profile)
	}
	p := &Profile{}
	profiles.Set(a.String(), p)
	return p
}

func require(ok bool, msg string) {
	if !ok {
		panic(msg)
	}
}

// Read-only getters.

func GetPactStatus(id int) string { return mustPact(id).Status.String() }

func GetTotalLocked() int64 { return totalLocked }

func GetPactCount() int { return pactSeq }

func GetProfile(who address) (int, int, int, int, int64, int64, int64) {
	if v := profiles.Get(who.String()); v != nil {
		p := v.(*Profile)
		return p.Kept, p.Broken, p.Cancelled, p.TimedOut, p.Bonded, p.Returned, p.Forfeited
	}
	return 0, 0, 0, 0, 0, 0, 0
}

func PactJSON(id int) string {
	p := mustPact(id)
	return "{" +
		"\"id\":" + strconv.Itoa(p.ID) +
		",\"maker\":" + strconv.Quote(p.Maker.String()) +
		",\"verifier\":" + strconv.Quote(p.Verifier.String()) +
		",\"counterparty\":" + strconv.Quote(p.Counterparty.String()) +
		",\"title\":" + strconv.Quote(p.Title) +
		",\"terms\":" + strconv.Quote(p.Terms) +
		",\"bond_ugnot\":" + strconv.FormatInt(p.BondUgnot, 10) +
		",\"created_unix\":" + strconv.FormatInt(p.CreatedUnix, 10) +
		",\"deadline_unix\":" + strconv.FormatInt(p.DeadlineUnix, 10) +
		",\"status\":" + strconv.Quote(p.Status.String()) +
		",\"proof_hash\":" + strconv.Quote(p.ProofHash) +
		",\"proof_uri\":" + strconv.Quote(p.ProofURI) +
		",\"proof_unix\":" + strconv.FormatInt(p.ProofUnix, 10) +
		",\"closed_unix\":" + strconv.FormatInt(p.ClosedUnix, 10) +
		",\"payout_to\":" + strconv.Quote(p.PayoutTo.String()) +
		"}"
}

func ProfileJSON(who address) string {
	kept, broken, cancelled, timedOut, bonded, returned, forfeited := GetProfile(who)
	return "{" +
		"\"address\":" + strconv.Quote(who.String()) +
		",\"kept\":" + strconv.Itoa(kept) +
		",\"broken\":" + strconv.Itoa(broken) +
		",\"cancelled\":" + strconv.Itoa(cancelled) +
		",\"timed_out\":" + strconv.Itoa(timedOut) +
		",\"bonded_ugnot\":" + strconv.FormatInt(bonded, 10) +
		",\"returned_ugnot\":" + strconv.FormatInt(returned, 10) +
		",\"forfeited_ugnot\":" + strconv.FormatInt(forfeited, 10) +
		"}"
}

func StatsJSON() string {
	return "{\"pacts\":" + strconv.Itoa(pactSeq) +
		",\"total_locked_ugnot\":" + strconv.FormatInt(totalLocked, 10) + "}"
}
