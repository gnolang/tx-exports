package beacon

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"sort"
	"strconv"

	pbeacon "gno.land/p/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/beacon"
	"gno.land/p/nt/avl/v0"
)

// BondAmount is the GNOT every participant locks to join a round, in
// ugnot. A no-show forfeits it; it is split evenly among whoever actually
// revealed. This is the real security claim behind the pool: joining and
// then staying silent costs money, revealing honestly earns a share of
// whatever the silent ones forfeited. v1's empty-pool fallback (see
// beacon.gno) still exists for liveness, but a round with real bonded
// participants is the thing that actually makes a result unpredictable.
const BondAmount int64 = 1_000_000

type poolRound struct {
	commits map[string][32]byte // address string -> commit
	reveals map[string][]byte   // address string -> revealed secret
	bonds   map[string]int64    // address string -> bonded ugnot
	closed  bool
}

var pools avl.Tree // key: target block string -> *poolRound

// escrowed tracks how much of the realm's own ugnot balance is spoken for
// by bonds from rounds that have not paid out yet. It exists because
// GetCoin on an OriginSend banker — on real Onyx, not only in
// gnovm/tests/stdlibs's local mock — returns the realm's whole historical
// ugnot balance, not this message's own envelope (X_bankerGetCoin in
// gnovm/stdlibs/chain/banker/banker.go ignores the BankerType argument
// entirely and calls the generic Banker.GetCoin). A second real joiner's
// GetCoin therefore includes the first joiner's still-held bond, and
// without this line double-counts it as their own. Found by running a
// real two-wallet round on Onyx: pool_test.gno's only end-to-end
// JoinRound coverage is single-participant (see that file's own comment
// on why), so it never exercised a second real joiner against this exact
// call. balance - escrowed is each call's true per-message delta.
var escrowed int64

// JoinRound commits a secret for a future round and bonds real GNOT
// behind it. Attach at least BondAmount ugnot via -send when calling this
// through gnokey. The bond comes back (with interest, if anyone else
// no-shows) when CloseRound runs — unless you never call RevealRound, in
// which case it is forfeited to whoever did.
func JoinRound(cur realm, targetBlock int64, commit [32]byte) {
	if !cur.IsCurrent() {
		panic("clarion/beacon: spoofed realm")
	}
	caller := cur.Previous().Address().String()

	// The banker package itself refuses to construct an OriginSend
	// banker unless the caller is a direct user call (see chain/banker's
	// own NewBanker guard), so this can't be spoofed by an intermediate
	// realm forwarding a smaller amount than it claims. But GetCoin's
	// result is the realm's running balance, not this message's
	// envelope alone — see escrowed's comment — so the actual send is
	// the balance net of whatever earlier rounds already escrowed.
	ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	balance := ob.GetCoin(cur.Address(), "ugnot")
	sent := balance - escrowed
	if sent < BondAmount {
		panic("clarion/beacon: bond too small, attach at least " +
			strconv.FormatInt(BondAmount, 10) + "ugnot")
	}

	// A self-send of exactly this message's own delta — not the whole
	// balance GetCoin reported — done only so the chain's stranded-funds
	// guard sees this envelope as read. GetCoin alone does not satisfy
	// it, and sending more than this message actually contributed would
	// panic against the OriginSend limit (it did, the first time this
	// was tried against a real second joiner). Only an OriginSend
	// SendCoins call marks it observed (see
	// gno.land/pkg/sdk/vm/keeper.go's OriginSendObserved check, and
	// chain/banker's X_bankerSendCoins, the only path that calls
	// ctx.MarkOriginSendObserved()). Found live on Onyx, not in local
	// tests: TestBanker's mock never enforces this, so
	// TestJoinRoundRejectsSmallBond and
	// TestJoinRevealCloseRoundSingleParticipant both passed locally while
	// every real on-chain JoinRound call with -send attached failed with
	// UnobservedSendError until this line was added.
	ob.SendCoins(cur.Address(), cur.Address(), chain.Coins{chain.NewCoin("ugnot", sent)})
	escrowed += sent

	round := roundFor(targetBlock)
	if round.closed {
		panic("clarion/beacon: round already closed")
	}
	round.commits[caller] = commit
	round.bonds[caller] = sent
}

// RevealRound opens a secret committed earlier via JoinRound. Only a secret
// whose commit matches is folded into the round's entropy; a mismatched or
// missing reveal is simply excluded, never trusted.
func RevealRound(cur realm, targetBlock int64, secret, salt []byte) {
	if !cur.IsCurrent() {
		panic("clarion/beacon: spoofed realm")
	}
	caller := cur.Previous().Address().String()
	round := roundFor(targetBlock)

	commit, ok := round.commits[caller]
	if !ok {
		panic("clarion/beacon: no commit for this round")
	}
	if !pbeacon.VerifyCommit(commit, secret, salt) {
		panic("clarion/beacon: secret does not match commit")
	}
	round.reveals[caller] = secret
}

