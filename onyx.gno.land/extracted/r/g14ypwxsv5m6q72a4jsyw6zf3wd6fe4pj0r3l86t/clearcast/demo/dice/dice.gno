// Package dice is a deliberately tiny consumer realm: it exists to prove,
// on camera, that another realm can call Clearcast's beacon for real
// randomness and settle a game from it. Nothing here is the product —
// r/clearcast/beacon and r/clearcast/oracle are.
package dice

import (
	"encoding/binary"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g14ypwxsv5m6q72a4jsyw6zf3wd6fe4pj0r3l86t/clearcast/beacon"
)

type roll struct {
	Player       address
	RequestID    uint64
	FulfillBlock int64
	Claimed      bool
	Face         int
}

var (
	rolls    avl.Tree // key: roll id string -> *roll
	nextRoll uint64
)

// Roll opens a new roll by requesting randomness from the beacon. The
// result is not known yet — Claim reads it back once the beacon has
// fulfilled the request.
func Roll(cur realm) (rollID uint64, claimAtBlock int64) {
	if !cur.IsCurrent() {
		panic("dice: spoofed realm")
	}
	requestID, fulfillAt := beacon.Request(cross(cur))

	rollID = nextRoll
	nextRoll++
	rolls.Set(key(rollID), &roll{
		Player:       cur.Previous().Address(),
		RequestID:    requestID,
		FulfillBlock: fulfillAt,
	})
	return rollID, fulfillAt
}

// Claim settles a roll once the beacon has fulfilled its request. Anyone
// can call Fulfill on the beacon directly first if it hasn't happened yet.
func Claim(cur realm, rollID uint64) (face int) {
	v := rolls.Get(key(rollID))
	if v == nil {
		panic("dice: unknown roll")
	}
	r := v.(*roll)
	if r.Claimed {
		return r.Face
	}

	beacon.Fulfill(cross(cur), r.RequestID)
	result, ok := beacon.GetRandomness(r.RequestID)
	if !ok {
		panic("dice: beacon has not fulfilled this request yet")
	}

	n := binary.BigEndian.Uint64(result[:8])
	r.Face = int(n%6) + 1
	r.Claimed = true
	rolls.Set(key(rollID), r)
	return r.Face
}

func key(id uint64) string {
	return strconv.FormatUint(id, 10)
}

// Render shows every roll so the whole demo — request, fulfill, claim — is
// visible straight from gnoweb, including the beacon request id to cross-
// check on r/clearcast/beacon's own page.
func Render(path string) string {
	out := "# Dice — a Clearcast demo\n\n"
	out += "Every roll is a real randomness request against r/clearcast/beacon. "
	out += "Cross-check any beacon request id below on the beacon's own page.\n\n"
	out += "| roll | player | beacon request | face |\n"
	out += "|---|---|---|---|\n"

	empty := true
	rolls.Iterate("", "", func(k string, val interface{}) bool {
		empty = false
		r := val.(*roll)
		face := "pending"
		if r.Claimed {
			face = strconv.Itoa(r.Face)
		}
		out += "| #" + k + " | " + r.Player.String() + " | #" + strconv.FormatUint(r.RequestID, 10) + " | " + face + " |\n"
		return false
	})
	if empty {
		out += "| _no rolls yet_ | | | |\n"
	}
	return out
}
