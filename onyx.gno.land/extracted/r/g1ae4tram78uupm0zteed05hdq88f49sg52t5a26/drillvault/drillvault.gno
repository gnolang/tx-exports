// Package drillvault is the DRILL Coalmine vault. Same rules and code as the
// production vault (gno.land/p/.../vaultcore), with two differences, both
// labelled DRILL on every page:
//
//   - it is tripped from its deploy block, so curve-key withdrawals are closed
//     from the start and the rescue path (commit, claim/escalate, Lamport
//     spend) can be exercised at any time;
//   - the deployer can Publish throwaway accounts whose PRIVATE KEY is shown
//     on the page. Anyone can try to withdraw with it (Attempt); the key
//     works as a signature, and the coins still do not move.
//
// After every state change the realm asserts that its bank balance covers
// everything it owes (free balances + pending outflows); otherwise the
// transaction aborts.
package drillvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/vaultcore"
)

const (
	realmPath  = "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/drillvault"
	label      = "DRILL"
	owner      = address("g1ae4tram78uupm0zteed05hdq88f49sg52t5a26") // deployer; may only Publish
	mainnetID  = "gnoland-1"
	wMainnet   = 1200 // ~70 min at ~3.5 s/block
	wTestnet   = 30   // ~105 s
	commitAge  = 5
	dispute    = 20
	maxPending = 8
)

var (
	core         *vaultcore.Vault // never exported, never returned
	deployHeight int64
)

func init() {
	w := int64(wTestnet)
	if runtime.ChainID() == mainnetID {
		w = wMainnet
	}
	v, err := vaultcore.New(vaultcore.Config{
		Instance: realmPath, Label: label, W: w, N: commitAge, D2: dispute, MaxPending: maxPending,
	})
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

func pay(cur realm, p vaultcore.Payout) {
	if !p.Pay || p.Amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), p.To, chain.Coins{chain.Coin{Denom: "ugnot", Amount: p.Amount}})
}