// CloseRound settles a round once its target block has passed: every
// honest revealer gets their own bond back plus an equal share of
// whatever the no-shows forfeited. Callable by anyone, any number of
// times — a call after the round is already closed is a no-op, never a
// second payout. If nobody revealed, forfeited bonds simply stay with the
// realm rather than vanishing or erroring.
func CloseRound(cur realm, targetBlock int64) {
	if !cur.IsCurrent() {
		panic("clarion/beacon: spoofed realm")
	}
	round := roundFor(targetBlock)
	if round.closed {
		return
	}
	if runtime.ChainHeight() < targetBlock {
		panic("clarion/beacon: round is not over yet")
	}
	round.closed = true

	var revealers []string
	var slashed int64
	for addr := range round.commits {
		if _, revealed := round.reveals[addr]; revealed {
			revealers = append(revealers, addr)
		} else {
			slashed += round.bonds[addr]
		}
	}
	if len(revealers) == 0 {
		return
	}

	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	share := slashed / int64(len(revealers))
	for _, addr := range revealers {
		payout := round.bonds[addr] + share
		rb.SendCoins(cur.Address(), address(addr), chain.Coins{chain.NewCoin("ugnot", payout)})
	}
	// Reached only when at least one revealer got paid (see the early
	// return above for the nobody-revealed case, where every bond stays
	// escrowed on purpose — the realm keeps it, but it is still this
	// round's money, not a future joiner's). Here the round's whole
	// bonded total leaves "open" status one way or another — paid out to
	// a revealer, or left behind only as an integer-division remainder —
	// so escrowed must drop by the round's full bonded total, not just
	// what was actually paid out, or the next JoinRound's delta
	// calculation (see escrowed's comment) would wrongly attribute that
	// remainder to the next joiner.
	var roundTotal int64
	for _, b := range round.bonds {
		roundTotal += b
	}
	escrowed -= roundTotal
}

// addrSlice implements sort.Interface over plain address strings — Gno's
// sort package ships no sort.Strings (see go-gno-compatibility), the same
// reason feed.go builds int64Slice.
type addrSlice []string

func (s addrSlice) Len() int           { return len(s) }
func (s addrSlice) Less(i, j int) bool { return s[i] < s[j] }
func (s addrSlice) Swap(i, j int)      { s[i], s[j] = s[j], s[i] }

// sortedRevealAddrs returns round's revealed addresses sorted ascending.
// This is the ONE place that fixes the fold order both poolEntropyFor and
// GetReveals use — before v4, poolEntropyFor iterated the Go/Gno map
// round.reveals directly, which is an implicit ordering nothing in this
// codebase (or Gno's own docs, in the time available to check) actually
// guarantees. It happened to work because this scaffold's only real
// multi-participant test and on-chain round ever had at most one revealer
// at a time — never two reveals in the same round, so there was never an
// order to get wrong. A general-purpose verifier that recomputes this fold
// in a browser needs an explicit, documented order to match, not whatever
// a map iterator happens to produce; sorting by address is simple, stable,
// and exactly as recomputable client-side as everything else here.
func sortedRevealAddrs(round *poolRound) []string {
	var addrs []string
	for addr := range round.reveals {
		addrs = append(addrs, addr)
	}
	sort.Sort(addrSlice(addrs))
	return addrs
}

// poolEntropyFor folds every valid reveal for targetBlock together, in
// sortedRevealAddrs' order (see its comment). With zero participants it
// returns a fixed label, so Fulfill still works end to end on a fresh
// deployment.
func poolEntropyFor(targetBlock int64) []byte {
	v := pools.Get(poolKey(targetBlock))
	if v == nil {
		return []byte("clarion-v1-empty-pool")
	}
	round := v.(*poolRound)
	if len(round.reveals) == 0 {
		return []byte("clarion-v1-empty-pool")
	}

	var sources [][]byte
	for _, addr := range sortedRevealAddrs(round) {
		sources = append(sources, round.reveals[addr])
	}
	combined := pbeacon.Combine(sources...)
	return combined[:]
}

func roundFor(targetBlock int64) *poolRound {
	k := poolKey(targetBlock)
	v := pools.Get(k)
	if v != nil {
		return v.(*poolRound)
	}
	round := &poolRound{
		commits: make(map[string][32]byte),
		reveals: make(map[string][]byte),
		bonds:   make(map[string]int64),
	}
	pools.Set(k, round)
	return round
}

func poolKey(targetBlock int64) string {
	return "round-" + strconv.FormatInt(targetBlock, 10)
}

// PoolStatus is a free, public read: how many wallets have bonded into a
// round, how many have actually revealed, how much is bonded in total,
// and whether it's been settled. Returns ok=false for a round nobody has
// joined yet.
func PoolStatus(targetBlock int64) (joined int, revealed int, totalBonded int64, closed bool, ok bool) {
	v := pools.Get(poolKey(targetBlock))
	if v == nil {
		return 0, 0, 0, false, false
	}
	round := v.(*poolRound)
	for _, b := range round.bonds {
		totalBonded += b
	}
	return len(round.commits), len(round.reveals), totalBonded, round.closed, true
}

// GetReveals is a free, public read exposing exactly which wallets
// revealed what for a round, as one plain string — "addr=hexsecret" pairs,
// comma-separated, in the same address-sorted order poolEntropyFor folds
// them in (see sortedRevealAddrs) — the same deliberately-not-a-slice-
// return reasoning as beacon.gno's GetRequest (see its comment): a
// []string/[][]byte return renders through vm/qeval in an encoding this
// scaffold never confirmed, so this builds a format it controls instead.
// Anyone can split on "," then "=", hex-decode each secret, and run
// p/clarion/beacon's own Combine(secrets...) themselves to check it
// against poolEntropyFor's contribution to the beacon's published result.
// ok=false means nobody has joined this round at all; ok=true with an
// empty record means people joined but nobody has revealed yet.
func GetReveals(targetBlock int64) (record string, ok bool) {
	v := pools.Get(poolKey(targetBlock))
	if v == nil {
		return "", false
	}
	round := v.(*poolRound)
	addrs := sortedRevealAddrs(round)
	for i, addr := range addrs {
		if i > 0 {
			record += ","
		}
		record += addr + "=" + toHex(round.reveals[addr])
	}
	return record, true
}
