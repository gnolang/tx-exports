// Package verdict is an on-chain prediction market for Gno.land, paid in GNOT.
//
// Two kinds of markets:
//
//   - GovDAO markets: "Will GovDAO proposal #N pass?". Anyone can open one for
//     an active proposal. They settle trustlessly: Settle() reads the proposal
//     status straight from gno.land/r/gov/dao, so no oracle and no admin are
//     involved. Betting closes automatically once voting ends.
//
//   - Community markets: any yes/no question with a close time. Opening one
//     locks a small creator bond. After the close time the creator proposes
//     the outcome, and it only becomes final after a 48-hour challenge window.
//     Anyone can dispute a proposal during that window by matching the bond;
//     the admin then rules, and whoever was wrong loses their bond to the
//     other side. The creator may not bet on their own market. If the
//     creator never proposes, anyone can void the market after the deadline
//     and every bettor is refunded in full.
//
// Betting is pari-mutuel (see gno.land/p/g1ur6vq9feg6ehnvgysf2chm49a6z3yguzf80rjh/parimutuel): winners split
// the losing side pro rata. A small fee (default 1%) is taken only when a
// market has both winners and losers, and half of it goes to the market's
// creator, so asking good questions pays.
package verdict

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	pm "gno.land/p/g1ur6vq9feg6ehnvgysf2chm49a6z3yguzf80rjh/parimutuel"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/sys/users"
)

const (
	denom = "ugnot"

	// MinBet is 0.1 GNOT.
	MinBet int64 = 100_000

	maxQuestionLen = 200
	minCloseHours  = 1
	maxCloseHours  = 24 * 90 // 90 days
	resolveWindow  = 7 * 24 * time.Hour
	govResolveBy   = 60 * 24 * time.Hour

	// ChallengeWindow is how long a proposed community outcome can be disputed.
	ChallengeWindow = 48 * time.Hour
	// RulingWindow is how long the admin has to rule on a dispute. After it,
	// anyone can void the market: bettors and both bonds are refunded.
	RulingWindow = 14 * 24 * time.Hour

	// CreatorShareBps is the creator's share of the market fee (50%).
	CreatorShareBps int64 = 5_000

	minBond int64 = 100_000       // 0.1 GNOT
	maxBond int64 = 1_000_000_000 // 1,000 GNOT
)

// Kind of market.
type Kind int

const (
	KindCommunity Kind = iota
	KindGovDAO
)

// Market is one yes/no question with its betting pool.
type Market struct {
	ID         int
	Kind       Kind
	Question   string
	Creator    address
	ProposalID int64 // only for KindGovDAO
	CreatedAt  time.Time
	CloseAt    time.Time // community markets: betting closes here
	ResolveBy  time.Time // after this, an unresolved market can be voided
	ResolvedAt time.Time
	Note       string // how it was resolved
	Pool       *pm.Pool

	// Community markets only.
	Bond          int64      // creator bond, locked until the market is final
	Proposed      pm.Outcome // outcome proposed by the creator (Pending = none yet)
	ProposedAt    time.Time
	ChallengeEnds time.Time
	Disputer      address // set when someone disputes the proposal
	DisputedAt    time.Time
	RuleBy        time.Time // admin must rule on a dispute before this

	Paused bool // admin can freeze betting on one market
}

// Market statuses, as shown in Render and JSON.
const (
	StatusOpen     = "open"     // taking bets
	StatusClosed   = "closed"   // betting over, waiting for the outcome
	StatusProposed = "proposed" // outcome proposed, challenge window running
	StatusDisputed = "disputed" // proposal disputed, waiting for the admin's ruling
	StatusResolved = "resolved" // final; winners can claim
)

// Status returns where a market is in its life cycle.
func (m *Market) Status() string {
	switch {
	case m.Pool.Outcome() != pm.Pending:
		return StatusResolved
	case m.Disputer != "":
		return StatusDisputed
	case m.Proposed != pm.Pending:
		return StatusProposed
	case m.Kind == KindCommunity && !time.Now().Before(m.CloseAt):
		return StatusClosed
	}
	return StatusOpen
}

