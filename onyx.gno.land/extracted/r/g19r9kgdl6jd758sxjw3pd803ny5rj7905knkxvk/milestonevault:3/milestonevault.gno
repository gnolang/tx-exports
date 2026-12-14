// Package milestonevault is MilestoneVault: milestone-based grant escrow
// with independent reviewer quorum, scored partial settlement, a dispute
// window, and on-chain builder/sponsor reputation, as a single Gno realm.
//
// Why this exists: grant and bounty programs usually pay in one lump sum on
// one person's say-so. That is exactly how sponsors get ghosted and builders
// get stiffed. MilestoneVault splits a grant into milestones, locks the full
// amount in the realm up front, and only releases each tranche when a quorum
// of independent reviewers (never the sponsor, never the builder) scores the
// delivered evidence. A score below 100 settles proportionally instead of
// forcing an all-or-nothing fight, either party can dispute inside the
// window, and every outcome feeds a public reputation record that the next
// sponsor can actually check.
//
// Flow:
//
//	CreateGrant (sponsor locks ugnot) -> SubmitDeliverable (builder)
//	  -> Vote (reviewer quorum, scored) -> settling (dispute window)
//	  -> Release (anyone, after window)  OR  Dispute -> final reviewer vote
//	Reject quorum -> builder resubmits (max 3 attempts) or sponsor refunded.
//	CancelGrant / ExpireMilestone -> sponsor reclaims untouched tranches.
//
// Security notes (Gno v1.8.0 API):
//   - Caller identity always comes from cur.Previous().Address(), never from
//     an address parameter.
//   - The one payable entry point requires cur.Previous().IsUserCall()
//     before reading unsafe.OriginSend(), so the send envelope is guaranteed
//     to have landed at this realm (a maketx run script or intermediary
//     realm cannot fake a payment).
//   - Every non-payable entry point rejects attached coins so funds can
//     never get stranded here by accident.
//   - Coins only ever leave through a BankerTypeRealmSend banker, which can
//     spend only this realm's own balance, and only after the milestone
//     state is final (checks-effects-interactions).
//   - Escrow accounting is derivable from state alone: EscrowLocked() sums
//     every unsettled milestone, so anyone can audit it against the realm
//     balance on gnoweb.
//
// Built for the Gnome Tavern Hackathon (Gno.land x DoraHacks), Onyx testnet.
package milestonevault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// Denom is the only coin this realm escrows.
const Denom = "ugnot"

// Limits. They exist so one grant cannot bloat realm state or make Render
// unusable, and so amount*score can never overflow int64.
const (
	MaxMilestones   = 12
	MaxReviewers    = 9
	MaxAttempts     = 3
	MinMilestoneAmt = 1000             // ugnot
	MaxGrantAmt     = 1000000000000000 // 1e15 ugnot = 1e9 GNOT, overflow guard
	MaxTitleLen     = 120
	MaxDescLen      = 600
	MaxNoteLen      = 280
	MaxEvidenceLen  = 300
)

// Milestone states.
const (
	StateOpen     = "open"      // funded, waiting for the builder
	StateInReview = "in-review" // evidence submitted, reviewers voting
	StateSettling = "settling"  // quorum approved, dispute window running
	StateDisputed = "disputed"  // dispute raised, final reviewer vote
	StateReleased = "released"  // settled: builder paid (maybe partially)
	StateRefunded = "refunded"  // settled: sponsor got the tranche back
)

// Vote is one reviewer's scored decision in one review round.
type ReviewVote struct {
	Reviewer address
	Approve  bool
	Score    int // 1-100 on approve, 0-49 on reject
	Note     string
	Round    int
}

// Milestone is one escrowed tranche of a grant.
type Milestone struct {
	Title         string
	Amount        int64 // ugnot locked for this tranche
	State         string
	EvidenceURL   string
	EvidenceHash  string // sha256 hex of the deliverable, pinned by builder
	Attempts      int
	Round         int
	Votes         []ReviewVote
	AvgScore      int   // mean approver score once quorum approves
	DisputeUntil  int64 // unix seconds; Release opens after this
	DisputeReason string
	DisputedBy    address
	SubmittedAt   int64
	SettledAt     int64
	PaidBuilder   int64
	PaidSponsor   int64
}

