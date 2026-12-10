// Package invoices is the stable home of Ostracon's invoices: a permanent
// realm address that owns the state (store.gno) and forwards every call to
// the active logic version (invoices/v1, v2, ...). Versions own no state.
//
// Dependencies point one way:  invoices/vN -> invoices -> core
package invoices

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g16dkfhygf8ud3r3hn30dpw3vzh2yurxmqzqtt37/core"
)

const versionPrefix = selfPath + "/"

// Native GNOT and wrapped GNOT (GRC20) are allowed out of the box.
func init() {
	denoms.Set("ugnot", true)
	denoms.Set(WugnotKey, true)
}

var (
	impls   avl.Tree // pkgPath -> InvoiceRegistry
	current InvoiceRegistry
	curPath string
)

// ---- versions ----

// Register is called from a version's init(). The first one becomes active.
//
// Only the admin may register: the transaction deploying the version must be
// signed by the admin. Otherwise anyone able to deploy under versionPrefix
// could register first (e.g. between the deploys of this realm and v0) and
// become the active version, holding this realm's context.
func Register(cur realm, impl InvoiceRegistry) {
	origin := unsafe.OriginCaller()
	if origin == "" {
		// No signer: only under `gno test` (or genesis), the same case where
		// core makes NoDeployerAdmin the admin. A real deploy is always signed.
		origin = core.NoDeployerAdmin
	}
	if !core.IsAdmin(origin) {
		panic("invoices: a version must be deployed by the admin")
	}
	path := cur.Previous().PkgPath()
	if !strings.HasPrefix(path, versionPrefix) {
		panic("invoices: only versions under " + versionPrefix + " may register")
	}
	if impls.Has(path) {
		panic("invoices: already registered")
	}
	impls.Set(path, impl)
	if current == nil {
		current, curPath = impl, path
	}
}

// Upgrade activates a registered version. Admin only.
func Upgrade(cur realm, pkgPath string) {
	refuseCoins(cur.Previous().IsUserCall())
	core.AssertAdmin(cur.Previous().Address())
	v := impls.Get(pkgPath)
	if v == nil {
		panic("invoices: not registered: " + pkgPath)
	}
	current, curPath = v.(InvoiceRegistry), pkgPath
}

func CurrentVersion() string { return curPath }

func impl() InvoiceRegistry {
	if current == nil {
		panic("invoices: no version registered")
	}
	return current
}

// ---- admin config (no power over individual invoices) ----

// SetProtocolFee sets the protocol fee for NEW invoices, in bps, at most
// MaxProtocolBps (500 = 5%). Existing invoices keep the fee they were created
// with. A fee above 0 needs a fee recipient first (SetFeeRecipient).
func SetProtocolFee(cur realm, bps int) {
	refuseCoins(cur.Previous().IsUserCall())
	core.AssertAdmin(cur.Previous().Address())
	if bps < 0 || bps > MaxProtocolBps {
		panic("invoices: protocol fee must be 0.." + strconv.Itoa(MaxProtocolBps) + " bps")
	}
	if bps > 0 && !config.FeeRecipient.IsValid() {
		panic("invoices: set a fee recipient first")
	}
	config.FeeBps = uint16(bps)
	chain.Emit("ConfigChanged", "protocol_fee_bps", strconv.Itoa(bps))
}

// SetFeeRecipient sets where protocol fees go, for new AND existing invoices
// (e.g. moving to a multisig). It can't be cleared: invoices created with a
// fee must always have somewhere to pay it.
func SetFeeRecipient(cur realm, recipient address) {
	refuseCoins(cur.Previous().IsUserCall())
	core.AssertAdmin(cur.Previous().Address())
	if !recipient.IsValid() {
		panic("invoices: invalid fee recipient")
	}
	config.FeeRecipient = recipient
	chain.Emit("ConfigChanged", "fee_recipient", string(recipient))
}

// SetMaxOperatorBps caps the operator fee (a third party's cut, see
// OperatorFeeCeiling) an invoice may carry. 0 turns operator fees off for new
// invoices.
func SetMaxOperatorBps(cur realm, bps int) {
	refuseCoins(cur.Previous().IsUserCall())
	core.AssertAdmin(cur.Previous().Address())
	if bps < 0 || bps > OperatorFeeCeiling {
		panic("invoices: operator fee cap must be 0.." + strconv.Itoa(OperatorFeeCeiling) + " bps")
	}
	config.MaxOperatorBps = uint16(bps)
	chain.Emit("ConfigChanged", "max_operator_bps", strconv.Itoa(bps))
}

// AllowDenom lets new invoices use an asset: a native coin denom (paid with
// Pay) or a GRC20 registry key like "gno.land/r/gnoland/wugnot.wugnot" (paid
// with PayToken). Only allow tokens you have reviewed: a token's own code
// runs during every payment in it.
func AllowDenom(cur realm, denom string) {
	refuseCoins(cur.Previous().IsUserCall())
	core.AssertAdmin(cur.Previous().Address())
	if denom == "" {
		panic("invoices: empty denom")
	}
	denoms.Set(denom, true)
}

// DisallowDenom stops NEW invoices from using an asset. Existing invoices in
// it can still be paid. Their terms were fixed when they were created.
func DisallowDenom(cur realm, denom string) {
	refuseCoins(cur.Previous().IsUserCall())
	core.AssertAdmin(cur.Previous().Address())
	denoms.Remove(denom)
}

func SetCleanupWindow(cur realm, blocks int64) {
	refuseCoins(cur.Previous().IsUserCall())
	core.AssertAdmin(cur.Previous().Address())
	if blocks < 0 {
		panic("invoices: negative window")
	}
	config.CleanupWindow = blocks
}