// Stats tracks a bettor's lifetime record for the leaderboard.
type Stats struct {
	Wagered  int64
	Returned int64
	Bets     int
	Wins     int

	CreatorEarned int64 // fee share earned from markets this address created
}

// Profit returns returned minus wagered on settled positions.
func (s *Stats) Profit() int64 { return s.Returned - s.Wagered }

var (
	markets    avl.Tree // zero-padded id -> *Market
	govMarkets avl.Tree // proposal id -> market id
	stats      avl.Tree // address -> *Stats
	nextID     = 1

	admin        address
	feeRecipient address
	feeBps       int64 = 100 // 1%

	creatorBond int64 = 2_000_000   // 2 GNOT, for markets created from now on
	maxBet      int64 = 100_000_000 // 100 GNOT per bet during launch; 0 = no cap

	totalVolume int64
)

func init(cur realm) {
	admin = unsafe.OriginCaller()
	feeRecipient = admin
}

// ---------------------------------------------------------------------------
// Market creation

// CreateMarket opens a community market. Attach the creator bond with -send
// (2 GNOT by default, see CreatorBond). closeInHours sets when betting closes;
// the creator then has 7 days to propose the outcome. The bond comes back
// once the market is final, unless a dispute proves the creator wrong.
func CreateMarket(cur realm, question string, closeInHours int) int {
	assertUser(cur)
	caller := cur.Previous().Address()

	question = strings.TrimSpace(question)
	if question == "" {
		panic("question is required")
	}
	if len(question) > maxQuestionLen {
		panic(ufmt.Sprintf("question too long (max %d chars)", maxQuestionLen))
	}
	if closeInHours < minCloseHours || closeInHours > maxCloseHours {
		panic(ufmt.Sprintf("closeInHours must be between %d and %d", minCloseHours, maxCloseHours))
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) != creatorBond {
		panic(ufmt.Sprintf("attach the %s GNOT creator bond: -send %dugnot", fmtGNOT(creatorBond), creatorBond))
	}

	now := time.Now()
	closeAt := now.Add(time.Duration(closeInHours) * time.Hour)
	m := &Market{
		ID:        nextID,
		Kind:      KindCommunity,
		Question:  question,
		Creator:   caller,
		CreatedAt: now,
		CloseAt:   closeAt,
		ResolveBy: closeAt.Add(resolveWindow),
		Pool:      pm.New(feeBps),
		Bond:      creatorBond,
	}
	saveNew(m)
	chain.Emit("MarketCreated", "id", strconv.Itoa(m.ID), "kind", "community", "creator", caller.String(),
		"bond", strconv.FormatInt(creatorBond, 10))
	return m.ID
}

// CreateGovDAOMarket opens "Will GovDAO proposal #pid pass?". The proposal
// must currently be open for votes, and there can only be one market per
// proposal.
func CreateGovDAOMarket(cur realm, pid int64) int {
	assertUser(cur)
	caller := cur.Previous().Address()

	key := strconv.FormatInt(pid, 10)
	if govMarkets.Has(key) {
		panic("a market for this proposal already exists: " + mustGetGovMarketID(key))
	}
	status := govStatus(0, cur, pid)
	if status != statusActive {
		panic("proposal #" + key + " is not open for votes (status: " + status + ")")
	}

	title := govTitle(pid)
	q := "Will GovDAO proposal #" + key + " pass?"
	if title != "" {
		q = "Will GovDAO proposal #" + key + " (" + clamp(title, 120) + ") pass?"
	}

	now := time.Now()
	m := &Market{
		ID:         nextID,
		Kind:       KindGovDAO,
		Question:   q,
		Creator:    caller,
		ProposalID: pid,
		CreatedAt:  now,
		ResolveBy:  now.Add(govResolveBy),
		Pool:       pm.New(feeBps),
	}
	saveNew(m)
	govMarkets.Set(key, m.ID)
	chain.Emit("MarketCreated", "id", strconv.Itoa(m.ID), "kind", "govdao", "proposal", key, "creator", caller.String())
	return m.ID
}

