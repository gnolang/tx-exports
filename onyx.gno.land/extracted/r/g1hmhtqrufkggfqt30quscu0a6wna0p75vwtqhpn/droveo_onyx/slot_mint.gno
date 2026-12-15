// F04C1: private isolated proof only. No caller-facing mint, no catch-up policy.
package droveo_onyx

import (
    "errors"
    "gno.land/p/nt/grc20/v0"
)

// All fields and entry points are private. Tests create separate ledgers;
// the existing candidate token and its global state are not used here.
type slotMintState struct {
    tok *grc20.Token
    led *grc20.PrivateLedger
    escrow address
    next int64
    minted int64
    burned int64
}

// Current-slot only for this proof. Missed-slot recovery is NOT implemented.
// The caller-supplied time exists only in this unexported laboratory helper.
func mintCurrentSlotAt(s *slotMintState, start, now, hour int64) error {
    if s == nil || s.tok == nil || s.led == nil { return errors.New("invalid fixture") }
    if !scheduleValidStart(start) || hour < 0 || hour >= scheduleTotalHours || scheduleHourAt(start,now) != hour {
        return errors.New("outside current slot")
    }
    if hour != s.next { return errors.New("not next slot") }
    if s.minted != genesisAmount+schedulePrefixBudget(s.next) || s.burned < 0 || s.burned > s.minted || s.tok.TotalSupply() != s.minted-s.burned {
        return errors.New("invalid monetary state")
    }
    amount := scheduleHourBudget(hour)
    if amount <= 0 || amount > lifetimeCap-s.minted { return errors.New("cap exceeded") }
    if err := s.led.Mint(s.escrow,amount); err != nil { return err }
    s.minted += amount
    s.next++
    return nil
}
