// Local-only candidate. Neither audited nor deployed.
package dokimioutcomes

import (
    "chain/runtime"
    "chain/runtime/unsafe"
    dokimi "gno.land/r/g1v9mz7rtgkvwkw90ey6496h5fk6pj6cgyawkvft/dokimi/v1"
)

func check(cur realm, signer address) {
    if len(unsafe.OriginSend()) != 0 { panic("guard accepts no coins") }
    if cur.Previous().Address() != signer { panic("signer mismatch") }
}
func AssertCount(cur realm, signer address, expected int) {
    runtime.AssertOriginCall()
    check(cur, signer)
    if expected < 0 || dokimi.Count() != expected { panic("experiment count mismatch") }
}
func AssertOwner(cur realm, signer address, id uint64) {
    runtime.AssertOriginCall()
    check(cur, signer)
    if id == 0 || dokimi.OwnerOf(id) != signer { panic("experiment owner mismatch") }
}
func AssertPlan(cur realm, signer address, id uint64, title, hypothesis, metric, control, variant, direction, target string, minSample int64) {
    runtime.AssertOriginCall()
    check(cur, signer)
    if id == 0 || !dokimi.Matches(id, title, hypothesis, metric, control, variant, direction, target, minSample) { panic("experiment plan mismatch") }
}
