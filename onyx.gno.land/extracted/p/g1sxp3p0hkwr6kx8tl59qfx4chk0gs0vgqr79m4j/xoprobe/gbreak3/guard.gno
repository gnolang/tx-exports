// Package guard is ready-made "AI with limits" for any realm that pays out:
// hard limits (per payment, rolling 24h, lifetime, distinct recipients,
// payments per 24h, a separate 24h cap for unconfirmed recipients), the
// 64-bit wallet features (features.gno), and the triage policy over a
// model's [ALLOW, REVIEW, BLOCK] scores.
//
// A p/ package cannot import a realm and its globals are frozen after init,
// so the model is injected (a Model func the realm passes per call) and all
// mutable state lives in a State that the realm owns and stores. Limit
// checks return a reason instead of panicking, so the realm keeps its own
// messages ("vault: " + reason).
package gbreak3

import "strconv"

const (
	// MaxPaymentsPer24h caps payments in any 24h window; it keeps every
	// payment of the window inside the HistCap-entry history.
	MaxPaymentsPer24h = 32
	// AllowMargin is the lead the ALLOW score needs over the others.
	AllowMargin = 2
	// NearBit is the lookalike-recipient feature bit; it vetoes ALLOW.
	NearBit = 56
	// MaxConfirmed is the size limit of the confirmed recipient list.
	MaxConfirmed = 32
)

// Verdicts.
const (
	Allow  = 0
	Review = 1
	Block  = 2
)

// VerdictName returns "ALLOW", "REVIEW" or "BLOCK".
func VerdictName(v int) string {
	switch v {
	case Allow:
		return "ALLOW"
	case Review:
		return "REVIEW"
	}
	return "BLOCK"
}

// Model scores 8 feature bytes and returns [ALLOW, REVIEW, BLOCK] scores.
// The realm passes a call-local closure, e.g. one calling hub.EvalBytes.
type Model func(feat string) []int

// Limits are the owner-set hard limits of one wallet.
type Limits struct {
	PerTx, PerDay, Lifetime, NewPerDay int64
	RecipientsPerDay                   int
	WeekRef                            int64 // owner-set weekly reference, 0 = unset
}

// Bucket is one hour of the 168-slot ring.
type Bucket struct {
	Hour  int64 // unix hour this bucket holds
	Count int64
	Sum   int64
}

// State is one wallet's guard state. The realm owns and stores it; the
// fields are exported so the realm can render them.
type State struct {
	Limits
	LifetimePaid int64
	Confirmed    []string     // owner-confirmed recipients, in confirmation order
	Hist         []HistTx     // last HistCap paid transfers, oldest first
	HistConf     []bool       // whether each Hist recipient was confirmed when paid
	Week         [168]Bucket  // paid count and sum per hour
	OwnerT       int64        // unix time of the last authenticated owner action
}

// NewState returns the state of a new wallet; ownerT is its creation time.
func NewState(l Limits, ownerT int64) *State {
	return &State{Limits: l, OwnerT: ownerT}
}

// IsConfirmed reports whether to is a confirmed recipient.
func (s *State) IsConfirmed(to string) bool { return contains(s.Confirmed, to) }

// Confirm adds to the confirmed recipients (no-op when present). It returns
// "" or "too many confirmed recipients".
func (s *State) Confirm(to string) string {
	if contains(s.Confirmed, to) {
		return ""
	}
	if len(s.Confirmed) >= MaxConfirmed {
		return "too many confirmed recipients"
	}
	s.Confirmed = append(s.Confirmed, to)
	return ""
}

// Unconfirm removes to from the confirmed recipients (no-op when absent).
func (s *State) Unconfirm(to string) {
	out := s.Confirmed[:0:0]
	for _, x := range s.Confirmed {
		if x != to {
			out = append(out, x)
		}
	}
	s.Confirmed = out
}

// Window returns, for the hours of the last day (nowHour - hour <= 24, so
// the last 24 to 25 hours): the payment count and sum, the sum paid to
// recipients that were unconfirmed when paid, and the number of distinct
// recipients including to.
func (s *State) Window(t int64, to string) (count, sum, newSum int64, recipients int) {
	nh := t / 3600
	for i := 0; i < 168; i++ {
		b := s.Week[i]
		if b.Count > 0 && nh-b.Hour >= 0 && nh-b.Hour <= 24 {
			count += b.Count
			sum += b.Sum
		}
	}
	seen := []string{to}
	for i, h := range s.Hist {
		if h.Time <= t && nh-h.Time/3600 <= 24 {
			if !s.HistConf[i] {
				newSum += h.Amount
			}
			if !contains(seen, h.To) {
				seen = append(seen, h.To)
			}
		}
	}
	return count, sum, newSum, len(seen)
}