// ---------------------------------------------------------------------------
// Betting

// Bet stakes the attached GNOT (-send) on side "yes" or "no".
func Bet(cur realm, id int, side string) {
	assertUser(cur)
	caller := cur.Previous().Address()
	m := mustGet(id)

	s, err := pm.ParseSide(side)
	if err != nil {
		panic(err.Error())
	}

	sent := unsafe.OriginSend()
	amount := sent.AmountOf(denom)
	if len(sent) != 1 || amount <= 0 {
		panic("attach GNOT only, e.g. -send 1000000ugnot")
	}
	if amount < MinBet {
		panic(ufmt.Sprintf("minimum bet is %s GNOT", fmtGNOT(MinBet)))
	}
	if maxBet > 0 && amount > maxBet {
		panic(ufmt.Sprintf("maximum bet is %s GNOT during launch", fmtGNOT(maxBet)))
	}
	if m.Paused {
		panic("betting is paused on this market")
	}

	switch m.Kind {
	case KindCommunity:
		if caller == m.Creator {
			panic("the resolver of a community market cannot bet on it")
		}
		if !time.Now().Before(m.CloseAt) {
			panic("betting is closed for this market")
		}
	case KindGovDAO:
		if st := govStatus(0, cur, m.ProposalID); st != statusActive {
			panic("voting has ended for this proposal (status: " + st + "), betting is closed")
		}
	}

	if err := m.Pool.Place(caller, s, amount); err != nil {
		panic(err.Error())
	}

	st := getStats(caller)
	st.Wagered += amount
	st.Bets++
	totalVolume += amount

	chain.Emit("BetPlaced",
		"id", strconv.Itoa(id),
		"side", s.String(),
		"amount", strconv.FormatInt(amount, 10),
		"bettor", caller.String(),
	)
}

// ---------------------------------------------------------------------------
// Resolution

// Settle resolves a GovDAO market from the live proposal status. Anyone can
// call it once the proposal is accepted or denied.
func Settle(cur realm, id int) {
	assertUser(cur)
	m := mustGet(id)
	if m.Kind != KindGovDAO {
		panic("only GovDAO markets settle automatically; the creator resolves community markets")
	}
	assertPending(m)

	st := govStatus(0, cur, m.ProposalID)
	var o pm.Outcome
	switch st {
	case statusAccepted:
		o = pm.Yes
	case statusDenied:
		o = pm.No
	default:
		panic("proposal is still " + st + ", cannot settle yet")
	}
	finalize(cur, m, o, "settled from GovDAO: proposal "+strings.ToLower(st))
}

// Resolve lets the creator of a community market propose the outcome
// ("yes", "no" or "void") after betting has closed. The proposal becomes
// final after the 48-hour challenge window unless someone disputes it.
func Resolve(cur realm, id int, outcome string) {
	assertUser(cur)
	caller := cur.Previous().Address()
	m := mustGet(id)
	if m.Kind != KindCommunity {
		panic("GovDAO markets settle from on-chain data: call Settle")
	}
	assertPending(m)
	if caller != m.Creator {
		panic("only the market creator can resolve it")
	}
	if m.Proposed != pm.Pending {
		panic("an outcome was already proposed: " + m.Proposed.String())
	}
	now := time.Now()
	if now.Before(m.CloseAt) {
		panic("betting has not closed yet")
	}
	if !now.Before(m.ResolveBy) {
		panic("resolution window has passed; anyone can call VoidExpired")
	}

	m.Proposed = parseOutcome(outcome)
	m.ProposedAt = now
	m.ChallengeEnds = now.Add(ChallengeWindow)
	chain.Emit("OutcomeProposed", "id", strconv.Itoa(id), "outcome", m.Proposed.String(),
		"challengeEnds", strconv.FormatInt(m.ChallengeEnds.Unix(), 10))
}

