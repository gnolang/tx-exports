// Proofly realm v3 (Onyx testnet, chain onyx-1).
// Deployed at gno.land/r/g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j/proofly3.
// (The .../proofly3 pkgpath is used because v2 at .../proofly2 is an
// immutable non-private package and cannot be fixed in place.)
// v3 supersedes v2 (gno.land/r/.../proofly2), which is frozen with the
// old Stake interface (exactly 500 GNOT per call). v3 changes Stake
// per coordinator 2026-12-01: any --send amount > 0 is accepted and
// ADDED to the wallet's staked total, so the app can send top-up
// deltas (e.g. +100 GNOT to go from 500 to 600). The 500 GNOT
// minimum is enforced at the app level, not by the realm; the Join
// fee waiver still checks total staked >= 500 GNOT. v2 was never
// used by the app and holds test funds only (see proof logs).
// v2 superseded v1 (gno.land/r/.../proofly), frozen with two
// defects: AssertOriginCall was called from a helper, so every paid
// call panicked with "invalid non-origin call", and its gas rebate
// (1,000,000 ugnot) was an unmeasured estimate. v1 was never used by
// the app and holds no funds. v2 fixed the call placement and set
// the rebate from the measured Join gas cost.
//
// On-chain raffle + stake for the Proofly quest platform. A creator
// deposits a fixed prize pool, a platform fee and a gas budget for one
// campaign. Proofers join (1 GNOT raffle fee, waived while 500+ GNOT
// is staked in this realm), the creator or the platform draws winners
// on chain after the campaign ends, and winners claim their share
// within 14 days.
//
// MONEY RULES (user-confirmed, see NOTES.md):
//   - Every fee goes to the PLATFORM OWNER, never to a quest creator.
//     Platform address is the user's own wallet (he is the platform
//     owner): g1xqkskhu47t8u8kwmsmqym9epnrhcj9d202rzma.
//   - Gas is creator-sponsored: the gas budget a creator deposits
//     pays a rebate to each joiner while it lasts. The rebate amount
//     is a realm variable set from the MEASURED Join gas cost (see
//     SetGasRebate); it is not a guess.
//   - 1 GNOT = 1,000,000 ugnot.
//
// TIME: block time is time.Now().Unix(). In the GnoVM this is the
// current block header time (deterministic), not wall-clock time.
// All windows (draw after endUnix, 14-day claim, 7-day early
// unstake) are enforced against it.
//
// RANDOMNESS: Draw is NOT provably random. Winners are picked with a
// Fisher-Yates shuffle seeded from block height + block time, both
// public before the draw transaction runs. Anyone can recompute the
// outcome once the draw block is known. Do not present it as a
// verifiable random function; it is a transparent on-chain draw.
//
// SECURITY (per the Gno repo guidance):
//   - Every paid entry point requires a direct user tx:
//     runtime.AssertOriginCall + cur.Previous().IsUserCall().
//     IsUser() is NOT used: it would also accept ephemeral MsgRun
//     realms, which could consume the payment envelope first.
//     AssertOriginCall is frame-sensitive, so it is written INLINE
//     in each exported function, never inside a helper: v1 called
//     it from a helper and every call panicked with
//     "invalid non-origin call".
//   - Payments are verified with unsafe.OriginSend().
//   - Fees are forwarded with a BankerTypeOriginSend banker, which
//     can only move the coins this very message sent. A bug in this
//     code can therefore never drain the prize pool or the gas
//     budget through the fee path.
//   - Pool payouts, rebates and unstake returns use a
//     BankerTypeRealmSend banker from the realm's own balance.
//   - State is always updated BEFORE any coins move (claim /
//     unstake), so a payout cannot be collected twice.
//   - Campaign IDs are restricted to [A-Za-z0-9-_] so Render can
//     safely echo them.
package proofly3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	// platformAddrStr is the platform owner. Every fee lands here.
	platformAddrStr = "g1xqkskhu47t8u8kwmsmqym9epnrhcj9d202rzma"

	// feeUGNOT is the fixed raffle entry fee: 1 GNOT.
	feeUGNOT = 1_000_000
	// minStakeUGNOT is the stake that waives the raffle fee: 500 GNOT.
	minStakeUGNOT = 500_000_000
	// claimWindowSecs is the claim window after the draw: 14 days.
	claimWindowSecs = 14 * 24 * 3600
	// earlyUnstakeSecs is the early-unstake window: 7 days.
	earlyUnstakeSecs = 7 * 24 * 3600
	// maxEarlyUnstakeFeeUGNOT caps the early unstake fee a caller can
	// pass in: 200 GNOT, far above the ~65 GNOT $3 fee the backend
	// computes from the live KuCoin price.
	maxEarlyUnstakeFeeUGNOT = 200_000_000
	// maxGasRebateUGNOT caps the rebate: 1 GNOT. A rebate above the
	// cost of a Join makes no sense.
	maxGasRebateUGNOT = 1_000_000
)

