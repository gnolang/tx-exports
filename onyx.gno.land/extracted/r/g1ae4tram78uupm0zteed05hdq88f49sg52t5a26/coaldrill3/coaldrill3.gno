// Package coaldrill3 is the DRILL Coalmine vault. Same rules and code as the
// production vault (gno.land/p/.../coalcore3, seals in coalqrc), with two
// differences, both labelled DRILL on every page:
//
//   - it is tripped from its deploy block, so curve-key withdrawals are closed
//     from the start (a Request is refused and logged, never aborted) and the
//     rescue path (coalqrc seal, Lamport spend) can be exercised at any time;
//   - the deployer can Publish throwaway accounts whose PRIVATE KEY is shown on
//     the page. Anyone can try to withdraw with it (Request, Attempt); the key
//     works as a signature, and the coins still do not move.
//
// After every state change the realm asserts that its bank balance covers
// everything it owes; otherwise the transaction aborts.
package coaldrill3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalcore3"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/qrc"
	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalqrc"
)

const (
	realmPath  = "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coaldrill3"
	qrcPath    = "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalqrc"
	label      = "DRILL"
	owner      = address("g1ae4tram78uupm0zteed05hdq88f49sg52t5a26") // deployer; may only Publish
	maxPending = 8
)

var (
	core         *coalcore3.Vault // never exported, never returned
	deployHeight int64
)

func init() {
	v, err := coalcore3.New(coalcore3.Config{Label: label, W: qrc.ChainParams(runtime.ChainID()).W, MaxPending: maxPending})
	if err != nil {
		panic(err.Error())
	}
	core = v
	deployHeight = runtime.ChainHeight()
	if deployHeight < 1 {
		deployHeight = 1
	}
	core.Trip(deployHeight) // DRILL: tripped from the deploy block
}

// ---------------------------------------------------------------- helpers

func height() int64 { return runtime.ChainHeight() }

func isSession() bool {
	_, _, _, s := runtime.GetSessionInfo()
	return s
}

// syncTrip is a no-op in the drill: the trip height is the deploy block.
func syncTrip() {}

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

