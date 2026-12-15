// F04C4B1: private local integration only. No exported mint entry.
package droveo_onyx

import "errors"

var protectedNextSlot int64

// Test time is supplied only to this private transition. A future public
// entry must derive time from the chain and bind the same realm escrow.
func protectedMintAt(cur realm, now, first, count int64) error {
    if !cur.IsCurrent() || cur.PkgPath() != "gno.land/r/g1hmhtqrufkggfqt30quscu0a6wna0p75vwtqhpn/droveo_onyx" {
        return errors.New("invalid escrow realm")
    }
    escrow := cur.Address()
    if escrow == testGenesisOwner || escrow == address("") { return errors.New("invalid escrow") }
    h := scheduleHourAt(effectiveStartUTC, now)
    if h < 0 || count < 1 || count > 24 || first < 0 || first != protectedNextSlot || first > h || count > h-first+1 {
        return errors.New("invalid slot range")
    }
    if !genesisDone || token == nil || ledger == nil || lifetimeMinted != genesisAmount+schedulePrefixBudget(first) || totalBurned < 0 || totalBurned > lifetimeMinted || token.TotalSupply() != lifetimeMinted-totalBurned {
        return errors.New("invalid monetary state")
    }
    end := first+count
    amount := schedulePrefixBudget(end)-schedulePrefixBudget(first)
    if amount <= 0 || amount > lifetimeCap-lifetimeMinted { return errors.New("lifetime cap") }
    if err := ledger.Mint(escrow, amount); err != nil { return err }
    lifetimeMinted += amount
    protectedNextSlot = end
    return nil
}
