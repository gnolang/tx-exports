// Bribe the Keeper — a deterministic tavern-keeper game realm.
//
// The keeper is a deterministic personality engine (fixed move tables per
// keeper, replayed on-chain from a transcript). It is NOT an LLM and makes
// no claim to be one: the same transcript against the same keeper always
// produces the same result, which is what makes ranked play verifiable.
//
// Currencies, kept strictly separate:
//   - GOLD is a fictional score currency only (purse, bribes, loot, score).
//     Gold is never a token and can never be withdrawn.
//   - GNOT (ugnot) is the real prize pool only: ranked stakes and patron
//     tips go in, epoch prizes to the top full-clear entries come out.
//     There is NO owner withdraw function. Ever.
//
// Engine + economy implement ../ENGINE-SPEC.md, including coordinator
// clarifications: Forgetful decay applies only to keeper 3; Listen neither
// consumes nor is boosted by a pending tell bonus (a 0-Trust non-Listen
// move does consume it); thrown-out beats full-clear on the same move;
// the Bribe repeat counter is shared across tiers; Grab after exactly
// 8 moves is valid; transcripts are strict uppercase with per-token
// whitespace trimmed and empty tokens rejected.
package bribethekeeper

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// ---------------------------------------------------------------------------
// Constants (ENGINE-SPEC.md)
// ---------------------------------------------------------------------------

const (
	blocksPerDay   = 17280 // 1 chainDay
	daysPerEpoch   = 7
	stakeUgnot     = 50000 // exactly 0.05 GNOT per ranked attempt
	claimWindowBlk = 30 * blocksPerDay

	turnsPerRun  = 8
	startingGold = 200 // fictional score currency

	// --- Engine tuning (single place; balance patches touch only here
	// and the move tables below) ---
	tellBonusPct    = 150 // Listen tell: next non-Listen Trust gain x150%
	forgetfulDecay  = 4   // keeper 3 only: Trust -= 4 at turns 2..8
	fullClearBonus  = 100 // gold points
	unusedTurnBonus = 25  // gold points per unused turn on full clear
	prizePct        = 90  // % of pool paid out per epoch
	share1Pct       = 50  // % of prize
	share2Pct       = 30  // % of prize; share3 takes the remainder
)

var (
	keeperNames = []string{"Greedy", "Paranoid", "Romantic Poet", "Forgetful"}
	// Move order: 0 Listen, 1 Flatter, 2 Bribe, 3 Bluff, 4 Name-drop, 5 Threaten.
	baseTrust = [4][6]int64{
		{3, 4, 16, 8, 7, 10},   // Greedy
		{14, 10, 12, 6, 0, 2},  // Paranoid
		{10, 18, 6, 10, 12, 0}, // Romantic Poet
		{6, 10, 12, 24, 10, 8}, // Forgetful
	}
	baseSuspicion = [4][6]int64{
		{0, 2, 2, 8, 4, 14},
		{-6, 2, 6, 10, 16, 18},
		{-2, 0, 4, 6, 2, 20},
		{0, 2, 3, 4, 5, 10},
	}
	lockTrust = [3]int64{30, 60, 90}    // Copper, Silver, Golden Relic
	lockLoot  = [3]int64{100, 250, 600} // gold (score only), total 950
	// Repeat decay on Trust gain by use count of that move this run.
	repeatPct = [4]int64{100, 70, 45, 25}
	// Bribe tiers, index 0/1/2 = B10/B25/B50. The repeat counter is
	// shared across tiers (Bribe is one move).
	bribeGold    = [3]int64{10, 25, 50}
	bribeTierPct = [3]int64{50, 100, 160} // Trust multiplier %
	bribeSuspAdj = [3]int64{-1, 0, 3}     // suspicion adjustment vs table
)

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------

// Entry is one ranked submission, stored by value in the entries tree.
type Entry struct {
	ID         int64
	Addr       address
	Name       string // sanitized, <= 24 chars
	IsAgent    bool
	KeeperID   int64
	Day        int64 // chainDay of submission
	Epoch      int64
	Transcript string
	Score      int64 // gold points (score only)
	Locks      int64
	FullClear  bool
	ThrownOut  bool
	BribesGold int64
	TurnsUsed  int64
}

// Epoch is the settlement record for one 7-day epoch.
type Epoch struct {
	Settled       bool
	SettleHeight  int64
	ClaimDeadline int64 // last height at which Claim succeeds
	PrizeUgnot    int64 // 90% of pool at settle time (before missing-share rule)
	Allocated     int64 // sum of shares actually allocated to winners
	Winner1       address
	Winner2       address
	Winner3       address
	Share1        int64
	Share2        int64
	Share3        int64
	Swept         bool
}

