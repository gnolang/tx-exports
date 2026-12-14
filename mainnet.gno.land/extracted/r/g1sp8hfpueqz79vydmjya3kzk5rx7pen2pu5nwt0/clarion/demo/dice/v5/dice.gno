// Package dice is a small consumer realm for Clarion's beacon v6. It shows
// that another realm can get real randomness with one import and two calls:
// Roll opens a beacon request, and Claim reads the result back once the
// request's pool has revealed.
//
// Because the dice realm opens the request, the beacon credits it as the
// consumer, and r/clarion/registry lists it as a live user of Clarion.
package dice

import (
	"encoding/binary"
	"strconv"

	"gno.land/p/nt/avl/v0"
	beacon "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/beacon/v6"
)

type roll struct {
	Player    address
	RequestID uint64
	RevealEnd int64
	Done      bool
	Failed    bool // the beacon round got too few reveals: no face, no result
	Face      int
}

var (
	rolls    avl.Tree // padded roll id -> *roll
	nextRoll uint64
)

// Roll opens a beacon request for a new roll. Nothing rides on a demo roll,
// so stakeAtRisk is 0 and the beacon's own minimum bond and revealer count
// apply. Anyone can join the request on the beacon to help produce it.
func Roll(cur realm) (rollID, requestID uint64, revealDeadline int64) {
	if !cur.IsCurrent() {
		panic("dice: spoofed realm")
	}
	requestID, _, revealDeadline = beacon.Request(cross(cur), 0, 0)
	rollID = nextRoll
	nextRoll++
	rolls.Set(key(rollID), &roll{
		Player:    cur.Previous().Address(),
		RequestID: requestID,
		RevealEnd: revealDeadline,
	})
	return rollID, requestID, revealDeadline
}

// Claim settles a roll once its beacon request's reveal phase is over. It
// fulfils the request if nobody has yet. A request that failed (too few
// reveals) is recorded as failed instead of panicking, so the roll is
// closed either way. Calling Claim again returns the stored face.
func Claim(cur realm, rollID uint64) (face int, ok bool) {
	if !cur.IsCurrent() {
		panic("dice: spoofed realm")
	}
	r := mustRoll(rollID)
	if r.Done {
		return r.Face, !r.Failed
	}
	beacon.Fulfill(cross(cur), r.RequestID)
	result, fulfilled := beacon.GetRandomness(r.RequestID)
	r.Done = true
	if !fulfilled {
		r.Failed = true
		return 0, false
	}
	r.Face = faceOf(result)
	return r.Face, true
}

// faceOf turns a 32-byte beacon result into 1..6. The modulo bias over a
// 64-bit value is below 1e-18.
func faceOf(result [32]byte) int {
	return int(binary.BigEndian.Uint64(result[:8])%6) + 1
}

// GetRoll returns a roll as player|requestID|done|failed|face.
func GetRoll(rollID uint64) (string, bool) {
	v := rolls.Get(key(rollID))
	if v == nil {
		return "", false
	}
	r := v.(*roll)
	return r.Player.String() + "|" + strconv.FormatUint(r.RequestID, 10) + "|" +
		strconv.FormatBool(r.Done) + "|" + strconv.FormatBool(r.Failed) + "|" + strconv.Itoa(r.Face), true
}

// RollCount is how many rolls have been opened.
func RollCount() uint64 { return nextRoll }

func mustRoll(id uint64) *roll {
	v := rolls.Get(key(id))
	if v == nil {
		panic("dice: unknown roll")
	}
	return v.(*roll)
}

func key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

// Render lists every roll with the beacon request behind it, so each face
// can be checked against the beacon's own page.
func Render(path string) string {
	out := "# Dice, a Clarion demo\n\n"
	out += "Each roll is a real randomness request on [Clarion's beacon v6](/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/beacon/v6). "
	out += "The face is the first 8 bytes of the beacon's result, mod 6, plus 1. Open the request to see who revealed and recompute it.\n\n"
	out += "| roll | player | beacon request | face |\n|---|---|---|---|\n"
	empty := true
	rolls.Iterate("", "", func(k string, val interface{}) bool {
		empty = false
		r := val.(*roll)
		face := "waiting for the reveal phase (ends at block " + strconv.FormatInt(r.RevealEnd, 10) + ")"
		switch {
		case r.Done && r.Failed:
			face = "no result: too few reveals"
		case r.Done:
			face = strconv.Itoa(r.Face)
		}
		id := strconv.FormatUint(r.RequestID, 10)
		out += "| #" + strconv.FormatUint(mustParse(k), 10) + " | " + r.Player.String() + " | [#" + id + "](/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/beacon/v6:" + id + ") | " + face + " |\n"
		return false
	})
	if empty {
		out += "| _no rolls yet_ | | | |\n"
	}
	return out
}

func mustParse(s string) uint64 {
	n, err := strconv.ParseUint(s, 10, 64)
	if err != nil {
		panic(err)
	}
	return n
}
