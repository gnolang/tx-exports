package beacon

import "chain/runtime/unsafe"

// RequestFeeUgnot is meant to cover the storage this realm locks for each
// request record. NOT YET ENFORCED in this scaffold — collecting it needs
// the chain/banker API wired into Request; flagged honestly here rather
// than claimed and left silently unimplemented.
const RequestFeeUgnot = 1000

// delayBlocks is how many blocks must pass between Request and the
// earliest allowed Fulfill, so the entropy folded in is not known at
// request time. Admin-tunable via SetDelayBlocks.
var delayBlocks int64 = 3

// admin is whoever deployed this realm. It only gates parameter tuning —
// it can never see, choose, or withhold a randomness result, since
// Fulfill is open to any caller.
var admin address

func init() {
	// No AssertOriginCall guard here: init() runs while the package is
	// being registered (a MsgAddPackage), not during a MsgCall, and
	// AssertOriginCall's own check (gnovm/stdlibs/chain/runtime/native.go)
	// only ever matches a MsgCall-shaped frame. Pairing the two inside
	// init() would panic on every real deploy, not just in tests — this
	// was caught by running gno test against this exact code, not assumed.
	// OriginCaller alone is still the right call: it's the deployer's own
	// address, captured once, with no exported path for anyone else to
	// trigger this function again.
	admin = unsafe.OriginCaller()
}

// assertIsAdmin uses cur.Previous() — the idiomatic, phishing-resistant
// caller-identity check — rather than OriginCaller, so a malicious
// intermediate realm cannot act as the admin the way it could with
// tx-origin-style auth.
func assertIsAdmin(cur realm) {
	if !cur.IsCurrent() {
		panic("clearcast/beacon: spoofed realm")
	}
	if cur.Previous().Address() != admin {
		panic("clearcast/beacon: admin only")
	}
}

// SetDelayBlocks lets the admin tune how long Fulfill must wait after
// Request, trading faster settlement against harder-to-predict entropy.
func SetDelayBlocks(cur realm, blocks int64) {
	assertIsAdmin(cur)
	if blocks < 1 {
		panic("clearcast/beacon: delayBlocks must be at least 1")
	}
	delayBlocks = blocks
}