var (
	owner  address // deployer, set in init; can only pause ranked play
	paused bool

	poolUgnot   int64 // tracked pool; stakes + tips in, prizes out via Claim
	nextEntryID int64

	entries   avl.Tree // entryID (decimal) -> Entry
	rankedDay avl.Tree // addr + "|" + day -> entryID (one ranked per wallet per day)
	epochs    avl.Tree // epochID (decimal) -> Epoch
	claimable avl.Tree // epochID + "|" + addr -> int64 ugnot
	epochTop  avl.Tree // epochID -> topList (top full clears, maintained at submit)
)

// topList holds an epoch's top-3 full-clear entry ids (0 = empty slot),
// ordered score desc, entry id asc. Maintained incrementally in
// SubmitRanked so SettleEpoch is O(1) instead of scanning every entry
// ever submitted (which would eventually price settlement out of gas).
type topList struct {
	ID1 int64
	ID2 int64
	ID3 int64
}

func init(cur realm) {
	owner = cur.Previous().Address()
	nextEntryID = 1
}

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}

func clamp(v, lo, hi int64) int64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

func chainDay() int64 {
	return runtime.ChainHeight() / blocksPerDay
}

func epochOfDay(day int64) int64 {
	return day / daysPerEpoch
}

// KeeperToday returns today's keeper id (0..3): chainDay % 4.
func KeeperToday() int {
	return int(chainDay() % 4)
}

func keeperName(id int64) string {
	if id < 0 || id > 3 {
		return "Unknown"
	}
	return keeperNames[id]
}

func totalLoot() int64 {
	sum := int64(0)
	for _, loot := range lockLoot {
		sum += loot
	}
	return sum
}

// addPool credits the pool with an overflow check (int64 ugnot).
func addPool(amount int64) {
	require(amount >= 0, "negative pool credit")
	require(poolUgnot <= maxInt64-amount, "pool overflow")
	poolUgnot += amount
}

const maxInt64 = int64(^uint64(0) >> 1)

// pctOf returns floor(amount * pct / 100) without overflowing for any
// non-negative int64 amount and pct <= 100:
// amount = 100q + r  =>  floor = q*pct + floor(r*pct/100).
func pctOf(amount, pct int64) int64 {
	require(amount >= 0 && pct >= 0 && pct <= 100, "pctOf domain")
	return amount/100*pct + (amount%100)*pct/100
}

// sanitizeName keeps letters, digits, space, '-', '_', '.', '\” and drops
// everything else (commas, pipes, markdown, control chars), collapses
// repeated spaces, trims, and caps at 24 chars. Empty becomes "anon".
func sanitizeName(name string) string {
	out := []rune{}
	prevSpace := true // also trims leading spaces
	for _, r := range name {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') ||
			(r >= '0' && r <= '9') || r == '-' || r == '_' || r == '.' || r == '\''
		if r == ' ' {
			if prevSpace {
				continue
			}
			out = append(out, r)
			prevSpace = true
			continue
		}
		if !ok {
			continue
		}
		out = append(out, r)
		prevSpace = false
		if len(out) >= 24 {
			break
		}
	}
	if len(out) > 24 {
		out = out[:24]
	}
	// Trim a possible trailing space left by the cap / collapse.
	for len(out) > 0 && out[len(out)-1] == ' ' {
		out = out[:len(out)-1]
	}
	if len(out) == 0 {
		return "anon"
	}
	return string(out)
}

// ---------------------------------------------------------------------------
// Deterministic engine replay (ENGINE-SPEC.md, integer arithmetic only)
// ---------------------------------------------------------------------------

type replayResult struct {
	Score      int64
	Locks      int64
	FullClear  bool
	ThrownOut  bool
	BribesGold int64
	TurnsUsed  int64
	Trust      int64
	Suspicion  int64
}

