// Local candidate: no caller-controlled economic parameters.
package droveo_onyx

import (
    "chain"
    "errors"
    "time"
)

// TriggerEmission authorizes execution, not control of issuance.
// No recipient, amount, time, slot, or reward is supplied by the caller.
func TriggerEmission(cur realm) error {
    if !cur.IsCurrent() || cur.PkgPath() != "gno.land/r/g1hmhtqrufkggfqt30quscu0a6wna0p75vwtqhpn/droveo_onyx" {
        return errors.New("invalid emission realm")
    }
    now := time.Now().Unix()
    h := scheduleHourAt(effectiveStartUTC, now)
    first := protectedNextSlot
    if h < 0 || first < 0 || first > h {
        return errors.New("no eligible emission")
    }
    count := h-first+1
    if count > 24 { count = 24 }
    escrow := cur.Address()
    before := lifetimeMinted
    if err := protectedMintAt(cross(cur), now, first, count); err != nil { return err }
    chain.Emit("DroveoEmission", emissionEventAttrs(TokenID(), escrow, effectiveStartUTC, now, first, protectedNextSlot, lifetimeMinted-before, lifetimeMinted, TotalSupply())...)
    return nil
}