// Grant is a sponsor-funded, milestone-split agreement with one builder.
type Grant struct {
	ID           int
	Sponsor      address
	Builder      address
	Title        string
	Description  string
	Reviewers    []address
	Quorum       int
	DisputeHours int64
	CreatedAt    int64
	Deadline     int64 // unix seconds; submissions close, expiry opens
	Cancelled    bool
	Milestones   []*Milestone
}

// Stats is the public reputation record for one address, in both roles.
type Stats struct {
	Addr               address
	GrantsFunded       int
	GrantsBuilt        int
	MilestonesReleased int
	MilestonesRefunded int
	DisputesRaised     int
	DisputesWon        int
	Funded             int64 // ugnot locked as sponsor
	Earned             int64 // ugnot received as builder
	Refunded           int64 // ugnot returned as sponsor
	ScoreSum           int   // sum of settled milestone scores as builder
	ScoreCount         int
}

var (
	grants   []*Grant
	stats    []*Stats
	nextID   int
	locked   int64 // running escrow total, cross-checked by EscrowLocked()
	released int64 // lifetime ugnot paid to builders
	refunded int64 // lifetime ugnot returned to sponsors
)

// ---------------------------------------------------------------------------
// Entry points
// ---------------------------------------------------------------------------

// CreateGrant locks a new grant in escrow and returns its ID.
//
// Attach exactly the sum of the milestone amounts as ugnot (-send). The
// milestone spec is "Title:amount;Title:amount" with amounts in ugnot, e.g.
// "Prototype:2000000;Audit fixes:3000000" for a 5 GNOT grant. Reviewers are
// a comma-separated list of g1 addresses; they must be independent (neither
// sponsor nor builder) and quorum of them must approve each milestone.
func CreateGrant(cur realm, builder address, title, description, reviewersCSV string, quorum int, disputeHours, deadlineHours int64, milestoneSpec string) int {
	if !cur.Previous().IsUserCall() {
		panic("milestonevault: CreateGrant must be a direct user call (maketx call) so the escrow payment really lands here")
	}
	sponsor := cur.Previous().Address()
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(Denom) <= 0 {
		panic("milestonevault: attach exactly one ugnot payment covering the milestones")
	}
	total := sent.AmountOf(Denom)

	title, reviewers, milestones := validateCreateGrant(sponsor, builder, title, description, reviewersCSV, quorum, disputeHours, deadlineHours, milestoneSpec, total)

	now := time.Now().Unix()
	nextID++
	g := &Grant{
		ID:           nextID,
		Sponsor:      sponsor,
		Builder:      builder,
		Title:        title,
		Description:  strings.TrimSpace(description),
		Reviewers:    reviewers,
		Quorum:       quorum,
		DisputeHours: disputeHours,
		CreatedAt:    now,
		Deadline:     now + deadlineHours*3600,
		Milestones:   milestones,
	}
	grants = append(grants, g)
	locked += total
	s := statsFor(sponsor)
	s.GrantsFunded++
	s.Funded += total
	statsFor(builder).GrantsBuilt++
	chain.Emit("GrantCreated",
		"grant", strconv.Itoa(g.ID),
		"sponsor", string(sponsor),
		"builder", string(builder),
		"total_ugnot", strconv.FormatInt(total, 10),
		"milestones", strconv.Itoa(len(milestones)),
		"quorum", strconv.Itoa(quorum),
	)
	return g.ID
}