// Dispute challenges a proposed outcome during the challenge window. Attach
// the same bond as the creator (-send). The admin then rules: if the
// proposal was wrong, the disputer gets both bonds back; if it was right,
// the creator does.
func Dispute(cur realm, id int) {
	assertUser(cur)
	caller := cur.Previous().Address()
	m := mustGet(id)
	if m.Kind != KindCommunity {
		panic("GovDAO markets settle from on-chain data and cannot be disputed")
	}
	assertPending(m)
	if m.Proposed == pm.Pending {
		panic("nothing to dispute: no outcome has been proposed yet")
	}
	if m.Disputer != "" {
		panic("this market is already disputed")
	}
	if caller == m.Creator {
		panic("the creator cannot dispute their own proposal")
	}
	now := time.Now()
	if !now.Before(m.ChallengeEnds) {
		panic("the challenge window has ended")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) != m.Bond {
		panic(ufmt.Sprintf("attach a %s GNOT dispute bond: -send %dugnot", fmtGNOT(m.Bond), m.Bond))
	}
	m.Disputer = caller
	m.DisputedAt = now
	m.RuleBy = now.Add(RulingWindow)
	chain.Emit("OutcomeDisputed", "id", strconv.Itoa(id), "disputer", caller.String())
}

// Finalize makes an undisputed proposal final once the challenge window is
// over, and returns the creator's bond. Anyone can call it.
func Finalize(cur realm, id int) {
	assertUser(cur)
	m := mustGet(id)
	if m.Kind != KindCommunity {
		panic("GovDAO markets settle from on-chain data: call Settle")
	}
	assertPending(m)
	if m.Proposed == pm.Pending {
		panic("no outcome has been proposed yet")
	}
	if m.Disputer != "" {
		panic("this market is disputed: waiting for the admin's ruling")
	}
	if time.Now().Before(m.ChallengeEnds) {
		panic("the challenge window is still open until " + fmtTime(m.ChallengeEnds))
	}
	finalize(cur, m, m.Proposed, "proposed by creator, unchallenged for 48h")
	returnBond(cur, m, m.Creator, m.Bond)
}

// Rule settles a disputed market (admin only). If the ruling matches the
// creator's proposal, the creator gets both bonds; otherwise the disputer
// does.
func Rule(cur realm, id int, outcome string) {
	assertUser(cur)
	assertAdmin(cur)
	m := mustGet(id)
	assertPending(m)
	if m.Disputer == "" {
		panic("only disputed markets need a ruling")
	}
	o := parseOutcome(outcome)
	winner := m.Disputer
	if o == m.Proposed {
		winner = m.Creator
	}
	finalize(cur, m, o, "ruled "+o.String()+" by admin after a dispute")
	returnBond(cur, m, winner, 2*m.Bond)
	chain.Emit("DisputeRuled", "id", strconv.Itoa(id), "outcome", o.String(), "bondsTo", winner.String())
}

// VoidExpired refunds everyone when a market was not resolved in time: a
// community market with no proposal by its deadline (the creator's bond goes
// to the treasury), a dispute the admin did not rule on within 14 days (both
// bonds are returned), or a GovDAO market that never settled.
func VoidExpired(cur realm, id int) {
	assertUser(cur)
	m := mustGet(id)
	assertPending(m)
	now := time.Now()
	switch {
	case m.Disputer != "":
		if now.Before(m.RuleBy) {
			panic("waiting for the admin's ruling; void is possible after " + fmtTime(m.RuleBy))
		}
		finalize(cur, m, pm.Void, "voided: dispute was not ruled on in time")
		returnBond(cur, m, m.Creator, m.Bond)
		returnBond(cur, m, m.Disputer, m.Bond)
	case m.Proposed != pm.Pending:
		panic("an outcome was proposed: call Finalize after the challenge window")
	default:
		if now.Before(m.ResolveBy) {
			panic("market can still be resolved; void is possible after " + fmtTime(m.ResolveBy))
		}
		finalize(cur, m, pm.Void, "voided: not resolved in time")
		returnBond(cur, m, feeRecipient, m.Bond)
	}
}

