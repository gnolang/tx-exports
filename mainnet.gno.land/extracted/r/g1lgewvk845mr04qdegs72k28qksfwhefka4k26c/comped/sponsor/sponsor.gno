// Package sponsor is a project's own Comped realm: it holds the project's
// budget and pays for allowed calls under the project's rulebook.
//
// Deploy one per project, under the project's own path. Its money never sits
// next to another project's.
//
// Roles:
//   - owner: changes the rulebook, pauses, withdraws (only to itself).
//   - operator: the relayer's key. Asks for grants and co-sign admits,
//     attests calls, can pause and block, nothing else.
//   - voucher signer: an ed25519 key held by the project's login service.
package sponsor

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"encoding/hex"
	"time"

	comped "gno.land/p/g1lgewvk845mr04qdegs72k28qksfwhefka4k26c/comped/v0"
)

const ugnot = "ugnot"

var (
	owner        address
	pendingOwner address
	operator     address
	voucherPK    []byte

	cfg         comped.Config
	pendingCfg  *comped.Config
	pendingAt   time.Time
	pendingVPK  []byte
	pendingVAt  time.Time
	loosenDelay = time.Hour

	paused bool
	ledger = comped.NewLedger()

	selfAddr address
	selfPath string
)

func init(cur realm) {
	selfAddr = cur.Address()
	selfPath = cur.PkgPath()
	owner = unsafe.OriginCaller()
	operator = owner
	cfg = DefaultConfig()
}

// DefaultConfig is the rulebook the demo project starts with.
func DefaultConfig() comped.Config {
	return comped.Config{
		Allowed: []comped.AllowedCall{{
			PkgPath: tavernBookPath,
			Func:    "Sign",
			Limit:   comped.FuncLimit{MaxGas: 35_000_000, MaxDeposit: 400_000, MaxArgsBytes: 280},
		}},
		NoCoins:      true,
		PlainOnly:    true,
		MaxUserMsgs:  1,
		GasPriceNum:  1,
		GasPriceDen:  1000,
		FeeMarginPct: 120,

		GrantCap:          500_000,
		Window:            24 * time.Hour,
		IdentityWindowCap: 1_500_000,
		IdentityTotalCap:  5_000_000,
		Cooldown:          30 * time.Second,
		MaxCallsPerWindow: 5,
		ProjectWindowCap:  20_000_000,
		ProjectTotalCap:   200_000_000,
		ReserveFloor:      1_000_000,

		NewUsersOnly:      true,
		NewUserMaxBalance: 5_000_000,
		OneOpenGrant:      true,
		GrantTTL:          time.Hour,
		MaxStrikes:        2,

		Breaker: comped.Breaker{Period: time.Hour, MaxSpend: 10_000_000, MaxRefusals: 50},
	}
}

// tavernBookPath is the demo project's realm, the one call covered by default.
const tavernBookPath = "gno.land/r/g1lgewvk845mr04qdegs72k28qksfwhefka4k26c/comped/tavernbook"

func policy() *comped.Policy {
	return comped.NewPolicy(selfPath, voucherPK)
}

func now() time.Time { return time.Now() }

func height() int64 { return runtime.ChainHeight() }

func budget() int64 {
	return banker.NewReadonlyBanker().GetCoins(selfAddr).AmountOf(ugnot)
}

func balanceOf(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf(ugnot)
}

// applyPending moves a loosening change into force once its delay is over.
func applyPending() {
	t := now()
	if pendingCfg != nil && !t.Before(pendingAt) {
		cfg = *pendingCfg
		pendingCfg = nil
		ledger.Note(t, height(), "config", "a delayed change took effect")
	}
	if pendingVPK != nil && !t.Before(pendingVAt) {
		voucherPK = pendingVPK
		pendingVPK = nil
		ledger.Note(t, height(), "config", "a new voucher key took effect")
	}
}

func assertOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("comped: owner only")
	}
}

func assertOperator(cur realm) {
	if cur.Previous().Address() != operator {
		panic("comped: operator only")
	}
}