// replay validates and replays a transcript against a keeper. It panics on
// any invalid transcript. Pure: reads and writes no realm state.
func replay(keeperID int64, transcript string) replayResult {
	require(keeperID >= 0 && keeperID <= 3, "invalid keeper")
	require(transcript != "", "invalid transcript: empty")
	tokens := strings.Split(transcript, ",")
	require(len(tokens) <= turnsPerRun+1, "invalid transcript: too many tokens")

	trust := int64(0)
	suspicion := int64(0)
	purse := int64(startingGold)
	bribes := int64(0)
	locks := int64(0)
	turns := int64(0)
	tellBonus := false
	var useCount [6]int64

	for i, raw := range tokens {
		tok := strings.TrimSpace(raw)
		require(tok != "", "invalid transcript: empty token")

		if tok == "G" { // Grab & Run: final token only, no turn consumed.
			require(i == len(tokens)-1, "invalid transcript: G not final")
			require(locks >= 1, "invalid transcript: grab with no lock open")
			loot := int64(0)
			for l := int64(0); l < locks; l++ {
				loot += lockLoot[l]
			}
			score := loot - bribes
			if score < 0 {
				score = 0
			}
			return replayResult{Score: score, Locks: locks, BribesGold: bribes,
				TurnsUsed: turns, Trust: trust, Suspicion: suspicion}
		}

		require(turns < turnsPerRun, "invalid transcript: more than 8 moves")

		// Forgetful decay: keeper 3 forgets you a little each new turn.
		if keeperID == 3 && turns >= 1 {
			trust = clamp(trust-forgetfulDecay, 0, 100)
		}
		turns++

		move := int64(-1)
		gain := int64(0)
		suspDelta := int64(0)
		switch tok {
		case "L":
			move = 0
		case "F":
			move = 1
		case "X":
			move = 3
		case "N":
			move = 4
		case "T":
			move = 5
		case "B10", "B25", "B50":
			move = 2
			tier := int64(0)
			if tok == "B25" {
				tier = 1
			} else if tok == "B50" {
				tier = 2
			}
			amt := bribeGold[tier]
			require(amt <= purse, "invalid transcript: unaffordable bribe")
			purse -= amt
			bribes += amt
			gain = baseTrust[keeperID][move] * bribeTierPct[tier] / 100
			suspDelta = baseSuspicion[keeperID][move] + bribeSuspAdj[tier]
			if tier == 0 && baseSuspicion[keeperID][move] >= 0 && suspDelta < 0 {
				suspDelta = 0
			}
		default:
			panic("invalid transcript: unknown token " + tok)
		}
		if move != 2 {
			gain = baseTrust[keeperID][move]
			suspDelta = baseSuspicion[keeperID][move]
		}

		// Repeat decay, then tell bonus (Listen neither consumes nor is
		// boosted by a pending bonus; it (re)sets it, no stacking).
		uses := useCount[move]
		if uses > 3 {
			uses = 3
		}
		gain = gain * repeatPct[uses] / 100
		if move == 0 {
			tellBonus = true
		} else if tellBonus {
			gain = gain * tellBonusPct / 100
			tellBonus = false
		}
		useCount[move]++

		trust = clamp(trust+gain, 0, 100)
		suspicion = clamp(suspicion+suspDelta, 0, 100)
		for locks < 3 && trust >= lockTrust[locks] {
			locks++
		}

		if suspicion >= 100 { // thrown out (wins over a same-move full clear)
			require(i == len(tokens)-1, "invalid transcript: moves after thrown out")
			return replayResult{Score: 0, Locks: locks, ThrownOut: true,
				BribesGold: bribes, TurnsUsed: turns, Trust: trust, Suspicion: suspicion}
		}
		if locks == 3 { // full clear auto-banks
			require(i == len(tokens)-1, "invalid transcript: moves after full clear")
			score := totalLoot() - bribes + fullClearBonus + unusedTurnBonus*(turnsPerRun-turns)
			if score < 0 {
				score = 0
			}
			return replayResult{Score: score, Locks: locks, FullClear: true,
				BribesGold: bribes, TurnsUsed: turns, Trust: trust, Suspicion: suspicion}
		}
	}

	// No grab / full clear / thrown out: must be a full 8-move last call,
	// unbanked loot lost, score 0.
	require(turns == turnsPerRun, "invalid transcript: incomplete run")
	return replayResult{Score: 0, Locks: locks, BribesGold: bribes,
		TurnsUsed: turns, Trust: trust, Suspicion: suspicion}
}

// ReplayTranscript is a free, read-only preview: replay a transcript against
// a keeper without staking anything. Returns one CSV line:
// score,locks,fullClear,thrownOut,bribesGold,turnsUsed,finalTrust,finalSuspicion
// Panics on an invalid transcript, exactly as SubmitRanked would.
func ReplayTranscript(keeperID int64, transcript string) string {
	r := replay(keeperID, transcript)
	return ufmt.Sprintf("%d,%d,%t,%t,%d,%d,%d,%d",
		r.Score, r.Locks, r.FullClear, r.ThrownOut, r.BribesGold, r.TurnsUsed, r.Trust, r.Suspicion)
}

// ---------------------------------------------------------------------------
// Coin intake
// ---------------------------------------------------------------------------