// AdminVoid lets the admin void an undisputed community market that is not
// final yet (spam, ambiguous or abusive questions). Every bettor is refunded
// in full and the creator's bond goes to the treasury. Disputed markets go
// through Rule instead. GovDAO markets cannot be touched by the admin.
func AdminVoid(cur realm, id int, reason string) {
	assertUser(cur)
	assertAdmin(cur)
	m := mustGet(id)
	if m.Kind != KindCommunity {
		panic("GovDAO markets cannot be voided by the admin")
	}
	assertPending(m)
	if m.Disputer != "" {
		panic("this market is disputed: use Rule")
	}
	finalize(cur, m, pm.Void, "voided by admin: "+clamp(reason, 140))
	returnBond(cur, m, feeRecipient, m.Bond)
}

func finalize(cur realm, m *Market, o pm.Outcome, note string) {
	final, err := m.Pool.Resolve(o)
	if err != nil {
		panic(err.Error())
	}
	m.ResolvedAt = time.Now()
	m.Note = note
	if final == pm.Void && o != pm.Void {
		m.Note = note + " (winning side was empty, so everyone is refunded)"
	}
	if fee := m.Pool.Fee(); fee > 0 {
		share := fee * CreatorShareBps / 10_000
		send(cur, m.Creator, share)
		getStats(m.Creator).CreatorEarned += share
		send(cur, feeRecipient, fee-share)
	}
	chain.Emit("MarketResolved", "id", strconv.Itoa(m.ID), "outcome", final.String())
}

// ---------------------------------------------------------------------------
// Claiming

// Claim pays out the caller's winnings (or refund) for a resolved market.
func Claim(cur realm, id int) int64 {
	assertUser(cur)
	caller := cur.Previous().Address()
	m := mustGet(id)

	pos := m.Pool.Position(caller)
	amount, err := m.Pool.Claim(caller)
	if err != nil {
		panic(err.Error())
	}
	send(cur, caller, amount)

	st := getStats(caller)
	st.Returned += amount
	if m.Pool.Outcome() != pm.Void && amount > pos.Total() {
		st.Wins++
	}
	if m.Pool.Outcome() == pm.Void {
		// A refund is not a bet: take it out of the record entirely.
		st.Wagered -= pos.Total()
		st.Returned -= amount
	}

	chain.Emit("Claimed", "id", strconv.Itoa(id), "amount", strconv.FormatInt(amount, 10), "bettor", caller.String())
	return amount
}

// ---------------------------------------------------------------------------
// Admin

// SetFee sets the fee for markets created from now on (max 3%).
func SetFee(cur realm, bps int64) {
	assertUser(cur)
	assertAdmin(cur)
	if bps < 0 || bps > 300 {
		panic("fee must be between 0 and 300 bps")
	}
	feeBps = bps
}

// SetFeeRecipient changes where fees are sent.
func SetFeeRecipient(cur realm, addr address) {
	assertUser(cur)
	assertAdmin(cur)
	if !addr.IsValid() {
		panic("invalid address")
	}
	feeRecipient = addr
}

// SetCreatorBond sets the bond for community markets created from now on.
func SetCreatorBond(cur realm, ugnot int64) {
	assertUser(cur)
	assertAdmin(cur)
	if ugnot < minBond || ugnot > maxBond {
		panic(ufmt.Sprintf("bond must be between %s and %s GNOT", fmtGNOT(minBond), fmtGNOT(maxBond)))
	}
	creatorBond = ugnot
}

// SetMaxBet caps a single bet (in ugnot). 0 removes the cap.
func SetMaxBet(cur realm, ugnot int64) {
	assertUser(cur)
	assertAdmin(cur)
	if ugnot != 0 && ugnot < MinBet {
		panic("cap must be 0 (no cap) or at least the minimum bet")
	}
	maxBet = ugnot
}

// SetPaused freezes or unfreezes betting on one market. Resolution, disputes
// and claims keep working.
func SetPaused(cur realm, id int, paused bool) {
	assertUser(cur)
	assertAdmin(cur)
	m := mustGet(id)
	m.Paused = paused
	chain.Emit("MarketPaused", "id", strconv.Itoa(id), "paused", strconv.FormatBool(paused))
}

