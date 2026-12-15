// Package payouttavern is Payout Tavern: milestone escrow for creator
// bounties on Gno.land.
//
// A poster locks ugnot for a job split into 1-5 weighted milestones
// (for example "50,30,20" for draft / revision / publish). A hunter claims
// the job, optionally sets a collaborator split (editor, thumbnail artist),
// and submits a proof hash/link per milestone, in order. The poster scores
// each proof 0-100:
//
//   - score >= 60: the milestone pays out score% of its amount, split
//     between hunter and collaborator; the unearned remainder is refunded
//     to the poster in the same transaction.
//   - score < 60: the proof is rejected and the hunter may resubmit, up to
//     3 rounds. After the 3rd rejection the milestone amount is refunded
//     to the poster and the job moves on — neither side can trap the other.
//   - poster silent past the review window: anyone can call AutoRelease
//     and the full milestone amount pays out (reputation +80, not +100:
//     silence is not excellence).
//
// Every paid milestone writes portable on-chain reputation (points, earned
// ugnot, milestones paid, bounties completed) that any other realm can read
// via Reputation / Leaderboard. Render() serves the tavern board, bounty
// pages and the leaderboard on gnoweb — no wallet needed to read.
//
// Security notes:
//   - CreateBounty only accepts direct user calls
//     (cur.Previous().IsUserCall()), so no intermediate realm can consume
//     the payment envelope, and the envelope must be exactly one ugnot
//     coin. After recording the bounty the realm checks its real balance
//     covers every locked ugnot; a shortfall panics and reverts.
//   - Payouts only ever move this realm's own coins, only to the recorded
//     poster / hunter / collaborator, and state is updated before coins
//     move (checks-effects-interactions).
//   - All user text is length-capped and markdown-escaped in Render.
package payouttavern

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Denom is the only coin this realm accepts as escrow.
const Denom = "ugnot"

// Bounty statuses.
const (
	StatusOpen      = 0
	StatusClaimed   = 1
	StatusDone      = 2
	StatusCancelled = 3
	StatusExpired   = 4
)

// Milestone statuses.
const (
	MilestonePending = 0 // waiting for proof
	MilestoneProof   = 1 // proof submitted, waiting for review / auto-release
	MilestonePaid    = 2 // settled (paid out, remainder refunded)
	MilestoneFailed  = 3 // 3 rejections: refunded to poster
)

const (
	MinTotalUgnot    = 10000 // 0.01 GNOT minimum bounty
	MaxMilestones    = 5
	MinWeight        = 5 // percent
	PassScore        = 60
	MaxRounds        = 3  // proof submissions per milestone
	AutoReleaseScore = 80 // reputation points for a silent-poster release
	MaxCollabBps     = 5000
)

// Milestone is one weighted slice of a bounty.
type Milestone struct {
	Title       string
	Weight      int   // percent of the bounty total
	Amount      int64 // ugnot locked for this milestone
	Status      int
	Proof       string // proof hash or link submitted by the hunter
	ProofHeight int64  // block height of the latest proof
	Score       int    // last review score, -1 until reviewed
	Rounds      int    // proof submissions so far
	Paid        int64  // ugnot paid to hunter+collaborator
}

// Bounty is one creator job with milestone escrow.
type Bounty struct {
	ID           uint64
	Poster       address
	Hunter       address
	Collaborator address
	CollabBps    int // collaborator share of every payout, basis points
	Title        string
	Brief        string
	Total        int64 // ugnot locked at creation
	Locked       int64 // ugnot still held in escrow
	Deadline     int64 // block height by which proofs must be submitted
	ReviewWindow int64 // blocks the poster has to review a proof
	Status       int
	Current      int // index of the active milestone
	Milestones   []Milestone
}

// Reputation is a hunter's portable track record.
type Reputation struct {
	Hunter         address
	Points         int64 // sum of milestone scores (auto-release = 80)
	Earned         int64 // ugnot earned in this realm
	MilestonesPaid int
	BountiesDone   int
}

// BoardStats summarises the tavern for Render and indexers.
type BoardStats struct {
	Total     uint64
	Open      uint64
	Claimed   uint64
	Done      uint64
	Cancelled uint64
	Expired   uint64
	Locked    int64 // ugnot currently in escrow
	PaidOut   int64 // ugnot paid to hunters/collaborators, all time
	Refunded  int64 // ugnot refunded to posters, all time
	Hunters   uint64
}