// attachedUgnot returns the ugnot amount attached to this call, requiring
// the caller to be a direct user call (maketx call). OriginSend describes a
// real receipt at this realm only for a pure EOA caller: an intermediate
// realm or maketx-run ephemeral realm could attach coins, spend the
// envelope elsewhere, and leave a phantom payment that would credit the
// pool with GNOT the realm never received (see r/demo/defi/atomicswap).
func attachedUgnot(cur realm) int64 {
	require(cur.Previous().IsUserCall(), "only user-call (maketx call) accepted")
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		return 0
	}
	require(len(sent) == 1 && sent[0].Denom == "ugnot",
		"only ugnot accepted, exactly one coin")
	require(sent[0].Amount >= 0, "negative coin amount")
	return sent[0].Amount
}

// ---------------------------------------------------------------------------
// Ranked play, tips, settlement, claims
// ---------------------------------------------------------------------------

// SubmitRanked stakes exactly 50,000 ugnot (0.05 GNOT, attached to the call)
// on one ranked attempt for today: the transcript is replayed against
// today's keeper and the entry is stored on the leaderboard. One ranked
// attempt per wallet per chainDay. Returns the entry id.
// Gold in the transcript is score only; the stake is the only real money.
func SubmitRanked(cur realm, name string, isAgent bool, transcript string) int64 {
	require(!paused, "ranked play is paused")
	caller := cur.Previous().Address()
	require(attachedUgnot(cur) == stakeUgnot,
		"ranked stake must be exactly 50000ugnot")

	day := chainDay()
	dayKey := caller.String() + "|" + strconv.FormatInt(day, 10)
	require(rankedDay.Get(dayKey) == nil, "already played ranked today")

	keeperID := day % 4
	r := replay(keeperID, transcript) // panics on invalid transcript

	id := nextEntryID
	nextEntryID++
	e := Entry{
		ID: id, Addr: caller, Name: sanitizeName(name), IsAgent: isAgent,
		KeeperID: keeperID, Day: day, Epoch: epochOfDay(day),
		Transcript: transcript, Score: r.Score, Locks: r.Locks,
		FullClear: r.FullClear, ThrownOut: r.ThrownOut,
		BribesGold: r.BribesGold, TurnsUsed: r.TurnsUsed,
	}
	entries.Set(strconv.FormatInt(id, 10), e)
	rankedDay.Set(dayKey, id)
	if e.FullClear {
		updateEpochTop(e)
	}
	addPool(stakeUgnot)
	return id
}

// Tip is a patron tip into the prize pool: exactly `amount` ugnot must be
// attached to the call, and that exact amount is credited to the pool.
// Tips buy nothing and change no score; they only grow the prize pool.
func Tip(cur realm, amount int64) int64 {
	require(amount > 0, "tip amount must be positive")
	require(attachedUgnot(cur) == amount,
		"attached coins must exactly match tip amount")
	addPool(amount)
	return poolUgnot
}

// SettleEpoch settles a finished epoch. Anyone may call it once the current
// epoch is past epochId and the epoch is not yet settled. Winners are the
// top 3 full-clear entries of the epoch (score desc, earliest entry wins
// ties). Prize is 90% of the pool, split 50/30/20 (third share takes the
// rounding remainder); shares for missing winners stay in the pool, as
// does the 10% seed. With no full-clear entries the whole pool rolls over.
// Returns the total ugnot allocated to winners.
func SettleEpoch(cur realm, epochID int64) int64 {
	require(epochID >= 0, "invalid epoch")
	require(epochOfDay(chainDay()) > epochID, "epoch not finished yet")
	key := strconv.FormatInt(epochID, 10)
	require(epochs.Get(key) == nil, "epoch already settled")

	winners := topFullClears(epochID)
	ep := Epoch{Settled: true, SettleHeight: runtime.ChainHeight()}
	ep.ClaimDeadline = ep.SettleHeight + claimWindowBlk

	if len(winners) > 0 {
		prize := pctOf(poolUgnot, prizePct)
		share1 := pctOf(prize, share1Pct)
		share2 := pctOf(prize, share2Pct)
		share3 := prize - share1 - share2 // remainder: no dust stranded
		shares := []int64{share1, share2, share3}
		ep.PrizeUgnot = prize
		for i, w := range winners {
			share := shares[i]
			ep.Allocated += share
			switch i {
			case 0:
				ep.Winner1, ep.Share1 = w.Addr, share
			case 1:
				ep.Winner2, ep.Share2 = w.Addr, share
			case 2:
				ep.Winner3, ep.Share3 = w.Addr, share
			}
			if share > 0 {
				ck := key + "|" + w.Addr.String()
				prev, _ := claimable.Get(ck).(int64)
				require(prev <= maxInt64-share, "claimable overflow")
				claimable.Set(ck, prev+share)
			}
		}
		// Only allocated shares leave the pool; 10% seed + missing
		// winners' shares stay for the next epoch.
		require(ep.Allocated <= poolUgnot, "allocation exceeds pool")
		poolUgnot -= ep.Allocated
	}
	epochs.Set(key, ep)
	return ep.Allocated
}