// ---- emergency stop ----

// SetPaused stops (or resumes) every invoice action: Create, Pay, Cancel,
// Confirm, Settle and Cleanup. Reads keep working, and the admin can still
// Upgrade to a fixed version while paused. Deadlines keep running during a
// pause; a fixed version can take that into account if needed.
func SetPaused(cur realm, on bool) {
	refuseCoins(cur.Previous().IsUserCall())
	core.AssertAdmin(cur.Previous().Address())
	paused = on
	chain.Emit("PauseChanged", "paused", strconv.FormatBool(on))
}

// refuseCoins: only Pay takes coins. Coins sent with any other direct user
// call would land in this realm with nothing to account for them, stuck until
// an upgrade. When another realm sits in between, the coins went to that
// realm, not here, so its calls are not refused. direct is
// cur.Previous().IsUserCall().
func refuseCoins(direct bool) {
	if direct && len(unsafe.OriginSend()) > 0 {
		panic("invoices: don't send coins with this call; only Pay takes coins (for tokens, approve them and use PayToken)")
	}
}

func assertNotPaused() {
	if paused {
		panic("invoices: paused by the admin")
	}
}

// ---- public API: stable address, forwards to the active version ----

// Create registers an invoice for the caller (the merchant).
//
//	deadlineKind  0 none, 1 block height, 2 unix time
//	minPayDivisor 1 (pay in full), 100, 1000, 10000 or 100000 (at least 1/N of amount)
//	feeMode       0 BEN (merchant bears fees), 1 SHA (shared), 2 OUR (payer bears fees)
//	payers        "g1..,g1.." who may pay; empty for anyone
//	payTo         "g1..:7000,g1..:3000" who receives; empty for the merchant
//	operator      third party taking a fee (see OperatorFeeCeiling), or empty; operatorBps its fee
//	details       "k=v&k2=v2", emitted with every payment
func Create(cur realm, denom string, amount int64, deadlineKind int, deadline int64,
	minPayDivisor int64, feeMode int, payers, payTo string,
	operator address, operatorBps int, details string,
) uint64 {
	refuseCoins(cur.Previous().IsUserCall())
	assertNotPaused()
	return impl().Create(0, cur, cur.Previous().Address(), CreateArgs{
		Denom: denom, Amount: amount,
		DeadlineKind: deadlineKind, Deadline: deadline,
		MinPayDivisor: minPayDivisor, FeeMode: feeMode,
		Payers: payers, PayTo: payTo,
		Operator: operator, OperatorBps: operatorBps,
		Details: details,
	})
}

// Pay must be a direct `gnokey maketx call ... -send <amount><denom>` from a
// user, with exactly one coin. The coin envelope (OriginSend) is shared by
// every realm in a call chain, so if another realm sat in between it could
// already have spent it; this realm would then credit coins it never
// received. Realm-to-realm payment needs its own entry point.
// IF you plan to make cross realm payments, use PayToken instead.
func Pay(cur realm, id uint64) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("invoices: Pay must be called directly by a user")
	}
	assertNotPaused()
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Amount <= 0 {
		panic("invoices: send exactly one coin with the call")
	}
	impl().Pay(0, cur, cur.Previous().Address(), id, sent[0].Denom, sent[0].Amount)
}

// PayToken pays invoice id in its GRC20 token. First approve THIS realm's
// address as spender for at least amount, e.g.
//
//	wugnot.Approve(<invoices realm address>, amount)
//
// amount is what leaves the payer's balance (see Quote). The tokens go
// straight from the payer to the fee recipients and payees; this realm never
// holds them.
//
// Unlike Pay, users AND other realms can call this. The allowance proves who
// pays, so the shared coin envelope plays no part. Don't attach coins: a user
// call with -send is refused, because those coins would be stuck here.
func PayToken(cur realm, id uint64, amount int64) {
	refuseCoins(cur.Previous().IsUserCall())
	assertNotPaused()
	if amount <= 0 {
		panic("invoices: amount must be positive")
	}
	impl().PayToken(0, cur, cur.Previous().Address(), id, amount)
}

// Quote is the exact amount to send for credit to count toward invoice id
// (it differs from credit when the payer bears part of the fees).
func Quote(id uint64, credit int64) int64 { return impl().Quote(id, credit) }

func Cancel(cur realm, id uint64) {
	refuseCoins(cur.Previous().IsUserCall())
	assertNotPaused()
	impl().Cancel(0, cur, cur.Previous().Address(), id)
}

func Confirm(cur realm, id uint64) {
	refuseCoins(cur.Previous().IsUserCall())
	assertNotPaused()
	impl().Confirm(0, cur, cur.Previous().Address(), id)
}

// Settle marks a part-paid, expired invoice as resolved by the merchant, so
// it can be cleaned up. note (max 128 bytes) is recorded in the event only.
func Settle(cur realm, id uint64, note string) {
	refuseCoins(cur.Previous().IsUserCall())
	assertNotPaused()
	impl().Settle(0, cur, cur.Previous().Address(), id, note)
}

func Cleanup(cur realm, id uint64) {
	refuseCoins(cur.Previous().IsUserCall())
	assertNotPaused()
	impl().Cleanup(0, cur, cur.Previous().Address(), id)
}

func Render(path string) string { return impl().Render(path) }

// InvoiceJSON is invoice id as JSON for apps, or "null" if it is not stored.
func InvoiceJSON(id uint64) string { return impl().InvoiceJSON(id) }

// StateJSON is the realm state (version, config, assets, counters) as JSON.
func StateJSON() string { return impl().StateJSON() }