var (
	bounties  map[uint64]*Bounty
	nextID    uint64
	reps      map[address]*Reputation
	repOrder  []address
	paidTotal int64
	refTotal  int64
)

func init() {
	bounties = make(map[uint64]*Bounty)
	nextID = 1
	reps = make(map[address]*Reputation)
}

// CreateBounty locks the ugnot sent with this call as milestone escrow.
// weights is a comma list of percents summing to 100, e.g. "50,30,20";
// milestoneTitles is a comma list of the same length (may be empty for
// default names). workBlocks bounds proof submission, reviewBlocks bounds
// the poster's review of each proof before AutoRelease opens.
func CreateBounty(cur realm, title, brief, weights, milestoneTitles string, workBlocks, reviewBlocks int64) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls accepted")
	}
	if title == "" || len(title) > 80 {
		panic("title must be 1-80 chars")
	}
	if len(brief) > 280 {
		panic("brief must be at most 280 chars")
	}
	if workBlocks <= 0 || reviewBlocks <= 0 {
		panic("work and review windows must be positive")
	}
	ws := parseWeights(weights)
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("must send ugnot with this call")
	}
	total := sent[0].Amount
	if total < MinTotalUgnot {
		panic("bounty below minimum 10000ugnot")
	}
	titles := parseTitles(milestoneTitles, len(ws))

	id := nextID
	nextID++
	b := &Bounty{
		ID:           id,
		Poster:       cur.Previous().Address(),
		Title:        title,
		Brief:        brief,
		Total:        total,
		Locked:       total,
		Deadline:     runtime.ChainHeight() + workBlocks,
		ReviewWindow: reviewBlocks,
		Status:       StatusOpen,
	}
	var allocated int64
	for i, w := range ws {
		amt := total * int64(w) / 100
		if i == len(ws)-1 {
			amt = total - allocated // last milestone absorbs rounding dust
		}
		allocated += amt
		b.Milestones = append(b.Milestones, Milestone{
			Title: titles[i], Weight: w, Amount: amt, Score: -1,
		})
	}
	bounties[id] = b

	// Defense in depth: the realm must really hold every locked ugnot.
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if banker_.GetCoin(cur.Address(), Denom) < lockedTotal() {
		panic("escrow underfunded")
	}
	return id
}

// ClaimBounty lets a hunter (anyone except the poster) take an open bounty.
func ClaimBounty(cur realm, id uint64) {
	b := mustBounty(id)
	if b.Status != StatusOpen {
		panic("bounty is not open")
	}
	caller := cur.Previous().Address()
	if caller == b.Poster {
		panic("poster cannot claim own bounty")
	}
	b.Hunter = caller
	b.Status = StatusClaimed
}

// SetSplit sets the collaborator share (basis points of every payout).
// Hunter only, and only before the first proof, so the split is agreed
// before work is judged. bps 0 clears the split.
func SetSplit(cur realm, id uint64, collaborator address, bps int) {
	b := mustBounty(id)
	if b.Status != StatusClaimed {
		panic("bounty is not claimed")
	}
	if cur.Previous().Address() != b.Hunter {
		panic("only the hunter can set the split")
	}
	if b.Current != 0 || b.Milestones[0].Rounds != 0 {
		panic("split is locked after the first proof")
	}
	if bps < 0 || bps > MaxCollabBps {
		panic("bps must be 0-5000")
	}
	if bps > 0 && (collaborator == b.Hunter || collaborator == b.Poster) {
		panic("collaborator must be a third address")
	}
	b.Collaborator = collaborator
	b.CollabBps = bps
}

// SubmitProof submits proof (hash or link) for the current milestone.
func SubmitProof(cur realm, id uint64, proof string) {
	b := mustBounty(id)
	m := mustCurrent(b)
	if cur.Previous().Address() != b.Hunter {
		panic("only the hunter can submit proof")
	}
	if proof == "" || len(proof) > 200 {
		panic("proof must be 1-200 chars")
	}
	if runtime.ChainHeight() > b.Deadline {
		panic("work deadline passed")
	}
	if m.Status != MilestonePending {
		panic("milestone is not waiting for proof")
	}
	m.Proof = proof
	m.ProofHeight = runtime.ChainHeight()
	m.Rounds++
	m.Status = MilestoneProof
}