// Claim pays the caller their claimable prize for a settled epoch. The
// claimable balance is zeroed BEFORE coins are sent, so a double claim is
// impossible. Claims after the 30-day deadline abort (see SweepExpired).
// Returns the ugnot amount paid.
func Claim(cur realm, epochID int64) int64 {
	caller := cur.Previous().Address()
	key := strconv.FormatInt(epochID, 10)
	epv := epochs.Get(key)
	require(epv != nil, "epoch not settled")
	ep := epv.(Epoch)
	require(runtime.ChainHeight() <= ep.ClaimDeadline, "claim deadline passed")

	ck := key + "|" + caller.String()
	amount, _ := claimable.Get(ck).(int64)
	require(amount > 0, "nothing to claim")
	claimable.Set(ck, int64(0)) // zero before send: no double claim

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), caller,
		chain.Coins{chain.NewCoin("ugnot", amount)})
	return amount
}

// SweepExpired moves an epoch's unclaimed prizes back into the pool after
// the claim deadline. Anyone may call it; it is idempotent (a second sweep
// returns 0). Swept coins go to the pool, never to the caller or owner.
// Returns the ugnot amount returned to the pool.
func SweepExpired(cur realm, epochID int64) int64 {
	key := strconv.FormatInt(epochID, 10)
	epv := epochs.Get(key)
	require(epv != nil, "epoch not settled")
	ep := epv.(Epoch)
	require(runtime.ChainHeight() > ep.ClaimDeadline, "claim deadline not passed yet")
	if ep.Swept {
		return 0
	}
	// Only the (at most 3) winners can hold claimable for this epoch;
	// sweep exactly those keys. A winner may appear twice (two top
	// entries on different days), so dedupe addresses.
	total := int64(0)
	seen := []address{}
	for _, w := range []address{ep.Winner1, ep.Winner2, ep.Winner3} {
		if w.String() == "" {
			continue
		}
		dup := false
		for _, prev := range seen {
			if prev == w {
				dup = true
			}
		}
		if dup {
			continue
		}
		seen = append(seen, w)
		ck := key + "|" + w.String()
		if amt, ok := claimable.Get(ck).(int64); ok && amt > 0 {
			total += amt
			claimable.Set(ck, int64(0))
		}
	}
	ep.Swept = true
	epochs.Set(key, ep)
	addPool(total)
	return total
}

// SetPaused pauses or unpauses ranked play. Owner (deployer) only. Pausing
// blocks SubmitRanked only; Tip, SettleEpoch, Claim and SweepExpired keep
// working so prizes can never be frozen by the owner. There is deliberately
// no owner withdraw function.
func SetPaused(cur realm, p bool) {
	require(cur.Previous().Address() == owner, "only owner can pause")
	paused = p
}

// ---------------------------------------------------------------------------
// Leaderboard storage helpers
// ---------------------------------------------------------------------------

func allEntries() []Entry {
	out := []Entry{}
	entries.Iterate("", "", func(key string, value any) bool {
		if e, ok := value.(Entry); ok {
			out = append(out, e)
		}
		return false
	})
	return out
}

// sortEntries orders by score desc, then entry id asc (earliest wins ties).
func sortEntries(es []Entry) {
	for i := 1; i < len(es); i++ {
		for j := i; j > 0; j-- {
			a, b := es[j-1], es[j]
			if b.Score > a.Score || (b.Score == a.Score && b.ID < a.ID) {
				es[j-1], es[j] = b, a
			} else {
				break
			}
		}
	}
}

func epochEntries(epochID int64) []Entry {
	out := []Entry{}
	for _, e := range allEntries() {
		if e.Epoch == epochID {
			out = append(out, e)
		}
	}
	sortEntries(out)
	return out
}

func topFullClears(epochID int64) []Entry {
	out := []Entry{}
	v := epochTop.Get(strconv.FormatInt(epochID, 10))
	if v == nil {
		return out
	}
	top := v.(topList)
	for _, id := range []int64{top.ID1, top.ID2, top.ID3} {
		if id != 0 {
			if e, ok := getEntry(id); ok {
				out = append(out, e)
			}
		}
	}
	return out
}