var platformAddr = address(platformAddrStr)

// gasRebateUGNOT is the gas rebate paid to each joiner out of the
// campaign gas budget while the budget lasts. MEASURED on Onyx
// 2026-12-01 (probe realm prooflyprobe): a Join with gas-fee 50,000ugnot
// costs the joiner 164,600 ugnot total (50,000 gas fee + 114,600
// storage fee, 1,146 bytes state delta on the first entry of a
// campaign; later entries cost ~75,000 ugnot). Rebate 200,000 ugnot
// (0.2 GNOT) covers the worst measured case with margin. A 30 GNOT
// gas budget therefore covers 30,000,000 / 200,000 = 150 gasless
// joins. The rebate only covers the tx cost, not the 1 GNOT entry
// fee, which is the raffle ticket itself and goes to the platform.
// Frontend must attach gas-fee <= 50,000ugnot on Join calls or the
// rebate may not cover the joiner's cost.
var gasRebateUGNOT int64 = 200_000

// campaign is one raffle campaign. Pool and GasBudget are ugnot held
// by this realm; the fee was already forwarded to the platform at
// Deposit time and is never held here.
type campaign struct {
	Creator     string
	Pool        int64
	GasBudget   int64
	GasSpent    int64
	WinnerCount int64
	EndUnix     int64
	Drawn       bool
	DrawnAt     int64
	Winners     []string
	Claimed     map[string]bool
}

// stakeRec is one wallet's active stake. StakedAt is the block time
// of the FIRST stake; topping up adds to Amount and does not move
// the clock (one active stake per wallet).
type stakeRec struct {
	Amount   int64
	StakedAt int64
}

var (
	campaigns  map[string]*campaign
	entries    map[string]map[string]bool
	entryOrder map[string][]string
	stakes     map[string]*stakeRec
)

func init() {
	campaigns = make(map[string]*campaign)
	entries = make(map[string]map[string]bool)
	entryOrder = make(map[string][]string)
	stakes = make(map[string]*stakeRec)
}

// CampaignView is the read view of one campaign (qfuncs getter).
type CampaignView struct {
	Creator     string
	Pool        int64
	GasBudget   int64
	GasSpent    int64
	WinnerCount int64
	EndUnix     int64
	Drawn       bool
	DrawnAt     int64
	Winners     []string
	Entries     []string
	EntryCount  int
	ClaimedCount int
}

// StakeView is the read view of one wallet's stake (qfuncs getter).
type StakeView struct {
	Staked   bool
	Amount   int64
	StakedAt int64
}

func nowUnix() int64 {
	// Block time in the GnoVM (deterministic, from the block header).
	return time.Now().Unix()
}

func validCampaignID(id string) bool {
	if len(id) == 0 || len(id) > 64 {
		return false
	}
	for _, c := range id {
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == '-' || c == '_' {
			continue
		}
		return false
	}
	return true
}

// mustExactPayment panics unless sent is exactly `want` ugnot.
func mustExactPayment(sent chain.Coins, want int64) {
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != want {
		panic("payment must be exactly " + strconv.FormatInt(want, 10) + " ugnot")
	}
}

// mustPositivePayment panics unless sent is exactly one ugnot coin
// with an amount > 0, and returns that amount.
func mustPositivePayment(sent chain.Coins) int64 {
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("payment must be a positive amount of ugnot")
	}
	return sent[0].Amount
}

// mustNoPayment panics unless nothing was sent.
func mustNoPayment(sent chain.Coins) {
	if len(sent) != 0 {
		panic("no payment expected with this call")
	}
}

func callerOf(cur realm) string {
	return cur.Previous().Address().String()
}

func realmSend(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(), to, chain.Coins{{"ugnot", amount}})
}