// validateCreateGrant checks every CreateGrant argument against the
// attached total and returns the normalized title, reviewers, and
// milestones. It is separate from the entry point so the rules can be
// unit-tested directly: a test closure is not a user call, so it can never
// get past CreateGrant's IsUserCall guard to reach this code.
func validateCreateGrant(sponsor, builder address, title, description, reviewersCSV string, quorum int, disputeHours, deadlineHours int64, milestoneSpec string, total int64) (string, []address, []*Milestone) {
	requireValidAddress(builder, "builder")
	if builder == sponsor {
		panic("milestonevault: builder and sponsor must differ")
	}
	title = strings.TrimSpace(title)
	if len(title) == 0 || len(title) > MaxTitleLen {
		panic("milestonevault: title must be 1-120 characters")
	}
	if len(description) > MaxDescLen {
		panic("milestonevault: description too long (max 600 characters)")
	}
	if disputeHours < 0 || disputeHours > 720 {
		panic("milestonevault: disputeHours must be 0-720")
	}
	if deadlineHours < 1 || deadlineHours > 8760 {
		panic("milestonevault: deadlineHours must be 1-8760")
	}

	reviewers := parseReviewers(reviewersCSV, sponsor, builder)
	if quorum < 1 || quorum > len(reviewers) {
		panic("milestonevault: quorum must be between 1 and the reviewer count")
	}
	milestones, specTotal := parseMilestones(milestoneSpec)
	if specTotal != total {
		panic("milestonevault: attached " + strconv.FormatInt(total, 10) +
			"ugnot but milestones sum to " + strconv.FormatInt(specTotal, 10) + "ugnot")
	}
	if total > MaxGrantAmt {
		panic("milestonevault: grant too large")
	}
	return title, reviewers, milestones
}

// SubmitDeliverable pins evidence for one milestone: a public URL plus the
// sha256 hex of the deliverable, so what reviewers scored cannot quietly
// change afterwards. Builder only, before the grant deadline.
func SubmitDeliverable(cur realm, grantID, milestoneIdx int, evidenceURL, evidenceHash string) {
	caller := mustCallerNoCoins(cur)
	g, m := mustMilestone(grantID, milestoneIdx)
	if caller != g.Builder {
		panic("milestonevault: only the builder can submit a deliverable")
	}
	if g.Cancelled {
		panic("milestonevault: grant is cancelled")
	}
	if m.State != StateOpen {
		panic("milestonevault: milestone is not open for submission (state: " + m.State + ")")
	}
	if time.Now().Unix() > g.Deadline {
		panic("milestonevault: grant deadline has passed")
	}
	evidenceURL = strings.TrimSpace(evidenceURL)
	if !strings.HasPrefix(evidenceURL, "https://") || len(evidenceURL) > MaxEvidenceLen {
		panic("milestonevault: evidenceURL must be an https:// URL up to 300 characters")
	}
	evidenceHash = strings.ToLower(strings.TrimSpace(evidenceHash))
	if !isSHA256Hex(evidenceHash) {
		panic("milestonevault: evidenceHash must be a 64-character sha256 hex string")
	}
	m.EvidenceURL = evidenceURL
	m.EvidenceHash = evidenceHash
	m.Attempts++
	m.Round++
	m.State = StateInReview
	m.SubmittedAt = time.Now().Unix()
	chain.Emit("DeliverableSubmitted",
		"grant", strconv.Itoa(grantID),
		"milestone", strconv.Itoa(milestoneIdx),
		"attempt", strconv.Itoa(m.Attempts),
		"evidence_hash", evidenceHash,
	)
}