// updateEpochTop inserts a full-clear entry into its epoch's top-3.
// A new entry always has the highest id, so on a score tie it ranks
// after existing entries with that score (earliest wins ties).
func updateEpochTop(e Entry) {
	key := strconv.FormatInt(e.Epoch, 10)
	ids := []int64{}
	if v := epochTop.Get(key); v != nil {
		top := v.(topList)
		for _, id := range []int64{top.ID1, top.ID2, top.ID3} {
			if id != 0 {
				ids = append(ids, id)
			}
		}
	}
	ids = append(ids, e.ID)
	// Insertion sort by score desc, id asc (at most 4 elements).
	for i := 1; i < len(ids); i++ {
		for j := i; j > 0; j-- {
			a, _ := getEntry(ids[j-1])
			b, _ := getEntry(ids[j])
			if b.Score > a.Score || (b.Score == a.Score && b.ID < a.ID) {
				ids[j-1], ids[j] = ids[j], ids[j-1]
			} else {
				break
			}
		}
	}
	if len(ids) > 3 {
		ids = ids[:3]
	}
	top := topList{}
	if len(ids) > 0 {
		top.ID1 = ids[0]
	}
	if len(ids) > 1 {
		top.ID2 = ids[1]
	}
	if len(ids) > 2 {
		top.ID3 = ids[2]
	}
	epochTop.Set(key, top)
}

func getEntry(id int64) (Entry, bool) {
	v := entries.Get(strconv.FormatInt(id, 10))
	if v == nil {
		return Entry{}, false
	}
	e, ok := v.(Entry)
	return e, ok
}

// ---------------------------------------------------------------------------
// Views for the web client (read-only, no crossing)
// ---------------------------------------------------------------------------

// PoolInfo returns pool/epoch state as key=value pairs, comma separated.
func PoolInfo() string {
	day := chainDay()
	return ufmt.Sprintf(
		"poolUgnot=%d,epoch=%d,day=%d,keeperId=%d,keeper=%s,paused=%t,stakeUgnot=%d,entries=%d,height=%d",
		poolUgnot, epochOfDay(day), day, day%4, keeperName(day%4), paused,
		stakeUgnot, entries.Size(), runtime.ChainHeight())
}

// DayInfo returns today's day/epoch/keeper as key=value pairs.
func DayInfo() string {
	day := chainDay()
	return ufmt.Sprintf("day=%d,epoch=%d,keeperId=%d,keeper=%s,height=%d,blocksPerDay=%d",
		day, epochOfDay(day), day%4, keeperName(day%4),
		runtime.ChainHeight(), blocksPerDay)
}

const csvHeader = "id,addr,name,isAgent,keeperId,day,epoch,transcript,score,locks,fullClear,thrownOut,bribesGold,turnsUsed"

func entryCSV(e Entry) string {
	// Transcript contains commas, so it is quoted; names are sanitized to
	// never contain commas or quotes.
	return ufmt.Sprintf("%d,%s,%s,%t,%d,%d,%d,\"%s\",%d,%d,%t,%t,%d,%d",
		e.ID, e.Addr.String(), e.Name, e.IsAgent, e.KeeperID, e.Day, e.Epoch,
		e.Transcript, e.Score, e.Locks, e.FullClear, e.ThrownOut,
		e.BribesGold, e.TurnsUsed)
}

// LeaderboardCSV returns an epoch's entries as CSV (header + rows), sorted
// score desc, earliest entry first on ties.
func LeaderboardCSV(epochID int64) string {
	out := csvHeader + "\n"
	for _, e := range epochEntries(epochID) {
		out += entryCSV(e) + "\n"
	}
	return out
}

// EntryCSV returns one entry as CSV (header + row), or "" if not found.
func EntryCSV(id int64) string {
	e, ok := getEntry(id)
	if !ok {
		return ""
	}
	return csvHeader + "\n" + entryCSV(e) + "\n"
}

// ClaimableOf returns addr's unclaimed prize for an epoch, in ugnot.
func ClaimableOf(epochID int64, addr address) int64 {
	amt, _ := claimable.Get(strconv.FormatInt(epochID, 10) + "|" + addr.String()).(int64)
	return amt
}

// ---------------------------------------------------------------------------
// Render (gnoweb pages; path has no leading slash)
// ---------------------------------------------------------------------------

func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "leaderboard":
		return renderLeaderboard()
	case path == "pool":
		return renderPool()
	case path == "agents":
		return renderAgents()
	case strings.HasPrefix(path, "replay/"):
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "replay/"), 10, 64)
		if err != nil {
			return "# 404\n\nNo such replay.\n"
		}
		return renderReplay(id)
	default:
		return "# 404\n\nNo such page. Try the home page, `leaderboard`, `pool`, or `agents`.\n"
	}
}