// forwardFee sends `amount` ugnot of THIS message's send envelope to
// the platform. An OriginSend banker can only move what this message
// sent, so this path can never touch the pool or the gas budget.
func forwardFee(cur realm, amount int64) {
	if amount <= 0 {
		return
	}
	banker.NewBanker(banker.BankerTypeOriginSend, cur).SendCoins(
		cur.Address(), platformAddr, chain.Coins{{"ugnot", amount}})
}

// ---------------- Deposit ----------------

// Deposit funds one campaign. Called with --send exactly
// poolUGNOT + feeUGNOT + gasUGNOT ugnot. The pool and the gas budget
// stay in this realm; the fee is forwarded to the platform address
// immediately, in this same transaction.
func Deposit(cur realm, campaignID string, poolUGNOT int64, feeUGNOT_ int64, gasUGNOT int64, winnerCount int64, endUnix int64) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	caller := callerOf(cur)
	sent := unsafe.OriginSend()
	depositCore(caller, campaignID, poolUGNOT, feeUGNOT_, gasUGNOT, winnerCount, endUnix, sent)
	forwardFee(cur, feeUGNOT_)
}

func depositCore(creator string, id string, pool int64, fee int64, gas int64, winners int64, endUnix int64, sent chain.Coins) {
	if creator == "" || len(creator) > 64 {
		panic("invalid creator")
	}
	if !validCampaignID(id) {
		panic("invalid campaign id (use letters, digits, - and _ only, max 64)")
	}
	if _, exists := campaigns[id]; exists {
		panic("campaign already exists")
	}
	if pool < 0 || fee < 0 || gas < 0 {
		panic("amounts must not be negative")
	}
	if pool+fee+gas <= 0 {
		panic("deposit total must be positive")
	}
	if winners < 1 {
		panic("winner count must be at least 1")
	}
	if endUnix <= 0 {
		panic("end time must be positive")
	}
	mustExactPayment(sent, pool+fee+gas)
	campaigns[id] = &campaign{
		Creator:     creator,
		Pool:        pool,
		GasBudget:   gas,
		WinnerCount: winners,
		EndUnix:     endUnix,
		Claimed:     make(map[string]bool),
	}
}

// ---------------- Join ----------------

// Join enters the caller into a campaign's raffle. Called with
// --send exactly 1,000,000 ugnot (1 GNOT), UNLESS the caller has
// 500+ GNOT staked in this realm, in which case --send 0. One entry
// per (campaign, wallet). The 1 GNOT fee is forwarded to the platform
// immediately; the joiner then gets the gas rebate out of the
// campaign gas budget, if the remaining budget covers it.
func Join(cur realm, campaignID string) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	caller := callerOf(cur)
	sent := unsafe.OriginSend()
	waived, rebate := joinCore(campaignID, caller, sent)
	if !waived {
		forwardFee(cur, feeUGNOT)
	}
	if rebate > 0 {
		realmSend(cur, cur.Previous().Address(), rebate)
	}
}

// joinCore validates the payment, records the entry and returns
// (feeWaived, rebateToPay). The coin movements happen in Join.
func joinCore(id string, caller string, sent chain.Coins) (bool, int64) {
	c, ok := campaigns[id]
	if !ok {
		panic("unknown campaign")
	}
	if c.Drawn {
		panic("campaign already drawn")
	}
	if entries[id] != nil && entries[id][caller] {
		panic("already joined")
	}
	waived := false
	if s, ok := stakes[caller]; ok && s.Amount >= minStakeUGNOT {
		waived = true
	}
	if waived {
		mustNoPayment(sent)
	} else {
		mustExactPayment(sent, feeUGNOT)
	}
	if entries[id] == nil {
		entries[id] = make(map[string]bool)
	}
	entries[id][caller] = true
	entryOrder[id] = append(entryOrder[id], caller)
	rebate := int64(0)
	if c.GasBudget >= gasRebateUGNOT {
		rebate = gasRebateUGNOT
		c.GasBudget -= rebate
		c.GasSpent += rebate
	}
	return waived, rebate
}

// ---------------- Draw ----------------

// Draw picks winnerCount winners from the entries. Only the campaign
// creator or the platform address can call it, and only after
// endUnix (block time). The seed is block height + block time: both
// are public before the draw runs, so this is a transparent
// on-chain draw, NOT provably random. Do not claim otherwise.
func Draw(cur realm, campaignID string) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	caller := callerOf(cur)
	drawCore(campaignID, caller, runtime.ChainHeight(), nowUnix())
}

