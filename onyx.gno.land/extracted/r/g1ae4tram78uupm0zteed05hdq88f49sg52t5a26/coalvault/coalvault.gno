// Package coalvault is the PRODUCTION Coalmine v4 vault: "My key is public. My coins are not."
//
// It holds ugnot and delegates every rule to gno.land/p/.../vaultcore4. Who is
// SEALED (a quantum recovery seal, final or not) is decided by the coalseal
// realm. Coins leave only through:
//   - Settle: a normal-key Request that waited W blocks, on an account with no
//     seal at all, while the vault is not tripped;
//   - Spend: a one-time dual-tree Lamport signature, checked by
//     coalseal.Authorize, for a FINAL seal. Anyone may submit it: the signature
//     is the authority.
//
// A normal-key Request on a sealed account (even provisionally sealed), or on a
// tripped vault, does NOT abort: it succeeds, moves nothing, and is written to
// the Hall of Thieves. The trip height is read from gno.land/r/.../coalcanary3
// (the S1 NUMS challenge key).
//
// After every state change the realm asserts that its bank balance covers
// everything it owes (free balances + pending outflows); otherwise the
// transaction aborts.
package coalvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/sealcore"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/vaultcore4"
	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalcanary3"
	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"
)

const (
	realmPath  = "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalvault"
	sealPath   = "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"
	maxPending = 8
)

var core *vaultcore4.Vault // never exported, never returned

func init() {
	v, err := vaultcore4.New(vaultcore4.Config{Label: chainLabel(), W: sealcore.ChainParams(runtime.ChainID()).W, MaxPending: maxPending})
	if err != nil {
		panic(err.Error())
	}
	core = v
}

// ---------------------------------------------------------------- helpers

// chainLabel names the vault by the chain it runs on, never with a fixed word.
func chainLabel() string {
	id := runtime.ChainID()
	switch {
	case id == "onyx-1":
		return "TESTNET " + id
	case sealcore.IsTestnet(id):
		return "LOCAL " + id
	}
	return "MAINNET " + id
}

// noCoins aborts a call that takes no coins when coins are attached: they would be owned by nobody.
func noCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) != 0 { // rule C: a realm that calls in may forward coins
		panic("this call takes no coins: send none")
	}
}

func height() int64 { return runtime.ChainHeight() }

func isSession() bool {
	_, _, _, s := runtime.GetSessionInfo()
	return s
}

// syncTrip copies the canary's trip height (one-way).
func syncTrip() {
	if h := coalcanary3.TripHeight(); h > 0 {
		core.Trip(h)
	}
}

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func bank() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(realmPath), "ugnot")
}

func assertBacked() {
	if b, owed := bank(), core.Totals().Liabilities; b < owed {
		panic("invariant violated: bank " + strconv.FormatInt(b, 10) + " < owed " + strconv.FormatInt(owed, 10))
	}
}

func received(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("deposits must be a direct user call (maketx call -send ...ugnot)")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("send a positive amount of ugnot only")
	}
	return sent[0].Amount
}

func pay(cur realm, p vaultcore4.Payout) {
	if !p.Pay || p.Amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), p.To, chain.Coins{chain.Coin{Denom: "ugnot", Amount: p.Amount}})
}

func i(n int64) string { return strconv.FormatInt(n, 10) }

// ---------------------------------------------------------------- writes

// Deposit credits the attached ugnot to the caller. Master key only.
func Deposit(cur realm) {
	if isSession() {
		panic("session keys may not deposit")
	}
	amt := received(cur)
	syncTrip()
	who := cur.Previous().Address()
	check(core.Deposit(who, amt, height()))
	chain.Emit("Deposit", "to", string(who), "amount", i(amt))
	assertBacked()
}

// DepositTo credits the attached ugnot to another account (a gift; it gives the
// sender no right over it). Master key only.
func DepositTo(cur realm, to address) {
	if isSession() {
		panic("session keys may not deposit")
	}
	amt := received(cur)
	syncTrip()
	check(core.Deposit(to, amt, height()))
	chain.Emit("Deposit", "to", string(to), "amount", i(amt), "from", string(cur.Previous().Address()))
	assertBacked()
}