func buildRequest(cur realm, mode comped.Mode, user address, pkgPath, fn string, gas, deposit int64, argsBytes, msgCount int, amount int64,
	vIdentity string, vExpires int64, vSig string) (comped.Request, *comped.Refusal) {
	r := comped.Request{
		Mode: mode, User: user,
		Call: comped.Call{
			PkgPath: pkgPath, Func: fn, GasWanted: gas, Deposit: deposit,
			ArgsBytes: argsBytes, MsgCount: msgCount,
		},
		Amount:      amount,
		UserBalance: balanceOf(user),
		Budget:      budget(),
		Now:         now(),
		Height:      height(),
	}
	v, err := comped.ParseVoucher(vIdentity, user, vExpires, vSig)
	if err != nil {
		r.Identity = "addr:" + user.String()
		return r, &comped.Refusal{Code: comped.CodeVoucherInvalid, Rule: "voucher", Detail: "signature is not hex"}
	}
	r.Voucher = v
	if ref := policy().Identify(&r, cfg); ref != nil {
		return r, ref
	}
	return r, nil
}

func decide(cur realm, r comped.Request, pre *comped.Refusal) *comped.Refusal {
	if pre != nil {
		return pre
	}
	if paused {
		return &comped.Refusal{Code: comped.CodePaused, Rule: "pause"}
	}
	return policy().Evaluate(r, cfg, ledger)
}

// Grant sends a user the exact fee and storage deposit for one allowed call.
// Operator only. A refusal does not panic: it is written to the ledger and
// returned, and nothing is sent. The result is "ok <grant id>" or
// "refused <code>".
func Grant(cur realm, user address, pkgPath, fn string, gas, deposit int64, argsBytes int, amount int64,
	vIdentity string, vExpires int64, vSig string) string {
	assertOperator(cur)
	applyPending()
	r, pre := buildRequest(cur, comped.ModeGrant, user, pkgPath, fn, gas, deposit, argsBytes, 1, amount, vIdentity, vExpires, vSig)
	ledger.Sweep(r.Identity, r.Now, r.Height)
	if ref := decide(cur, r, pre); ref != nil {
		ledger.RecordRefused(r, cfg, ref)
		return "refused " + string(ref.Code)
	}
	g := ledger.RecordCovered(r, cfg, amount-deposit, deposit)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), user, chain.Coins{{ugnot, amount}})
	return "ok " + itoa(g.ID)
}

// Admit approves one co-signed call. It runs as the first message of a
// transaction the operator signs first (so the operator pays the fee), before
// the operator's deposit send to the user and the user's own call. It pays
// the operator back the fee and deposit from the budget. A refusal panics,
// which fails the whole transaction: the user's call does not run.
func Admit(cur realm, user address, pkgPath, fn string, gas, deposit int64, argsBytes, msgCount int, amount int64,
	vIdentity string, vExpires int64, vSig string) {
	assertOperator(cur)
	applyPending()
	r, pre := buildRequest(cur, comped.ModeCosign, user, pkgPath, fn, gas, deposit, argsBytes, msgCount, amount, vIdentity, vExpires, vSig)
	if ref := decide(cur, r, pre); ref != nil {
		panic(ref.Error())
	}
	ledger.RecordCovered(r, cfg, amount-deposit, deposit)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), operator, chain.Coins{{ugnot, amount}})
}

// Screen records a refusal the relayer found while simulating a co-signed
// transaction, so co-sign refusals show on the ledger too. It changes
// nothing when the request would pass. Operator only.
func Screen(cur realm, user address, pkgPath, fn string, gas, deposit int64, argsBytes, msgCount int, amount int64,
	vIdentity string, vExpires int64, vSig string) string {
	assertOperator(cur)
	applyPending()
	r, pre := buildRequest(cur, comped.ModeCosign, user, pkgPath, fn, gas, deposit, argsBytes, msgCount, amount, vIdentity, vExpires, vSig)
	if ref := decide(cur, r, pre); ref != nil {
		ledger.RecordRefused(r, cfg, ref)
		return "refused " + string(ref.Code)
	}
	return "ok"
}