// Vote records one reviewer's scored decision and returns the milestone
// state after the vote. Approvals carry a completion score (1-100): when
// quorum approves, the tranche settles at the mean approver score, so 80%
// done pays 80% and refunds 20% instead of deadlocking. Rejections carry a
// score under 50 and should explain what is missing in the note. A reject
// majority that makes quorum impossible sends the milestone back for
// resubmission, or refunds the sponsor once attempts run out. In a disputed
// round the same quorum decides immediately, with no second window.
func Vote(cur realm, grantID, milestoneIdx int, approve bool, score int, note string) string {
	caller := mustCallerNoCoins(cur)
	g, m := mustMilestone(grantID, milestoneIdx)
	if !isReviewer(g, caller) {
		panic("milestonevault: only a named reviewer can vote")
	}
	if m.State != StateInReview && m.State != StateDisputed {
		panic("milestonevault: milestone is not awaiting votes (state: " + m.State + ")")
	}
	if approve && (score < 1 || score > 100) {
		panic("milestonevault: approval score must be 1-100")
	}
	if !approve && (score < 0 || score > 49) {
		panic("milestonevault: rejection score must be 0-49")
	}
	if len(note) > MaxNoteLen {
		panic("milestonevault: note too long (max 280 characters)")
	}
	for _, v := range m.Votes {
		if v.Round == m.Round && v.Reviewer == caller {
			panic("milestonevault: you already voted in this round")
		}
	}
	m.Votes = append(m.Votes, ReviewVote{
		Reviewer: caller, Approve: approve, Score: score,
		Note: strings.TrimSpace(note), Round: m.Round,
	})
	chain.Emit("ReviewVote",
		"grant", strconv.Itoa(grantID),
		"milestone", strconv.Itoa(milestoneIdx),
		"reviewer", string(caller),
		"approve", strconv.FormatBool(approve),
		"score", strconv.Itoa(score),
	)
	resolveRound(cur, g, m)
	return m.State
}

// Dispute freezes a settling milestone and sends it to a final reviewer
// vote. Either party may raise it, only inside the dispute window.
func Dispute(cur realm, grantID, milestoneIdx int, reason string) {
	caller := mustCallerNoCoins(cur)
	g, m := mustMilestone(grantID, milestoneIdx)
	if caller != g.Sponsor && caller != g.Builder {
		panic("milestonevault: only the sponsor or builder can dispute")
	}
	if m.State != StateSettling {
		panic("milestonevault: only a settling milestone can be disputed (state: " + m.State + ")")
	}
	if time.Now().Unix() > m.DisputeUntil {
		panic("milestonevault: dispute window has closed; call Release")
	}
	if len(strings.TrimSpace(reason)) == 0 || len(reason) > MaxNoteLen {
		panic("milestonevault: give a dispute reason up to 280 characters")
	}
	m.State = StateDisputed
	m.DisputeReason = strings.TrimSpace(reason)
	m.DisputedBy = caller
	m.Round++ // fresh final round; earlier votes stay as public history
	statsFor(caller).DisputesRaised++
	chain.Emit("MilestoneDisputed",
		"grant", strconv.Itoa(grantID),
		"milestone", strconv.Itoa(milestoneIdx),
		"by", string(caller),
	)
}

// Release settles an approved milestone once its dispute window has closed.
// Anyone may call it: the split was fixed by the reviewers, so there is
// nothing left to trust. Returns (paidToBuilder, refundedToSponsor).
func Release(cur realm, grantID, milestoneIdx int) (int64, int64) {
	mustCallerNoCoins(cur)
	g, m := mustMilestone(grantID, milestoneIdx)
	if m.State != StateSettling {
		panic("milestonevault: milestone is not settling (state: " + m.State + ")")
	}
	if time.Now().Unix() <= m.DisputeUntil {
		panic("milestonevault: dispute window still open until unix " +
			strconv.FormatInt(m.DisputeUntil, 10))
	}
	return settleApproved(cur, g, m)
}

// CancelGrant refunds every still-open milestone to the sponsor. Milestones
// already in review, settling, disputed, or settled are untouched, so a
// sponsor cannot yank a tranche the builder has already delivered against.
func CancelGrant(cur realm, grantID int) int64 {
	caller := mustCallerNoCoins(cur)
	g := mustGrant(grantID)
	if caller != g.Sponsor {
		panic("milestonevault: only the sponsor can cancel")
	}
	if g.Cancelled {
		panic("milestonevault: grant already cancelled")
	}
	g.Cancelled = true
	var total int64
	for _, m := range g.Milestones {
		if m.State == StateOpen {
			total += refundMilestone(g, m)
		}
	}
	if total > 0 {
		pay(cur, g.Sponsor, total)
	}
	chain.Emit("GrantCancelled",
		"grant", strconv.Itoa(grantID),
		"refunded_ugnot", strconv.FormatInt(total, 10),
	)
	return total
}