// Request reserves amount of the caller's balance for `to`; Settle can pay it
// from height+W. Returns the outflow id. Session keys abort.
//
// If the caller's account is sealed in coalseal (even provisionally), or the
// vault is tripped, the normal key is refused WITHOUT aborting: nothing moves,
// the Hall of Thieves records (caller, to, amount, height, reason) and the call
// returns 0.
func Request(cur realm, to address, amount int64) int64 {
	noCoins(cur)
	syncTrip()
	caller := cur.Previous().Address()
	if isSession() {
		panic("session keys may not request withdrawals")
	}
	// nothing is logged for a malformed request: it aborts like any other bad call
	if !to.IsValid() {
		panic("invalid destination address")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	reason := ""
	switch {
	case coalseal.IsSealed(caller):
		reason = vaultcore4.ReasonSealed
	case coalseal.IsBound(caller):
		reason = vaultcore4.ReasonProvisional
	case core.Tripped(height()):
		reason = vaultcore4.ReasonTripped
	}
	if reason != "" {
		r := core.RecordRefusal(caller, to, amount, reason, height())
		chain.Emit("RequestRefused", "seq", strconv.FormatUint(r.Seq, 10), "caller", string(caller), "to", string(to), "amount", i(amount), "reason", reason)
		return 0
	}
	id, err := core.Request(caller, false, to, amount, height())
	check(err)
	chain.Emit("Request", "id", strconv.FormatUint(id, 10), "from", string(caller), "to", string(to), "amount", i(amount),
		"settle_height", i(height()+core.Config().W))
	assertBacked()
	return int64(id)
}

// Settle pays a matured request, or voids it at once if the account is sealed
// (even provisionally) or the vault is tripped. Anyone may call. Returns "paid"
// or "void: <reason>".
func Settle(cur realm, id int64) string {
	noCoins(cur)
	if id <= 0 {
		panic("id must be positive")
	}
	syncTrip()
	sealed := false
	if o, ok := core.Outflow(uint64(id)); ok {
		sealed = coalseal.IsBound(o.From)
	}
	p, err := core.Settle(uint64(id), height(), sealed)
	check(err)
	pay(cur, p)
	assertBacked()
	if p.Pay {
		chain.Emit("Settle", "id", i(id), "to", string(p.To), "amount", i(p.Amount))
		return "paid"
	}
	chain.Emit("Void", "id", i(id), "reason", p.Reason)
	return "void: " + p.Reason
}

// Spend pays amount from addr to `to` with a one-time Lamport signature of
// addr's FINAL coalseal seal. The signed payload is "spend:<to>:<amount>"; the
// full message is
// coalseal:authorize:v4:<chain_id>:<coalseal path>:<this realm path>:<addr>:<rootSha>:<rootKec>:<epoch>:<leaf>:<payload>.
// proof is the 33,152-byte dual-tree signature (a base64 transaction argument).
// Anyone may submit it (relayers welcome); the signature is the authority and
// coalseal.Authorize panics unless it is valid, so nothing can be paid without it.
func Spend(cur realm, addr, to address, amount, leaf int64, proof []byte) {
	noCoins(cur)
	if leaf < 0 || leaf >= sealcore.Leaves {
		panic("leaf must be in 0..63")
	}
	syncTrip()
	check(core.CheckSpend(addr, to, amount))
	if !coalseal.IsSealed(addr) {
		panic("this account has no FINAL seal in coalseal: a spend needs one")
	}
	coalseal.Authorize(cross(cur), addr, leaf, vaultcore4.SpendPayload(to, amount), proof)
	p, err := core.Spend(addr, to, amount, int(leaf), height())
	check(err)
	pay(cur, p)
	chain.Emit("Spend", "addr", string(addr), "to", string(to), "amount", i(amount), "leaf", i(leaf))
	assertBacked()
}

// Sync records the canary's trip height now (anyone; also done by every write).
func Sync(cur realm) int64 {
	noCoins(cur)
	syncTrip()
	return core.TripHeight()
}

// ---------------------------------------------------------------- reads

// TripHeight is the recorded trip height, or the canary's if not yet synced (0 = none).
func TripHeight() int64 {
	if h := core.TripHeight(); h > 0 {
		return h
	}
	return coalcanary3.TripHeight()
}

// Tripped reports whether the vault is tripped at the current height.
func Tripped() bool {
	h := TripHeight()
	return h > 0 && height() >= h
}

// BalanceOf returns the free (not pending) balance of addr in ugnot.
func BalanceOf(addr address) int64 { return core.Account(addr).Balance }

func network() string {
	id := runtime.ChainID()
	switch {
	case id == "onyx-1":
		return "TESTNET (" + id + ")"
	case sealcore.IsTestnet(id):
		return "LOCAL/TEST (" + id + ")"
	}
	return "MAINNET (" + id + ")"
}

func sealOf(addr address) vaultcore4.SealInfo {
	kind, bh, fh, final := coalseal.SealInfo(addr)
	if kind == "" {
		return vaultcore4.SealInfo{}
	}
	sha, kec := coalseal.Roots(addr)
	return vaultcore4.SealInfo{
		Bound: true, Final: final, Kind: kind, BindHeight: bh, FinalAt: fh, RootShaHex: sha, RootKecHex: kec,
		LeavesUsed: popcount(coalseal.LeafMask(addr)), Epoch: int(coalseal.Epoch(addr)),
	}
}

func popcount(m uint64) int {
	n := 0
	for m != 0 {
		n += int(m & 1)
		m >>= 1
	}
	return n
}

// Render paths: "" overview, account/<addr>, outflow/<id>, thieves[/page],
// outflows[/page], accounts[/page], "ai" (JSON), "ai/account/<addr>" (JSON).
func Render(path string) string {
	pending := int64(0)
	if core.TripHeight() == 0 {
		pending = coalcanary3.TripHeight()
	}
	k, d2, _ := coalseal.Windows()
	return core.Render(path, vaultcore4.RenderCtx{
		RealmPath:   realmPath,
		SealPath:    sealPath,
		Network:     network(),
		ChainID:     runtime.ChainID(),
		Height:      height(),
		Bank:        bank(),
		TripSource:  "canary S1 at gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalcanary3",
		PendingTrip: pending,
		K:           k,
		D2:          d2,
		SealOf:      sealOf,
	})
}