// DryRun answers "would this be covered, and if not, why" without spending
// or writing anything. mode is "grant" or "cosign".
func DryRun(mode string, user address, pkgPath, fn string, gas, deposit int64, argsBytes, msgCount int, amount int64) string {
	m := comped.ModeGrant
	if mode == "cosign" {
		m = comped.ModeCosign
	}
	r := comped.Request{
		Mode: m, User: user, Identity: "addr:" + user.String(),
		Call:        comped.Call{PkgPath: pkgPath, Func: fn, GasWanted: gas, Deposit: deposit, ArgsBytes: argsBytes, MsgCount: msgCount},
		Amount:      amount,
		UserBalance: balanceOf(user),
		Budget:      budget(),
		Now:         now(),
		Height:      height(),
	}
	if paused {
		return "refused paused"
	}
	c := cfg
	if pendingCfg != nil && !r.Now.Before(pendingAt) {
		c = *pendingCfg
	}
	if ref := policy().Evaluate(r, c, ledger); ref != nil {
		return "refused " + string(ref.Code) + " (" + ref.Rule + ") " + ref.Detail
	}
	return "covered " + itoa(amount)
}

// Confirm is called by an allowed project realm when a sponsored call ran.
// It closes the user's open grant, so it is not counted as a strike.
func Confirm(cur realm, user address) {
	caller := cur.Previous().PkgPath()
	allowed := false
	for _, a := range cfg.Allowed {
		if a.PkgPath == caller {
			allowed = true
			break
		}
	}
	if !allowed {
		panic("comped: only an allowed realm can confirm")
	}
	ledger.CloseGrant(user, false, now(), height(), caller)
}

// Attest closes a user's open grant on the operator's word, for project
// realms that cannot call Confirm (for example realms already on mainnet).
// The ledger shows these apart from realm-confirmed ones.
func Attest(cur realm, user address, txHash string) {
	assertOperator(cur)
	if len(txHash) > 80 {
		panic("comped: tx hash too long")
	}
	if !ledger.CloseGrant(user, true, now(), height(), "tx "+txHash) {
		panic("comped: no open grant for this address")
	}
}

// Fund adds the coins sent with the call to the budget. Only a direct call
// from a user counts: when another realm calls Fund, the coins sent with the
// transaction went to that realm, not here, so the ledger would be wrong.
func Fund(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("comped: call Fund directly, with the coins sent to this realm")
	}
	sent := unsafe.OriginSend().AmountOf(ugnot)
	if sent <= 0 {
		panic("comped: send ugnot with this call")
	}
	ledger.Note(now(), height(), "funded", itoa(sent)+" ugnot from "+cur.Previous().Address().String())
}

func itoa(n int64) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var b [20]byte
	i := len(b)
	for n > 0 {
		i--
		b[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		b[i] = '-'
	}
	return string(b[i:])
}

func hexKey(s string) []byte {
	pk, err := hex.DecodeString(s)
	if err != nil || len(pk) != 32 {
		panic("comped: voucher key must be 32 bytes of hex")
	}
	return pk
}

// CanConfirm reports whether a realm may call Confirm.
func CanConfirm(pkgPath string) bool {
	for _, a := range cfg.Allowed {
		if a.PkgPath == pkgPath {
			return true
		}
	}
	return false
}

// HasOpenGrant reports whether an address has a grant waiting to be used.
func HasOpenGrant(user address) bool { return ledger.OpenGrant(user) != nil }

// DryRunIdentity checks a voucher without spending: "" when it identifies the
// address, or the refusal code.
func DryRunIdentity(user address, vIdentity string, vExpires int64, vSig string) string {
	v, err := comped.ParseVoucher(vIdentity, user, vExpires, vSig)
	if err != nil {
		return string(comped.CodeVoucherInvalid)
	}
	r := comped.Request{User: user, Voucher: v, Now: now()}
	if ref := policy().Identify(&r, cfg); ref != nil {
		return string(ref.Code)
	}
	r.Mode = comped.ModeCosign
	r.Call = comped.Call{PkgPath: tavernBookPath, Func: "Sign", GasWanted: 3_100_000, Deposit: 79_300, ArgsBytes: 40, MsgCount: 1}
	r.Amount = cfg.MaxFee(3_100_000) + 79_300
	r.UserBalance = balanceOf(user)
	r.Budget = budget()
	r.Height = height()
	if ref := policy().Evaluate(r, cfg, ledger); ref != nil {
		return string(ref.Code)
	}
	return ""
}