// ExpireMilestone lets the sponsor reclaim an open milestone after the grant
// deadline: the builder never delivered, so the tranche comes home instead
// of locking forever.
func ExpireMilestone(cur realm, grantID, milestoneIdx int) int64 {
	caller := mustCallerNoCoins(cur)
	g, m := mustMilestone(grantID, milestoneIdx)
	if caller != g.Sponsor {
		panic("milestonevault: only the sponsor can expire a milestone")
	}
	if m.State != StateOpen {
		panic("milestonevault: only an open milestone can expire (state: " + m.State + ")")
	}
	if time.Now().Unix() <= g.Deadline {
		panic("milestonevault: grant deadline has not passed yet")
	}
	amt := refundMilestone(g, m)
	pay(cur, g.Sponsor, amt)
	chain.Emit("MilestoneExpired",
		"grant", strconv.Itoa(grantID),
		"milestone", strconv.Itoa(milestoneIdx),
		"refunded_ugnot", strconv.FormatInt(amt, 10),
	)
	return amt
}

// ---------------------------------------------------------------------------
// Views (no coins move here)
// ---------------------------------------------------------------------------

// GrantCount returns how many grants have ever been created.
func GrantCount() int { return len(grants) }

// EscrowLocked recomputes the escrow total from milestone state. It must
// always equal the running counter and never exceed the realm balance;
// judges and sponsors can check both on gnoweb.
func EscrowLocked() int64 {
	var sum int64
	for _, g := range grants {
		for _, m := range g.Milestones {
			if m.State == StateOpen || m.State == StateInReview ||
				m.State == StateSettling || m.State == StateDisputed {
				sum += m.Amount
			}
		}
	}
	return sum
}

// Totals returns lifetime (lockedNow, paidToBuilders, refundedToSponsors).
func Totals() (int64, int64, int64) { return locked, released, refunded }

// VaultBalance reads the realm's real ugnot balance from the bank module,
// for comparison against EscrowLocked().
func VaultBalance(cur realm) int64 {
	return banker.NewReadonlyBanker().GetCoin(cur.Address(), Denom)
}

// Reputation returns one address's public record as a readable line, plus a
// 0-100 builder score: mean settled milestone score, docked 5 points per
// refunded milestone, floored at 0. No history means score 0 and "unrated"
// in Render; the score only means something once ScoreCount > 0.
func Reputation(addr address) (string, int) {
	s := findStats(addr)
	if s == nil {
		return string(addr) + ": no MilestoneVault history yet", 0
	}
	score := builderScore(s)
	line := string(addr) +
		" | funded " + gnot(s.Funded) + " across " + strconv.Itoa(s.GrantsFunded) + " grant(s)" +
		" | built " + strconv.Itoa(s.GrantsBuilt) + " grant(s), earned " + gnot(s.Earned) +
		" | milestones released " + strconv.Itoa(s.MilestonesReleased) +
		", refunded " + strconv.Itoa(s.MilestonesRefunded) +
		" | disputes raised " + strconv.Itoa(s.DisputesRaised) +
		", won " + strconv.Itoa(s.DisputesWon) +
		" | builder score " + strconv.Itoa(score) + "/100 over " +
		strconv.Itoa(s.ScoreCount) + " settled milestone(s)"
	return line, score
}

func builderScore(s *Stats) int {
	if s.ScoreCount == 0 {
		return 0
	}
	score := s.ScoreSum/s.ScoreCount - 5*s.MilestonesRefunded
	if score < 0 {
		return 0
	}
	if score > 100 {
		return 100
	}
	return score
}

// ---------------------------------------------------------------------------
// Internals
// ---------------------------------------------------------------------------

