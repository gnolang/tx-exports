// F03B2 LOCAL FIXTURE ONLY. The founder cannot mint or change monetary caps.
package droveo_onyx

import (
    "chain"
    "errors"
    "strconv"
    "time"
)

const (
    emissionDurationSeconds int64 = 900 * 24 * 60 * 60
    // Numeric/calendar safety ceiling, not a commercial postponement policy.
    maxStartUTC int64 = 253402300799 - emissionDurationSeconds
    testStartOwner address = testGenesisOwner
)

var effectiveStartUTC int64 = targetStart
var startRevision int64

func OriginalTargetStartUTC() int64 { return targetStart }
func EmissionEndUTC() int64 { return effectiveStartUTC + emissionDurationSeconds }
func EmissionStartRevision() int64 { return startRevision }
func EmissionStartLocked() bool {
    return time.Now().Unix() >= effectiveStartUTC || lifetimeMinted != genesisAmount
}

// Private pure validation. Only the public wrapper can apply a change;
// the caller does not supply the clock or authority identity.
func validateDelay(actor address, actorPath string, now, current, proposed, minted int64) error {
    if actor != testStartOwner || actorPath != "" {
        return errors.New("founder direct account required")
    }
    if now >= current || minted != genesisAmount {
        return errors.New("emission schedule locked")
    }
    if proposed <= current {
        return errors.New("postponement only")
    }
    if proposed > maxStartUTC || proposed % 3600 != 0 {
        return errors.New("invalid UTC hour or date range")
    }
    return nil
}

// Changes only the start of the not-yet-started scheduled emission.
// The prior target is preserved, and all 900 days shift together.
func DelayEmissionStart(cur realm, newStartUTC int64) error {
    if !cur.IsCurrent() { return errors.New("invalid realm") }
    previous := cur.Previous()
    if err := validateDelay(previous.Address(), previous.PkgPath(), time.Now().Unix(), effectiveStartUTC, newStartUTC, lifetimeMinted); err != nil {
        return err
    }
    oldStart := effectiveStartUTC
    effectiveStartUTC = newStartUTC
    startRevision++
    chain.Emit("EmissionStartDelayed",
        "old_start_utc", strconv.Itoa(int(oldStart)),
        "new_start_utc", strconv.Itoa(int(newStartUTC)),
        "revision", strconv.Itoa(int(startRevision)),
        "founder", previous.Address().String())
    return nil
}