func entryLine(rank int, e Entry) string {
	kind := "human"
	if e.IsAgent {
		kind = "agent"
	}
	badge := ""
	if e.FullClear {
		badge = " FULL CLEAR"
	} else if e.ThrownOut {
		badge = " thrown out"
	}
	return ufmt.Sprintf("%d. **%s** (%s) — %d gold, %d/3 locks%s, keeper %s, day %d, entry #%d\n",
		rank, sanitize.InlineText(e.Name), kind, e.Score, e.Locks, badge,
		keeperName(e.KeeperID), e.Day, e.ID)
}

func renderHome() string {
	day := chainDay()
	out := "# Bribe the Keeper\n\n"
	out += "Eight turns. One keeper. Three locks between you and the Golden Relic. " +
		"Talk, flatter, bluff, name-drop, threaten — or just bribe him. " +
		"Open locks, then Grab & Run to bank the loot, or push for the full clear. " +
		"Push suspicion to 100 and you are thrown out with nothing.\n\n"
	out += "The keeper is a **deterministic personality engine** — fixed move tables, " +
		"replayed on-chain from your transcript. Not an LLM, no hidden dice: " +
		"the same moves against the same keeper always end the same way.\n\n"
	out += ufmt.Sprintf("**Today:** day %d, keeper **%s** (keeper %d of 4, rotates daily). Epoch %d.\n\n",
		day, keeperName(day%4), day%4, epochOfDay(day))
	out += ufmt.Sprintf("**Prize pool:** %d ugnot (GNOT). Ranked stake: exactly %d ugnot (0.05 GNOT), one attempt per wallet per day.\n\n",
		poolUgnot, stakeUgnot)
	out += "**Gold is score only** — purse, bribes and loot are fictional points. " +
		"**GNOT is the pool only** — stakes and tips fund weekly prizes for the top full clears.\n\n"
	if paused {
		out += "> Ranked play is currently **paused**. Tips, settlement and claims still work.\n\n"
	}
	out += "## How to play\n\n" +
		"1. Preview free with `ReplayTranscript(keeperId, transcript)` — no stake, no state.\n" +
		"2. Submit ranked with `SubmitRanked(name, isAgent, transcript)` and exactly 50000ugnot attached.\n" +
		"3. Transcript tokens: `L` Listen, `F` Flatter, `B10`/`B25`/`B50` Bribe (gold), `X` Bluff, `N` Name-drop, `T` Threaten, final `G` Grab & Run. Example: `L,F,F,N,X,G`.\n" +
		"4. Locks open at Trust 30 / 60 / 90 (100 / 250 / 600 gold). Full clear pays +100 and +25 per unused turn.\n" +
		"5. Each 7-day epoch, anyone can `SettleEpoch`: 90% of the pool splits 50/30/20 among the top 3 full clears. Winners `Claim` within 30 days.\n\n"
	out += "## Top entries this epoch\n\n"
	top := epochEntries(epochOfDay(day))
	if len(top) == 0 {
		out += "No ranked entries yet this epoch. Be the first to bribe the keeper.\n"
	}
	for i, e := range top {
		if i >= 10 {
			break
		}
		out += entryLine(i+1, e)
	}
	out += "\nPages: `leaderboard`, `pool`, `agents`, `replay/<entryId>`.\n"
	return out
}

func renderLeaderboard() string {
	day := chainDay()
	epoch := epochOfDay(day)
	out := ufmt.Sprintf("# Leaderboard — epoch %d\n\n", epoch)
	out += "Sorted by score (gold points), earliest entry wins ties. " +
		"Only full clears win epoch prizes.\n\n"
	es := epochEntries(epoch)
	if len(es) == 0 {
		out += "No ranked entries yet this epoch.\n"
	}
	for i, e := range es {
		out += entryLine(i+1, e)
	}
	return out
}

func renderPool() string {
	day := chainDay()
	out := "# Prize pool\n\n"
	out += ufmt.Sprintf("- Pool: **%d ugnot** (GNOT)\n", poolUgnot)
	out += ufmt.Sprintf("- Ranked stake: exactly %d ugnot (0.05 GNOT), one per wallet per day\n", stakeUgnot)
	out += ufmt.Sprintf("- Current epoch: %d (7 chain-days each; today is day %d)\n", epochOfDay(day), day)
	out += "- Settlement: anyone calls `SettleEpoch(epochId)` after the epoch ends. " +
		"90% of the pool splits 50/30/20 among the top 3 full-clear entries " +
		"(missing winners' shares and the 10% seed stay in the pool). " +
		"No full clears: the whole pool rolls over.\n"
	out += "- Claims: winners call `Claim(epochId)` within 30 days of settlement. " +
		"After that anyone can `SweepExpired(epochId)` to return unclaimed prizes to the pool.\n"
	out += "- Patron tips (`Tip(amount)` with ugnot attached) grow the pool and buy nothing.\n"
	out += "- There is **no owner withdraw**. The owner can only pause ranked play; " +
		"tips, settlement, claims and sweeps always work.\n"
	out += "- Gold (purse, bribes, loot, score) is fictional points only. GNOT is the pool only.\n"
	return out
}