// TransferAdmin hands admin rights to a new address.
func TransferAdmin(cur realm, addr address) {
	assertUser(cur)
	assertAdmin(cur)
	if !addr.IsValid() {
		panic("invalid address")
	}
	admin = addr
}

// ---------------------------------------------------------------------------
// Read-only getters (handy for other realms, bots and frontends)

// CreatorBond returns the bond (ugnot) needed to open a community market.
func CreatorBond() int64 { return creatorBond }

// MaxBet returns the per-bet cap in ugnot (0 = no cap).
func MaxBet() int64 { return maxBet }

// Admin returns the admin address.
func Admin() address { return admin }

// MarketStatus returns "open", "closed", "proposed", "disputed" or "resolved".
func MarketStatus(id int) string { return mustGet(id).Status() }

// DisplayName returns "@name" for a registered gno.land user, or a short
// address otherwise.
func DisplayName(addr address) string { return shortAddr(addr) }

// MarketCount returns how many markets exist.
func MarketCount() int { return nextID - 1 }

// GetOdds returns the YES share in basis points and the pool sizes.
func GetOdds(id int) (yesBps, yesStake, noStake int64) {
	m := mustGet(id)
	return m.Pool.YesBps(), m.Pool.YesStake(), m.Pool.NoStake()
}

// GetOutcome returns "pending", "yes", "no" or "void".
func GetOutcome(id int) string { return mustGet(id).Pool.Outcome().String() }

// PendingPayout returns what addr could claim right now on market id.
func PendingPayout(id int, addr address) int64 { return mustGet(id).Pool.Payout(addr) }

// MarketForProposal returns the market id for a GovDAO proposal, or 0.
func MarketForProposal(pid int64) int {
	v := govMarkets.Get(strconv.FormatInt(pid, 10))
	if v == nil {
		return 0
	}
	return v.(int)
}

// ---------------------------------------------------------------------------
// helpers

func assertUser(cur realm) {
	// OriginSend only describes a real payment to this realm when the caller
	// is the origin EOA itself (see r/demo/defi/atomicswap for the reasoning).
	if !cur.Previous().IsUserCall() {
		panic("call this function directly (gnokey maketx call / wallet)")
	}
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
}

func assertPending(m *Market) {
	if m.Pool.Outcome() != pm.Pending {
		panic("market is already resolved (" + m.Pool.Outcome().String() + ")")
	}
}

func parseOutcome(s string) pm.Outcome {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "yes":
		return pm.Yes
	case "no":
		return pm.No
	case "void":
		return pm.Void
	}
	panic("outcome must be yes, no or void")
}

func returnBond(cur realm, m *Market, to address, amount int64) {
	if amount <= 0 || to == "" {
		return
	}
	send(cur, to, amount)
	chain.Emit("BondPaid", "id", strconv.Itoa(m.ID), "to", to.String(), "amount", strconv.FormatInt(amount, 10))
}

// username returns the registered gno.land name for addr, or "".
func username(addr address) string {
	if u := users.ResolveAddress(addr); u != nil {
		return u.Name()
	}
	return ""
}

func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{denom, amount}})
}

func saveNew(m *Market) {
	markets.Set(idKey(m.ID), m)
	nextID++
}

func mustGet(id int) *Market {
	v := markets.Get(idKey(id))
	if v == nil {
		panic("market not found: " + strconv.Itoa(id))
	}
	return v.(*Market)
}

func mustGetGovMarketID(key string) string {
	return strconv.Itoa(govMarkets.Get(key).(int))
}

func getStats(addr address) *Stats {
	v := stats.Get(addr.String())
	if v != nil {
		return v.(*Stats)
	}
	s := &Stats{}
	stats.Set(addr.String(), s)
	return s
}

// idKey zero-pads ids so the avl tree iterates in creation order.
func idKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func clamp(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "…"
}