// resolveRound checks whether the current round has reached a decision.
func resolveRound(cur realm, g *Grant, m *Milestone) {
	approves, rejects, scoreSum := 0, 0, 0
	for _, v := range m.Votes {
		if v.Round != m.Round {
			continue
		}
		if v.Approve {
			approves++
			scoreSum += v.Score
		} else {
			rejects++
		}
	}
	if approves >= g.Quorum {
		m.AvgScore = scoreSum / approves
		if m.State == StateDisputed {
			// Final round: settle now, no second dispute window.
			markDisputeWinner(g, m, true)
			settleApproved(cur, g, m)
		} else {
			m.State = StateSettling
			m.DisputeUntil = time.Now().Unix() + g.DisputeHours*3600
			chain.Emit("MilestoneApproved",
				"grant", strconv.Itoa(g.ID),
				"avg_score", strconv.Itoa(m.AvgScore),
				"dispute_until", strconv.FormatInt(m.DisputeUntil, 10),
			)
		}
		return
	}
	// Quorum is impossible once rejects exceed reviewers-quorum.
	if rejects > len(g.Reviewers)-g.Quorum {
		if m.State == StateDisputed {
			markDisputeWinner(g, m, false)
			amt := refundMilestone(g, m)
			pay(cur, g.Sponsor, amt)
			return
		}
		if m.Attempts >= MaxAttempts {
			amt := refundMilestone(g, m)
			pay(cur, g.Sponsor, amt)
			chain.Emit("MilestoneRefunded",
				"grant", strconv.Itoa(g.ID),
				"reason", "attempts-exhausted",
				"refunded_ugnot", strconv.FormatInt(amt, 10),
			)
			return
		}
		// Back to the builder with the reviewers' notes on record.
		m.State = StateOpen
		m.AvgScore = 0
		chain.Emit("MilestoneRejected",
			"grant", strconv.Itoa(g.ID),
			"attempt", strconv.Itoa(m.Attempts),
		)
	}
}

// markDisputeWinner credits DisputesWon to the side the final vote
// vindicated: approval means the builder's delivery stood, rejection means
// the sponsor's money comes back.
func markDisputeWinner(g *Grant, m *Milestone, approved bool) {
	if approved {
		statsFor(g.Builder).DisputesWon++
	} else {
		statsFor(g.Sponsor).DisputesWon++
	}
}

// settleApproved pays the builder AvgScore% of the tranche and refunds the
// rest to the sponsor. State and books are final before any coin moves.
func settleApproved(cur realm, g *Grant, m *Milestone) (int64, int64) {
	paidBuilder := m.Amount * int64(m.AvgScore) / 100
	paidSponsor := m.Amount - paidBuilder
	m.State = StateReleased
	m.PaidBuilder = paidBuilder
	m.PaidSponsor = paidSponsor
	m.SettledAt = time.Now().Unix()
	locked -= m.Amount
	released += paidBuilder
	refunded += paidSponsor
	b := statsFor(g.Builder)
	b.MilestonesReleased++
	b.Earned += paidBuilder
	b.ScoreSum += m.AvgScore
	b.ScoreCount++
	s := statsFor(g.Sponsor)
	s.Refunded += paidSponsor
	chain.Emit("MilestoneReleased",
		"grant", strconv.Itoa(g.ID),
		"builder", string(g.Builder),
		"paid_builder_ugnot", strconv.FormatInt(paidBuilder, 10),
		"refunded_sponsor_ugnot", strconv.FormatInt(paidSponsor, 10),
		"avg_score", strconv.Itoa(m.AvgScore),
	)
	pay(cur, g.Builder, paidBuilder)
	pay(cur, g.Sponsor, paidSponsor)
	return paidBuilder, paidSponsor
}