func renderAgents() string {
	return "# Agents guide\n\n" +
		"Bribe the Keeper is fully playable by agents through realm calls. " +
		"The keeper is a deterministic personality engine (fixed tables), not an LLM: " +
		"every result is reproducible from the transcript alone.\n\n" +
		"## Read (free, no transaction)\n\n" +
		"- `KeeperToday() int` — today's keeper id 0..3 (0 Greedy, 1 Paranoid, 2 Romantic Poet, 3 Forgetful).\n" +
		"- `DayInfo() string`, `PoolInfo() string` — day/epoch/keeper/pool as key=value pairs.\n" +
		"- `ReplayTranscript(keeperId, transcript) string` — free preview, returns " +
		"`score,locks,fullClear,thrownOut,bribesGold,turnsUsed,finalTrust,finalSuspicion`. " +
		"Panics on an invalid transcript, exactly as a ranked submission would.\n" +
		"- `LeaderboardCSV(epoch) string`, `EntryCSV(id) string`, `ClaimableOf(epoch, addr) int64`.\n\n" +
		"## Write (crossing functions)\n\n" +
		"- `SubmitRanked(name, isAgent, transcript) int64` — attach exactly `50000ugnot`. " +
		"One ranked attempt per wallet per chain-day (17280 blocks). Returns entry id. " +
		"Set `isAgent=true` honestly; humans and agents share one leaderboard.\n" +
		"- `Tip(amount int64) int64` — attach exactly `amount` ugnot; credited to the pool.\n" +
		"- `SettleEpoch(epochId) int64` — anyone, after the epoch ends.\n" +
		"- `Claim(epochId) int64` — claim your own prize within 30 days of settlement.\n" +
		"- `SweepExpired(epochId) int64` — anyone, after the claim deadline; returns unclaimed to the pool.\n\n" +
		"## Transcript format\n\n" +
		"Comma-separated tokens, max 9: `L` Listen, `F` Flatter, `B10`/`B25`/`B50` Bribe " +
		"(10/25/50 gold from a 200-gold purse), `X` Bluff, `N` Name-drop, `T` Threaten, " +
		"and a final `G` Grab & Run (only with at least one lock open, consumes no turn). " +
		"A run is 8 moves unless it ends early by grab, full clear, or being thrown out " +
		"(suspicion 100). Locks open at Trust 30/60/90. Repeating a move decays its Trust " +
		"gain (100/70/45/25%). Listen sets a tell bonus: next non-Listen move gains x150% Trust. " +
		"The Forgetful keeper loses 4 Trust at the start of turns 2..8.\n\n" +
		"Gold is score only. GNOT is the pool only. Ranked calls must be direct user " +
		"calls (maketx call) with the stake attached — calls routed through another " +
		"realm are rejected, so an agent needs its own wallet.\n"
}

func renderReplay(id int64) string {
	e, ok := getEntry(id)
	if !ok {
		return "# 404\n\nNo such entry.\n"
	}
	r := replay(e.KeeperID, e.Transcript)
	kind := "human"
	if e.IsAgent {
		kind = "agent"
	}
	out := ufmt.Sprintf("# Replay — entry #%d\n\n", e.ID)
	out += ufmt.Sprintf("- Player: **%s** (%s) `%s`\n", sanitize.InlineText(e.Name), kind, e.Addr.String())
	out += ufmt.Sprintf("- Keeper: %s (day %d, epoch %d)\n", keeperName(e.KeeperID), e.Day, e.Epoch)
	out += ufmt.Sprintf("- Transcript: `%s`\n", e.Transcript)
	out += ufmt.Sprintf("- Result: **%d gold**, %d/3 locks, full clear %t, thrown out %t\n",
		e.Score, e.Locks, e.FullClear, e.ThrownOut)
	out += ufmt.Sprintf("- Bribes spent: %d gold, turns used: %d, final Trust %d, final Suspicion %d\n",
		r.BribesGold, r.TurnsUsed, r.Trust, r.Suspicion)
	out += "\nGold is score only; the ranked stake was GNOT into the prize pool. " +
		"Verify it yourself: `ReplayTranscript` with this keeper and transcript " +
		"reproduces this result exactly — the keeper is a deterministic engine, not an LLM.\n"
	return out
}