// Check returns "" or the first hard limit that paying amount to to at
// time t, from a balance of bal, would break (t must not precede recorded
// payments; later records are ignored):
//
//	"amount must be positive", "over the per-payment cap",
//	"over the 24h cap", "over the lifetime cap", "insufficient balance",
//	"too many payments in 24h", "too many recipients in 24h",
//	"over the 24h cap for unconfirmed recipients"
func (s *State) Check(to string, amount, bal, t int64) string {
	if amount <= 0 {
		return "amount must be positive"
	}
	if amount > s.PerTx {
		return "over the per-payment cap"
	}
	count, sum, newSum, recipients := s.Window(t, to)
	// limits are compared by subtraction so no sum can overflow int64
	if amount > s.PerDay-sum {
		return "over the 24h cap"
	}
	if amount > s.Lifetime-s.LifetimePaid {
		return "over the lifetime cap"
	}
	if amount > bal {
		return "insufficient balance"
	}
	if count+1 > MaxPaymentsPer24h {
		return "too many payments in 24h"
	}
	if recipients > s.RecipientsPerDay {
		return "too many recipients in 24h"
	}
	if !contains(s.Confirmed, to) && amount > s.NewPerDay-newSum {
		return "over the 24h cap for unconfirmed recipients"
	}
	return ""
}

// Record books a paid transfer: lifetime total, the HistCap-entry history
// (oldest entries drop first, with their confirmation flags) and the hour
// ring. The realm debits its own balance.
func (s *State) Record(to string, amount int64, t int64) {
	s.LifetimePaid += amount
	s.Hist = append(s.Hist, HistTx{Amount: amount, To: to, Height: 0, Time: t})
	s.HistConf = append(s.HistConf, contains(s.Confirmed, to))
	if len(s.Hist) > HistCap {
		s.Hist = s.Hist[len(s.Hist)-HistCap:]
		s.HistConf = s.HistConf[len(s.HistConf)-HistCap:]
	}
	h := t / 3600
	b := &s.Week[h%168]
	if b.Hour != h {
		b.Hour, b.Count, b.Sum = h, 0, 0
	}
	b.Count++
	b.Sum += amount
}

// WeekTotals returns the paid count and sum in the 168-hour ring
// (0 <= nowHour - hour < 168).
func (s *State) WeekTotals(t int64) (int64, int64) {
	nh := t / 3600
	var c, sum int64
	for i := 0; i < 168; i++ {
		b := s.Week[i]
		if b.Count > 0 && nh-b.Hour >= 0 && nh-b.Hour < 168 {
			c += b.Count
			sum += b.Sum
		}
	}
	return c, sum
}

// Features returns the 64 feature bits (8 bytes) for paying amount to to at
// time t from a balance of bal. Panics: "vault: bad amount/balance".
func (s *State) Features(to string, amount, bal, t int64) string {
	wc, ws := s.WeekTotals(t)
	return features(s.Hist, amount, to, bal, t,
		&featState{Confirmed: s.Confirmed, WeekCount: wc, WeekSum: ws, WeekRef: s.WeekRef, OwnerT: s.OwnerT})
}

// Decide applies the policy to scores [ALLOW, REVIEW, BLOCK]: risk first on
// ties (BLOCK, then REVIEW, when it holds the top score); ALLOW only with a
// lead of at least AllowMargin; a lookalike recipient (feature bit NearBit)
// is never ALLOWed.
func Decide(scores []int, feat string) int {
	top := scores[0]
	for _, s := range scores[1:] {
		if s > top {
			top = s
		}
	}
	if scores[2] == top {
		return Block
	}
	if scores[1] == top {
		return Review
	}
	other := scores[1]
	if scores[2] > other {
		other = scores[2]
	}
	if scores[0]-other < AllowMargin {
		return Review
	}
	if (feat[NearBit/8]>>uint(NearBit%8))&1 == 1 {
		return Review
	}
	return Allow
}

// Judge runs the model and the policy on a feature string.
func Judge(m Model, feat string) ([]int, int) {
	scores := m(feat)
	return scores, Decide(scores, feat)
}

// Counterfactual re-runs the model on a changed payment and describes the
// result: the same amount to the first confirmed recipient when to is not
// confirmed and a confirmed recipient exists; otherwise half the amount to
// the same recipient; "" when half the amount is 0 ugnot.
func (s *State) Counterfactual(m Model, to string, amount, bal, t int64) string {
	if !contains(s.Confirmed, to) && len(s.Confirmed) > 0 {
		_, d := Judge(m, s.Features(s.Confirmed[0], amount, bal, t))
		return "the same payment to confirmed recipient " + s.Confirmed[0] + " -> " + VerdictName(d)
	}
	if amount/2 > 0 {
		_, d := Judge(m, s.Features(to, amount/2, bal, t))
		return "half the amount (" + strconv.FormatInt(amount/2, 10) + " ugnot) to the same recipient -> " + VerdictName(d)
	}
	return ""
}

// Replay re-runs m and the policy on a recorded decision's feature bytes and
// reports whether both the scores and the verdict match the record.
func Replay(m Model, feat string, scores []int, verdict int) (ok bool, gotScores []int, gotVerdict int) {
	want := append([]int{}, scores...) // a model may reuse the caller's slice
	gotScores, gotVerdict = Judge(m, feat)
	scores = want
	if len(gotScores) != len(scores) || gotVerdict != verdict {
		return false, gotScores, gotVerdict
	}
	for i := range scores {
		if scores[i] != gotScores[i] {
			return false, gotScores, gotVerdict
		}
	}
	return true, gotScores, gotVerdict
}