// Review scores the current proof 0-100. Pass (>=60) pays score% of the
// milestone, split hunter/collaborator, and refunds the rest to the poster.
// Fail (<60) rejects the proof; after MaxRounds rejections the milestone
// is refunded in full and the job advances.
func Review(cur realm, id uint64, score int) {
	b := mustBounty(id)
	m := mustCurrent(b)
	if cur.Previous().Address() != b.Poster {
		panic("only the poster can review")
	}
	if score < 0 || score > 100 {
		panic("score must be 0-100")
	}
	if m.Status != MilestoneProof {
		panic("no proof waiting for review")
	}
	m.Score = score
	if score >= PassScore {
		settle(cur, b, m, m.Amount*int64(score)/100, int64(score))
		return
	}
	if m.Rounds >= MaxRounds {
		// Effects first, then refund.
		amt := m.Amount
		m.Status = MilestoneFailed
		b.Locked -= amt
		refTotal += amt
		advance(b)
		payOut(cur, b.Poster, amt)
		return
	}
	m.Status = MilestonePending
	m.Proof = ""
}

// AutoRelease pays the full current milestone when the poster has not
// reviewed within the review window. Anyone may call it.
func AutoRelease(cur realm, id uint64) {
	b := mustBounty(id)
	m := mustCurrent(b)
	if m.Status != MilestoneProof {
		panic("no proof waiting for review")
	}
	if runtime.ChainHeight() <= m.ProofHeight+b.ReviewWindow {
		panic("review window has not passed yet")
	}
	m.Score = AutoReleaseScore
	settle(cur, b, m, m.Amount, AutoReleaseScore)
}

// CancelBounty refunds an unclaimed bounty to the poster.
func CancelBounty(cur realm, id uint64) {
	b := mustBounty(id)
	if b.Status != StatusOpen {
		panic("only an open bounty can be cancelled")
	}
	if cur.Previous().Address() != b.Poster {
		panic("only the poster can cancel")
	}
	amt := b.Locked
	b.Locked = 0
	b.Status = StatusCancelled
	refTotal += amt
	payOut(cur, b.Poster, amt)
}

// ReclaimExpired refunds all remaining escrow when the work deadline has
// passed and no proof is waiting. If a proof is waiting, the poster must
// Review it (or let AutoRelease fire) — work already delivered is safe.
func ReclaimExpired(cur realm, id uint64) {
	b := mustBounty(id)
	if b.Status != StatusClaimed {
		panic("bounty is not claimed")
	}
	if cur.Previous().Address() != b.Poster {
		panic("only the poster can reclaim")
	}
	if runtime.ChainHeight() <= b.Deadline {
		panic("work deadline has not passed yet")
	}
	if b.Current < len(b.Milestones) && b.Milestones[b.Current].Status == MilestoneProof {
		panic("a proof is waiting: review it instead")
	}
	amt := b.Locked
	b.Locked = 0
	b.Status = StatusExpired
	refTotal += amt
	payOut(cur, b.Poster, amt)
}

// settle pays `payout` of milestone m (split hunter/collaborator), refunds
// the unearned remainder to the poster, writes reputation and advances.
func settle(cur realm, b *Bounty, m *Milestone, payout, points int64) {
	remainder := m.Amount - payout
	hunterShare, collabShare := splitPayout(payout, b.CollabBps)

	// Effects before interactions.
	m.Status = MilestonePaid
	m.Paid = payout
	b.Locked -= m.Amount
	paidTotal += payout
	refTotal += remainder
	rep := mustRep(b.Hunter)
	rep.Points += points
	rep.Earned += hunterShare
	rep.MilestonesPaid++
	if collabShare > 0 {
		crep := mustRep(b.Collaborator)
		crep.Earned += collabShare
	}
	advance(b)

	if hunterShare > 0 {
		payOut(cur, b.Hunter, hunterShare)
	}
	if collabShare > 0 {
		payOut(cur, b.Collaborator, collabShare)
	}
	if remainder > 0 {
		payOut(cur, b.Poster, remainder)
	}
}

// advance moves to the next milestone or closes the bounty.
func advance(b *Bounty) {
	b.Current++
	if b.Current >= len(b.Milestones) {
		b.Status = StatusDone
		if b.Hunter.String() != "" {
			mustRep(b.Hunter).BountiesDone++
		}
	}
}

func mustRep(a address) *Reputation {
	r, ok := reps[a]
	if !ok {
		r = &Reputation{Hunter: a}
		reps[a] = r
		repOrder = append(repOrder, a)
	}
	return r
}

// GetBounty returns a copy of one bounty.
func GetBounty(cur realm, id uint64) Bounty {
	return *mustBounty(id)
}