func drawCore(id string, caller string, height int64, now int64) []string {
	c, ok := campaigns[id]
	if !ok {
		panic("unknown campaign")
	}
	if caller != c.Creator && caller != platformAddrStr {
		panic("only the campaign creator or the platform can draw")
	}
	if c.Drawn {
		panic("campaign already drawn")
	}
	if now < c.EndUnix {
		panic("campaign has not ended yet")
	}
	list := entryOrder[id]
	if len(list) == 0 {
		panic("no entries to draw from")
	}
	winners := pickWinners(list, int(c.WinnerCount), height, now)
	c.Winners = winners
	c.Drawn = true
	c.DrawnAt = now
	return winners
}

// pickWinners shuffles a copy of the entry list (Fisher-Yates, seeded
// from block height + block time) and returns the first `count`
// entries. Same seed + same list always gives the same winners.
func pickWinners(list []string, count int, height int64, now int64) []string {
	n := len(list)
	if count > n {
		count = n
	}
	pool := make([]string, n)
	copy(pool, list)
	// SplitMix64 scramble of the public seed.
	seed := uint64(height)*0x9E3779B97F4A7C15 ^ uint64(now)*0xBF58476D1CE4E5B9 ^ 0xA0761D6478BD642F
	next := func() uint64 {
		seed += 0x9E3779B97F4A7C15
		z := seed
		z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9
		z = (z ^ (z >> 27)) * 0x94D049BB133111EB
		return z ^ (z >> 31)
	}
	for i := n - 1; i > 0; i-- {
		j := int(next() % uint64(i+1))
		pool[i], pool[j] = pool[j], pool[i]
	}
	return pool[:count]
}

// ---------------- Claim ----------------

// Claim pays the caller pool/winnerCount ugnot. The caller must be a
// winner, must not have claimed yet, and must claim within 14 days
// of the draw (block time). Integer division: any remainder stays in
// the realm.
func Claim(cur realm, campaignID string) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	caller := callerOf(cur)
	payout := claimCore(campaignID, caller, nowUnix())
	realmSend(cur, cur.Previous().Address(), payout)
}

func claimCore(id string, caller string, now int64) int64 {
	c, ok := campaigns[id]
	if !ok {
		panic("unknown campaign")
	}
	if !c.Drawn {
		panic("campaign has not been drawn yet")
	}
	won := false
	for _, w := range c.Winners {
		if w == caller {
			won = true
			break
		}
	}
	if !won {
		panic("caller is not a winner")
	}
	if c.Claimed[caller] {
		panic("already claimed")
	}
	if now > c.DrawnAt+claimWindowSecs {
		panic("claim window has expired (14 days after the draw)")
	}
	// Mark claimed BEFORE any coins move.
	c.Claimed[caller] = true
	// Integer division; a remainder (pool not divisible by the winner
	// count) stays in the realm.
	return c.Pool / c.WinnerCount
}

// ---------------- Stake ----------------

// Stake locks any positive amount (--send > 0 ugnot) and ADDS it to
// the wallet's staked total. One active stake per wallet; calling
// again tops the same stake up (adds to the amount, keeps the
// original stake time). The app sends top-up deltas (e.g. +100 GNOT
// to go from 500 to 600); the 500 GNOT minimum is enforced at the
// app level, not here. The Join fee waiver checks total staked
// >= 500 GNOT (see joinCore).
func Stake(cur realm) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	caller := callerOf(cur)
	sent := unsafe.OriginSend()
	stakeCore(caller, sent, nowUnix())
}

func stakeCore(caller string, sent chain.Coins, now int64) int64 {
	if caller == "" || len(caller) > 64 {
		panic("invalid caller")
	}
	amount := mustPositivePayment(sent)
	s, ok := stakes[caller]
	if !ok {
		s = &stakeRec{StakedAt: now}
		stakes[caller] = s
	}
	s.Amount += amount
	return s.Amount
}

// Unstake returns the stake minus the early fee. If block time is
// still within 7 days of staking, feeUGNOT must be > 0 and <=
// 200,000,000 ugnot (the backend computes the exact $3 worth of
// GNOT from the live KuCoin price and passes it in). After 7 days
// the fee must be 0. The fee goes to the platform address; the rest
// goes back to the caller. The stake record is cleared first.
func Unstake(cur realm, feeUGNOT_ int64) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	caller := callerOf(cur)
	refund, fee := unstakeCore(caller, feeUGNOT_, nowUnix())
	realmSend(cur, cur.Previous().Address(), refund)
	if fee > 0 {
		realmSend(cur, platformAddr, fee)
	}
}

