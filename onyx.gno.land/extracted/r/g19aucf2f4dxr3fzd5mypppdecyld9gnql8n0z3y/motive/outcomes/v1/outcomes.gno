// Candidate guard for local testing. This package is not audited or deployed.
package outcomes

import (
    "chain/banker"
    "chain/runtime"
    "chain/runtime/unsafe"
    "crypto/bech32"
    "gno.land/r/gnoland/wugnot"
)

func check(cur realm, expectedSigner address) {
    if len(unsafe.OriginSend()) != 0 { panic("guard accepts no coins") }
    if cur.Previous().Address() != expectedSigner { panic("signer mismatch") }
}
func validAddress(a address) {
    hrp, raw, err := bech32.DecodeToBase256(string(a))
    if err != nil || hrp != "g" || len(raw) != 20 { panic("invalid address") }
}
func nonnegative(value int64) { if value < 0 { panic("negative amount") } }

func AssertDeadline(cur realm, signer address, maxHeight int64) {
    runtime.AssertOriginCall()
    check(cur, signer)
    if maxHeight < 1 || runtime.ChainHeight() > maxHeight { panic("deadline expired") }
}
func AssertNativeExact(cur realm, signer, owner address, expected int64) {
    runtime.AssertOriginCall()
    check(cur, signer); validAddress(owner); nonnegative(expected)
    if banker.NewReadonlyBanker().GetCoin(owner, "ugnot") != expected { panic("native balance mismatch") }
}
func AssertNativeAtLeast(cur realm, signer, owner address, minimum int64) {
    runtime.AssertOriginCall()
    check(cur, signer); validAddress(owner); nonnegative(minimum)
    if banker.NewReadonlyBanker().GetCoin(owner, "ugnot") < minimum { panic("native balance below minimum") }
}
func AssertWugnotExact(cur realm, signer, owner address, expected int64) {
    runtime.AssertOriginCall()
    check(cur, signer); validAddress(owner); nonnegative(expected)
    if wugnot.BalanceOf(owner) != expected { panic("wugnot balance mismatch") }
}
func AssertWugnotAtLeast(cur realm, signer, owner address, minimum int64) {
    runtime.AssertOriginCall()
    check(cur, signer); validAddress(owner); nonnegative(minimum)
    if wugnot.BalanceOf(owner) < minimum { panic("wugnot balance below minimum") }
}
func AssertWugnotAllowanceExact(cur realm, signer, owner, spender address, expected int64) {
    runtime.AssertOriginCall()
    check(cur, signer); validAddress(owner); validAddress(spender); nonnegative(expected)
    if wugnot.Allowance(owner, spender) != expected { panic("wugnot allowance mismatch") }
}