// ListBounties returns all bounties in ID order.
func ListBounties(cur realm) []Bounty {
	out := make([]Bounty, 0, len(bounties))
	for id := uint64(1); id < nextID; id++ {
		if b, ok := bounties[id]; ok {
			out = append(out, *b)
		}
	}
	return out
}

// Stats returns the board counters.
func Stats(cur realm) BoardStats { return boardStats() }

// ReputationOf returns the reputation record for an address (zero if none).
func ReputationOf(cur realm, a address) Reputation {
	if r, ok := reps[a]; ok {
		return *r
	}
	return Reputation{Hunter: a}
}

// Leaderboard returns reputations sorted by points, then earned, descending.
func Leaderboard(cur realm) []Reputation {
	out := make([]Reputation, 0, len(repOrder))
	for _, a := range repOrder {
		out = append(out, *reps[a])
	}
	for i := 0; i < len(out); i++ {
		for j := i + 1; j < len(out); j++ {
			if out[j].Points > out[i].Points ||
				(out[j].Points == out[i].Points && out[j].Earned > out[i].Earned) {
				out[i], out[j] = out[j], out[i]
			}
		}
	}
	return out
}

// StatusName renders a bounty status as a short word.
func StatusName(status int) string {
	switch status {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusDone:
		return "done"
	case StatusCancelled:
		return "cancelled"
	case StatusExpired:
		return "expired"
	default:
		return "unknown"
	}
}

// MilestoneStatusName renders a milestone status as a short word.
func MilestoneStatusName(status int) string {
	switch status {
	case MilestonePending:
		return "pending"
	case MilestoneProof:
		return "proof submitted"
	case MilestonePaid:
		return "paid"
	case MilestoneFailed:
		return "failed (refunded)"
	default:
		return "unknown"
	}
}

func mustBounty(id uint64) *Bounty {
	b, ok := bounties[id]
	if !ok {
		panic("bounty not found")
	}
	return b
}

func mustCurrent(b *Bounty) *Milestone {
	if b.Status != StatusClaimed {
		panic("bounty is not claimed")
	}
	if b.Current >= len(b.Milestones) {
		panic("no active milestone")
	}
	return &b.Milestones[b.Current]
}

func boardStats() BoardStats {
	s := BoardStats{
		Total: uint64(len(bounties)), Locked: lockedTotal(),
		PaidOut: paidTotal, Refunded: refTotal, Hunters: uint64(len(repOrder)),
	}
	for _, b := range bounties {
		switch b.Status {
		case StatusOpen:
			s.Open++
		case StatusClaimed:
			s.Claimed++
		case StatusDone:
			s.Done++
		case StatusCancelled:
			s.Cancelled++
		case StatusExpired:
			s.Expired++
		}
	}
	return s
}

func lockedTotal() int64 {
	var total int64
	for _, b := range bounties {
		total += b.Locked
	}
	return total
}

func payOut(cur realm, to address, amount int64) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(Denom, amount)})
}

// parseWeights parses "50,30,20" into percents summing to exactly 100.
func parseWeights(s string) []int {
	parts := strings.Split(s, ",")
	if len(parts) < 1 || len(parts) > MaxMilestones {
		panic("need 1-5 milestones")
	}
	ws := make([]int, 0, len(parts))
	sum := 0
	for _, p := range parts {
		w, err := strconv.Atoi(strings.TrimSpace(p))
		if err != nil || w < MinWeight || w > 100 {
			panic("each weight must be 5-100")
		}
		ws = append(ws, w)
		sum += w
	}
	if sum != 100 {
		panic("weights must sum to 100")
	}
	return ws
}

func parseTitles(s string, n int) []string {
	titles := make([]string, n)
	if strings.TrimSpace(s) == "" {
		for i := range titles {
			titles[i] = "Milestone " + strconv.Itoa(i+1)
		}
		return titles
	}
	parts := strings.Split(s, ",")
	if len(parts) != n {
		panic("milestoneTitles must match weights count")
	}
	for i, p := range parts {
		t := strings.TrimSpace(p)
		if t == "" || len(t) > 40 {
			panic("milestone title must be 1-40 chars")
		}
		titles[i] = t
	}
	return titles
}

// splitPayout splits payout into hunter and collaborator shares.
func splitPayout(payout int64, collabBps int) (int64, int64) {
	collab := payout * int64(collabBps) / 10000
	return payout - collab, collab
}