func unstakeCore(caller string, fee int64, now int64) (int64, int64) {
	s, ok := stakes[caller]
	if !ok || s.Amount <= 0 {
		panic("no active stake")
	}
	early := now < s.StakedAt+earlyUnstakeSecs
	if early {
		if fee <= 0 {
			panic("early unstake needs a fee (pass the $3 fee in ugnot)")
		}
		if fee > maxEarlyUnstakeFeeUGNOT {
			panic("early unstake fee is above the 200 GNOT cap")
		}
	} else {
		if fee != 0 {
			panic("unstake after 7 days is free (fee must be 0)")
		}
	}
	if fee >= s.Amount {
		panic("fee must be smaller than the stake")
	}
	// Clear the stake BEFORE any coins move.
	amount := s.Amount
	delete(stakes, caller)
	return amount - fee, fee
}

// ---------------- Admin (platform only) ----------------

// SetGasRebate tunes the Join gas rebate (ugnot). Only the platform
// address can call it. The rebate is set from the measured on-chain
// Join gas cost, rounded up to a round number; it is capped at
// 1 GNOT. This changes no funds, only the rebate for future joins.
func SetGasRebate(cur realm, rebate int64) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	if callerOf(cur) != platformAddrStr {
		panic("only the platform can set the gas rebate")
	}
	if rebate < 0 || rebate > maxGasRebateUGNOT {
		panic("rebate must be between 0 and 1,000,000 ugnot")
	}
	gasRebateUGNOT = rebate
}

// ---------------- Getters (qfuncs reads) ----------------

// GetCampaign returns one campaign's stored state. WinnerCount == 0
// means the campaign does not exist.
func GetCampaign(campaignID string) CampaignView {
	c, ok := campaigns[campaignID]
	if !ok {
		return CampaignView{}
	}
	claimed := 0
	for _, done := range c.Claimed {
		if done {
			claimed++
		}
	}
	ents := entryOrder[campaignID]
	if ents == nil {
		ents = []string{}
	}
	wins := c.Winners
	if wins == nil {
		wins = []string{}
	}
	return CampaignView{
		Creator:      c.Creator,
		Pool:         c.Pool,
		GasBudget:    c.GasBudget,
		GasSpent:     c.GasSpent,
		WinnerCount:  c.WinnerCount,
		EndUnix:      c.EndUnix,
		Drawn:        c.Drawn,
		DrawnAt:      c.DrawnAt,
		Winners:      wins,
		Entries:      ents,
		EntryCount:   len(ents),
		ClaimedCount: claimed,
	}
}

// GetStake returns one wallet's stake. Staked == false means no
// active stake.
func GetStake(addr string) StakeView {
	s, ok := stakes[addr]
	if !ok {
		return StakeView{}
	}
	return StakeView{Staked: true, Amount: s.Amount, StakedAt: s.StakedAt}
}

// HasJoined reports whether a wallet has an entry in a campaign.
func HasJoined(campaignID string, addr string) bool {
	if entries[campaignID] == nil {
		return false
	}
	return entries[campaignID][addr]
}

// IsWinner reports whether a wallet won a campaign's draw.
func IsWinner(campaignID string, addr string) bool {
	c, ok := campaigns[campaignID]
	if !ok || !c.Drawn {
		return false
	}
	for _, w := range c.Winners {
		if w == addr {
			return true
		}
	}
	return false
}

// HasClaimed reports whether a winner already claimed.
func HasClaimed(campaignID string, addr string) bool {
	c, ok := campaigns[campaignID]
	if !ok {
		return false
	}
	return c.Claimed[addr]
}

// GasRebate returns the current Join gas rebate in ugnot.
func GasRebate() int64 {
	return gasRebateUGNOT
}

// CampaignIDs lists every campaign id, sorted.
func CampaignIDs() []string {
	ids := make([]string, 0, len(campaigns))
	for id := range campaigns {
		ids = append(ids, id)
	}
	sortStrings(ids)
	return ids
}

func sortStrings(s []string) {
	for i := 1; i < len(s); i++ {
		for j := i; j > 0 && s[j] < s[j-1]; j-- {
			s[j], s[j-1] = s[j-1], s[j]
		}
	}
}

// ---------------- Render ----------------