func pay(cur realm, p coalcore3.Payout) {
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
// from height+W. Returns the outflow id.
//
// If the caller's account is sealed in coalqrc, or the vault is tripped, the
// curve key is refused WITHOUT aborting: nothing moves, the Hall of Thieves
// records (caller, to, amount, height, reason) and the call returns 0.
func Request(cur realm, to address, amount int64) int64 {
	syncTrip()
	caller := cur.Previous().Address()
	if !isSession() {
		reason := ""
		switch {
		case coalqrc.IsSealed(caller):
			reason = coalcore3.ReasonSealed
		case coalqrc.IsBound(caller):
			reason = coalcore3.ReasonSealed + " (seal still provisional)"
		case core.Tripped(height()):
			reason = coalcore3.ReasonTripped
		}
		if reason != "" {
			r := core.RecordRefusal(caller, to, amount, reason, height())
			chain.Emit("RequestRefused", "seq", strconv.FormatUint(r.Seq, 10), "caller", string(caller), "to", string(to), "amount", i(amount), "reason", reason)
			return 0
		}
	}
	id, err := core.Request(caller, isSession(), to, amount, height())
	check(err)
	chain.Emit("Request", "id", strconv.FormatUint(id, 10), "from", string(caller), "to", string(to), "amount", i(amount),
		"settle_height", i(height()+core.Config().W))
	assertBacked()
	return int64(id)
}

// Settle pays a matured request, or voids it if the account is sealed or the
// vault is tripped. Anyone may call. Returns "paid" or "void: <reason>".
func Settle(cur realm, id int64) string {
	if id <= 0 {
		panic("id must be positive")
	}
	syncTrip()
	sealed := false
	if o, ok := core.Outflow(uint64(id)); ok {
		sealed = coalqrc.IsBound(o.From)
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

// SpendLamport pays amount from addr to `to` with a one-time Lamport signature
// of addr's FINAL coalqrc seal. The signed payload is "spend:<to>:<amount>"; the
// full message is coalqrc:authorize:v1:<chain_id>:<coalqrc path>:<this realm path>:<addr>:<leaf>:<payload>.
// Anyone may submit it (relayers welcome); the signature is the authority.
func SpendLamport(cur realm, addr, to address, amount, leaf int64, sigHex, otherHex, pathShaHex, pathKecHex string) {
	if leaf < 0 || leaf >= qrc.Leaves {
		panic("leaf must be in 0..63")
	}
	syncTrip()
	check(core.CheckSpend(addr, to, amount))
	check(coalqrc.Authorize(cross(cur), addr, leaf, coalcore3.SpendPayload(to, amount), sigHex, otherHex, pathShaHex, pathKecHex))
	p, err := core.Spend(addr, to, amount, int(leaf), height())
	check(err)
	pay(cur, p)
	chain.Emit("LamportSpend", "addr", string(addr), "to", string(to), "amount", i(amount), "leaf", i(leaf))
	assertBacked()
}

// Attempt records a withdrawal signed by a published key (r||s hex over
// sha256("coalmine:withdraw:<chain_id>:<addr>:<to>:<amount>:<nonce>")). It
// never moves coins and never panics on bad input. The same valid message is
// counted once. Returns the verdict.
func Attempt(cur realm, addr, to address, amount, nonce int64, sigHex string) string {
	syncTrip()
	r := core.Attempt(cur.Previous().Address(), addr, to, amount, nonce, sigHex, runtime.ChainID(), height())
	if r.Duplicate {
		chain.Emit("AttemptDuplicate", "caller", string(r.Caller), "target", string(addr))
	} else {
		chain.Emit("Attempt", "seq", strconv.FormatUint(r.Seq, 10), "caller", string(r.Caller), "target", string(addr), "verdict", r.Verdict)
	}
	return r.Verdict
}

// Publish (deployer only, master key) adds a DRILL account whose private key
// is shown on the page. pubHex must derive addr. privHex is display data.
// Use a fresh throwaway mnemonic per round; never a key that holds real funds
// on any chain (the same key is also a Cosmos-family key).
func Publish(cur realm, addr address, pubHex, privHex string) {
	if isSession() {
		panic("session keys may not publish")
	}
	if cur.Previous().Address() != owner {
		panic("only the deployer (" + string(owner) + ") may publish drill keys")
	}
	check(core.Publish(addr, pubHex, privHex))
	chain.Emit("Publish", "addr", string(addr), "pub", pubHex)
}

// ---------------------------------------------------------------- reads

// TripHeight is the deploy block (DRILL).
func TripHeight() int64 {
	return core.TripHeight()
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
	case qrc.IsTestnet(id):
		return "LOCAL/TEST (" + id + ")"
	}
	return "MAINNET (" + id + ")"
}

func sealOf(addr address) coalcore3.SealInfo {
	kind, h, final := coalqrc.SealInfo(addr)
	if kind == "" {
		return coalcore3.SealInfo{}
	}
	sha, kec := coalqrc.Roots(addr)
	return coalcore3.SealInfo{
		Bound: true, Final: final, Kind: kind, Height: h, FinalAt: h + coalqrc.DisputeWindow(),
		RootShaHex: sha, RootKecHex: kec, LeavesUsed: int(coalqrc.LeavesUsed(addr)),
	}
}

// Render paths: "" overview, account/<addr>, outflow/<id>, thieves[/page],
// outflows[/page], accounts[/page], "ai" (JSON), "ai/account/<addr>" (JSON).
func Render(path string) string {
	return core.Render(path, coalcore3.RenderCtx{
		RealmPath:   realmPath,
		QrcPath:     qrcPath,
		Network:     network(),
		ChainID:     runtime.ChainID(),
		Height:      height(),
		Bank:        bank(),
		TripSource:  "DRILL: tripped from deploy block " + i(deployHeight),
		Banner: "DRILL on " + network() + ". This vault is tripped from its first block on purpose, so anyone can rehearse a rescue. " +
			"Published private keys are throwaway drill keys. The production vault is gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalmine3.",
		SealOf:      sealOf,
	})
}