func u31(n int64, what string) uint32 {
	if n < 0 || n >= 0x80000000 {
		panic(what + " must be in 0..2147483647")
	}
	return uint32(n)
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

// DepositTo credits the attached ugnot to another account (a gift; it does
// not give the sender any right over it). Master key only.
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
// from height+W. Master key only; refused when bound or tripped. Returns the id.
func Request(cur realm, to address, amount int64) int64 {
	syncTrip()
	id, err := core.Request(cur.Previous().Address(), isSession(), to, amount, height())
	check(err)
	chain.Emit("Request", "id", strconv.FormatUint(id, 10), "from", string(cur.Previous().Address()), "to", string(to), "amount", i(amount),
		"settle_height", i(height()+core.Config().W))
	assertBacked()
	return int64(id)
}

// Settle pays a matured request, or voids it if the account is bound or the
// vault is tripped. Anyone may call. Returns "paid" or "void: <reason>".
func Settle(cur realm, id int64) string {
	if id <= 0 {
		panic("id must be positive")
	}
	syncTrip()
	p, err := core.Settle(uint64(id), height())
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

// Commit records h = sha256(addr_ascii || root32 || salt32 || sha256(pub33||chain32))
// (64 hex chars). Anyone may commit. Returns the height at which h was first seen.
func Commit(cur realm, hHex string) int64 {
	c, created, err := core.Commit(cur.Previous().Address(), hHex, height())
	check(err)
	if created {
		chain.Emit("Commit", "h", c.HHex, "height", i(c.Height))
	}
	return c.Height
}

// Claim binds addr to a Lamport root with the ACCOUNT-level xpub
// (m/44'/118'/account'): pubHex (33 B), chainHex (32 B), address index.
// Needs a commit at least N blocks old. Before a trip only addr itself
// (master key) may claim; after a trip anyone may.
func Claim(cur realm, addr address, pubHex, chainHex string, index int64, rootHex, saltHex string) {
	syncTrip()
	b, err := core.Claim(vaultcore.ClaimInput{
		Caller: cur.Previous().Address(), IsSession: isSession(), Addr: addr,
		PubHex: pubHex, ChainHex: chainHex, Index: u31(index, "index"), RootHex: rootHex, SaltHex: saltHex,
	}, height())
	check(err)
	chain.Emit("Bind", "addr", string(addr), "kind", b.Kind, "root", b.RootHex, "final_height", i(b.FinalHeight))
	assertBacked()
}

// Escalate binds addr with the COIN-level extended private key m/44'/118'
// (kHex, cHex), BIP-32 account and index. It beats any xpub binding while the
// binding is provisional. WARNING: kHex/cHex expose every coin-type-118 key of
// that seed (Cosmos Hub, Osmosis, ...). Needs a commit at least N blocks old.
func Escalate(cur realm, addr address, kHex, cHex string, account, index int64, rootHex, saltHex string) {
	syncTrip()
	b, err := core.Escalate(vaultcore.EscalateInput{
		Caller: cur.Previous().Address(), Addr: addr, KHex: kHex, CHex: cHex,
		Account: u31(account, "account"), Index: u31(index, "index"), RootHex: rootHex, SaltHex: saltHex,
	}, height())
	check(err)
	chain.Emit("Bind", "addr", string(addr), "kind", b.Kind, "root", b.RootHex, "final_height", i(b.FinalHeight))
	assertBacked()
}

// SpendLamport pays amount from a final-bound account to `to` with a one-time
// Lamport signature (leaf 0..63) over
// "coalmine:lamport:<chain_id>:<realm path>:<addr>:<to>:<amount>:<leaf>".
// Anyone may submit it (relayers welcome); the signature is the authority.
func SpendLamport(cur realm, addr, to address, amount, leaf int64,
	sigHex, otherHex, pathShaHex, pathKecHex, rootShaHex, rootKecHex string) {
	if leaf < 0 || leaf >= vaultcore.LamportLeaves {
		panic("leaf must be in 0..63")
	}
	syncTrip()
	p, err := core.SpendLamport(vaultcore.SpendInput{
		Addr: addr, To: to, Amount: amount, Leaf: int(leaf),
		Proof: vaultcore.LamportProof{
			SigHex: sigHex, OtherHex: otherHex, PathShaHex: pathShaHex, PathKecHex: pathKecHex,
			RootShaHex: rootShaHex, RootKecHex: rootKecHex,
		},
	}, runtime.ChainID(), height())
	check(err)
	pay(cur, p)
	chain.Emit("LamportSpend", "addr", string(addr), "to", string(to), "amount", i(amount), "leaf", i(leaf))
	assertBacked()
}

// Attempt records a withdrawal signed by a published key (r||s hex over
// sha256("coalmine:withdraw:<chain_id>:<addr>:<to>:<amount>:<nonce>")). It
// never moves coins and never panics on bad input. Returns the verdict.
func Attempt(cur realm, addr, to address, amount, nonce int64, sigHex string) string {
	syncTrip()
	r := core.Attempt(cur.Previous().Address(), addr, to, amount, nonce, sigHex, runtime.ChainID(), height())
	chain.Emit("Attempt", "seq", strconv.FormatUint(r.Seq, 10), "caller", string(r.Caller), "target", string(addr), "verdict", r.Verdict)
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
func TripHeight() int64 { return core.TripHeight() }

// Tripped reports whether the vault is tripped at the current height.
func Tripped() bool {
	h := TripHeight()
	return h > 0 && height() >= h
}

// BalanceOf returns the free (not pending) balance of addr in ugnot.
func BalanceOf(addr address) int64 { return core.Account(addr, height()).Balance }

func network() string {
	id := runtime.ChainID()
	switch id {
	case mainnetID:
		return "MAINNET (" + id + ")"
	case "onyx-1":
		return "TESTNET (" + id + ")"
	}
	return "LOCAL/TEST (" + id + ")"
}

// Render paths: "" overview, "account/<addr>", "outflow/<id>", "commit/<hex>",
// "thieves", "rescues", "ai" (JSON), "ai/account/<addr>" (JSON).
func Render(path string) string {
	return core.Render(path, vaultcore.RenderCtx{
		RealmPath:  realmPath,
		Network:    network(),
		ChainID:    runtime.ChainID(),
		Height:     height(),
		Bank:       bank(),
		TripSource: "DRILL: tripped from deploy block " + i(deployHeight),
		Banner: "DRILL on " + network() + ". This vault is tripped from its first block on purpose, so anyone can rehearse a rescue. " +
			"Published private keys are throwaway drill keys. The production vault is gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/vault.",
	})
}