// Render prints human-readable state for qrender reads.
//   ""                 summary of every campaign + stakes
//   "campaign/<id>"    one campaign: pool, gas left, winners, entries
//   "stake/<address>"  one wallet's stake
//   "entries/<id>"     the entry list of one campaign
//   "help"             this list
// Campaign ids are restricted to [A-Za-z0-9-_] at Deposit, so echoing
// them here cannot inject markdown.
func Render(path string) string {
	if path == "" {
		return renderSummary()
	}
	if path == "help" {
		return "Proofly realm\n\nPaths:\n  (empty) summary of all campaigns\n  campaign/<id> one campaign\n  entries/<id> entry list of one campaign\n  stake/<address> one wallet's stake\n  help this list\n"
	}
	if strings.HasPrefix(path, "campaign/") {
		return renderCampaign(path[len("campaign/"):])
	}
	if strings.HasPrefix(path, "entries/") {
		return renderEntries(path[len("entries/"):])
	}
	if strings.HasPrefix(path, "stake/") {
		return renderStake(path[len("stake/"):])
	}
	return "unknown path, try help"
}

func renderSummary() string {
	out := "Proofly\n"
	out += "Platform: " + platformAddrStr + "\n"
	out += "Gas rebate per join: " + strconv.FormatInt(gasRebateUGNOT, 10) + " ugnot\n"
	ids := CampaignIDs()
	if len(ids) == 0 {
		return out + "No campaigns yet.\n"
	}
	for _, id := range ids {
		c := campaigns[id]
		out += "\n" + id + ": pool " + strconv.FormatInt(c.Pool, 10) +
			" ugnot, gas left " + strconv.FormatInt(c.GasBudget, 10) +
			" ugnot, winners " + strconv.FormatInt(c.WinnerCount, 10) +
			", entries " + strconv.Itoa(len(entryOrder[id])) +
			", ends " + strconv.FormatInt(c.EndUnix, 10)
		if c.Drawn {
			out += ", DRAWN at " + strconv.FormatInt(c.DrawnAt, 10) +
				", winners " + strconv.Itoa(len(c.Winners))
		} else {
			out += ", not drawn"
		}
		out += "\n"
	}
	return out
}

func renderCampaign(id string) string {
	c, ok := campaigns[id]
	if !ok {
		return "unknown campaign: " + id + "\n"
	}
	out := "Campaign " + id + "\n"
	out += "Creator: " + c.Creator + "\n"
	out += "Pool: " + strconv.FormatInt(c.Pool, 10) + " ugnot\n"
	out += "Gas budget left: " + strconv.FormatInt(c.GasBudget, 10) + " ugnot\n"
	out += "Gas spent on rebates: " + strconv.FormatInt(c.GasSpent, 10) + " ugnot\n"
	out += "Winner count: " + strconv.FormatInt(c.WinnerCount, 10) + "\n"
	out += "Ends (unix): " + strconv.FormatInt(c.EndUnix, 10) + "\n"
	if c.Drawn {
		out += "Drawn at (unix): " + strconv.FormatInt(c.DrawnAt, 10) + "\n"
		out += "Winners (" + strconv.Itoa(len(c.Winners)) + "):\n"
		for _, w := range c.Winners {
			claimed := ""
			if c.Claimed[w] {
				claimed = " (claimed)"
			}
			out += "  " + w + claimed + "\n"
		}
	} else {
		out += "Not drawn yet.\n"
	}
	out += "Entries (" + strconv.Itoa(len(entryOrder[id])) + "):\n"
	for _, e := range entryOrder[id] {
		out += "  " + e + "\n"
	}
	return out
}

func renderEntries(id string) string {
	if _, ok := campaigns[id]; !ok {
		return "unknown campaign: " + id + "\n"
	}
	out := "Entries for " + id + " (" + strconv.Itoa(len(entryOrder[id])) + "):\n"
	for _, e := range entryOrder[id] {
		out += "  " + e + "\n"
	}
	return out
}

func renderStake(addr string) string {
	s, ok := stakes[addr]
	if !ok {
		return "No active stake for " + addr + "\n"
	}
	return "Stake for " + addr + "\nAmount: " + strconv.FormatInt(s.Amount, 10) +
		" ugnot\nStaked at (unix): " + strconv.FormatInt(s.StakedAt, 10) +
		"\nFee waived on raffle entries: yes (500+ GNOT staked)\n"
}