// refundMilestone marks a tranche refunded and updates the books. The
// caller performs the actual payment (possibly batched, as in CancelGrant).
func refundMilestone(g *Grant, m *Milestone) int64 {
	m.State = StateRefunded
	m.PaidSponsor = m.Amount
	m.SettledAt = time.Now().Unix()
	locked -= m.Amount
	refunded += m.Amount
	statsFor(g.Builder).MilestonesRefunded++
	statsFor(g.Sponsor).Refunded += m.Amount
	return m.Amount
}

// pay sends ugnot out of the realm. Zero amounts are skipped so a 100%
// score never tries to send an empty coin set.
func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(Denom, amount)))
}

// mustCallerNoCoins authenticates a non-payable entry point and refuses
// attached coins, which would otherwise be stranded in the realm.
func mustCallerNoCoins(cur realm) address {
	if cur.Previous().IsUserCall() && !unsafe.OriginSend().IsZero() {
		panic("milestonevault: do not attach coins to this call")
	}
	return cur.Previous().Address()
}

func mustGrant(id int) *Grant {
	for _, g := range grants {
		if g.ID == id {
			return g
		}
	}
	panic("milestonevault: unknown grant ID " + strconv.Itoa(id))
}

func mustMilestone(grantID, idx int) (*Grant, *Milestone) {
	g := mustGrant(grantID)
	if idx < 0 || idx >= len(g.Milestones) {
		panic("milestonevault: milestone index out of range")
	}
	return g, g.Milestones[idx]
}

func isReviewer(g *Grant, addr address) bool {
	for _, r := range g.Reviewers {
		if r == addr {
			return true
		}
	}
	return false
}

func findStats(addr address) *Stats {
	for _, s := range stats {
		if s.Addr == addr {
			return s
		}
	}
	return nil
}

func statsFor(addr address) *Stats {
	if s := findStats(addr); s != nil {
		return s
	}
	s := &Stats{Addr: addr}
	stats = append(stats, s)
	return s
}

func requireValidAddress(addr address, role string) {
	if len(string(addr)) != 40 || !strings.HasPrefix(string(addr), "g1") {
		panic("milestonevault: " + role + " must be a g1... address")
	}
}

func parseReviewers(csv string, sponsor, builder address) []address {
	parts := strings.Split(csv, ",")
	if len(parts) < 1 || len(parts) > MaxReviewers {
		panic("milestonevault: need 1-9 reviewers")
	}
	reviewers := make([]address, 0, len(parts))
	for _, p := range parts {
		addr := address(strings.TrimSpace(p))
		requireValidAddress(addr, "reviewer")
		if addr == sponsor || addr == builder {
			panic("milestonevault: reviewers must be independent of sponsor and builder")
		}
		for _, r := range reviewers {
			if r == addr {
				panic("milestonevault: duplicate reviewer " + string(addr))
			}
		}
		reviewers = append(reviewers, addr)
	}
	return reviewers
}

func parseMilestones(spec string) ([]*Milestone, int64) {
	parts := strings.Split(spec, ";")
	if len(parts) < 1 || len(parts) > MaxMilestones {
		panic("milestonevault: need 1-12 milestones")
	}
	milestones := make([]*Milestone, 0, len(parts))
	var total int64
	for _, p := range parts {
		kv := strings.Split(strings.TrimSpace(p), ":")
		if len(kv) != 2 {
			panic("milestonevault: milestone spec must be Title:amount;Title:amount")
		}
		title := strings.TrimSpace(kv[0])
		if len(title) == 0 || len(title) > MaxTitleLen {
			panic("milestonevault: milestone title must be 1-120 characters")
		}
		amount, err := strconv.ParseInt(strings.TrimSpace(kv[1]), 10, 64)
		if err != nil || amount < MinMilestoneAmt {
			panic("milestonevault: milestone amount must be at least 1000ugnot")
		}
		total += amount
		if total > MaxGrantAmt {
			panic("milestonevault: grant too large")
		}
		milestones = append(milestones, &Milestone{
			Title: title, Amount: amount, State: StateOpen,
		})
	}
	return milestones, total
}

func isSHA256Hex(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// gnot formats ugnot as a human GNOT amount with up to 6 decimals.
func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}
