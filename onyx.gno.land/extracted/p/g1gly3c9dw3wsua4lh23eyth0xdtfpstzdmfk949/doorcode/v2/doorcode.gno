// Package doorcode proves that someone stood in front of a screen within
// the last minute or two, with nothing on chain but a hash.
//
// The host keeps a random 16-byte seed on the door device and publishes only
// the anchor, the end of a hash chain built from it:
//
//	L0 = seed, L(k+1) = SHA-256(Lk)[:16], anchor = L(slots)
//
// Time after Opens is cut into slots of Slot seconds. During slot i the door
// screen shows code L(slots-1-i), hex encoded. Each code hashes to the one
// shown before it, so the chain can check any code against the last one it
// accepted, but nobody can work out a future code from the past ones. A
// code photographed and sent away stops working after its slot and one
// slot of grace.
//
// A Door keeps a checkpoint (the newest code it accepted), so checking a
// code costs one hash per slot that has passed since the previous check-in.
//
// v2 allows doors that stay open for up to 120 days with slots of up to an
// hour, for standing events such as a demo table; v1 capped a door at a day.
package doorcode

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"time"
)

const (
	CodeBytes = 16              // bytes per code; 32 hex characters
	MinSlot   = 15              // seconds
	MaxSlot   = 3600            // seconds
	MaxSlots  = 40000           // about 7 days at 15 s, 139 days at 5 min
	MaxWindow = 120 * 24 * 3600 // seconds a door may stay open
)

var (
	ErrBadAnchor = errors.New("doorcode: anchor must be 32 hex characters")
	ErrBadSlot   = errors.New("doorcode: slot length must be 15 to 3600 seconds")
	ErrBadSlots  = errors.New("doorcode: slots must be 1 to 40000 and span at most 120 days")
	ErrNotOpen   = errors.New("doorcode: the door is not open yet")
	ErrClosed    = errors.New("doorcode: the door is closed")
	ErrBadCode   = errors.New("doorcode: wrong or expired door code")
)

// Door verifies the rotating codes of one door.
type Door struct {
	anchor   []byte
	opens    time.Time
	slot     int64 // seconds
	slots    int
	lastIdx  int    // slot of the newest accepted code; -1 before the first
	lastCode []byte // that code, or the anchor before the first
}

// New returns a door whose first slot starts at opens.
func New(anchorHex string, opens time.Time, slotSeconds int64, slots int) (*Door, error) {
	anchor, err := hex.DecodeString(anchorHex)
	if err != nil || len(anchor) != CodeBytes {
		return nil, ErrBadAnchor
	}
	if slotSeconds < MinSlot || slotSeconds > MaxSlot {
		return nil, ErrBadSlot
	}
	if slots < 1 || slots > MaxSlots || int64(slots)*slotSeconds > MaxWindow {
		return nil, ErrBadSlots
	}
	return &Door{anchor: anchor, opens: opens, slot: slotSeconds, slots: slots, lastIdx: -1, lastCode: anchor}, nil
}

// AnchorHex is the anchor the door was opened with.
func (d *Door) AnchorHex() string { return hex.EncodeToString(d.anchor) }

// Opens is when the first slot starts.
func (d *Door) Opens() time.Time { return d.opens }

// Closes is when the last slot ends.
func (d *Door) Closes() time.Time {
	return d.opens.Add(time.Duration(int64(d.slots)*d.slot) * time.Second)
}

// SlotSeconds is the slot length.
func (d *Door) SlotSeconds() int64 { return d.slot }

// Slots is the number of slots.
func (d *Door) Slots() int { return d.slots }

// IsOpen reports whether now falls inside the door's window.
func (d *Door) IsOpen(now time.Time) bool {
	return !now.Before(d.opens) && now.Before(d.Closes())
}

// SlotAt returns the slot index for now, or -1 outside the window.
func (d *Door) SlotAt(now time.Time) int {
	if !d.IsOpen(now) {
		return -1
	}
	return int(now.Sub(d.opens) / (time.Duration(d.slot) * time.Second))
}

// Check accepts the code of the current slot, of the slot before it (block
// time lags behind) or of the slot after it (a door screen clock running a
// little fast), and moves the checkpoint forward. It returns the slot the
// code belongs to.
func (d *Door) Check(codeHex string, now time.Time) (int, error) {
	if now.Before(d.opens) {
		return -1, ErrNotOpen
	}
	cur := d.SlotAt(now)
	if cur < 0 {
		return -1, ErrClosed
	}
	code, err := hex.DecodeString(codeHex)
	if err != nil || len(code) != CodeBytes {
		return -1, ErrBadCode
	}
	for _, j := range []int{cur, cur - 1, cur + 1} {
		if j < 0 || j >= d.slots {
			continue
		}
		switch {
		case j >= d.lastIdx:
			if equal(Hash(code, j-d.lastIdx), d.lastCode) {
				d.lastIdx, d.lastCode = j, code
				return j, nil
			}
		case j == d.lastIdx-1:
			// grace: the code shown just before the checkpoint
			if equal(Hash(d.lastCode, 1), code) {
				return j, nil
			}
		}
	}
	return -1, ErrBadCode
}

// Hash applies the chain step n times.
func Hash(b []byte, n int) []byte {
	for i := 0; i < n; i++ {
		sum := sha256.Sum256(b)
		b = sum[:CodeBytes]
	}
	return b
}

// CodeAt returns the code for slot i of a door built from seed, for door
// screens and tests. The seed never goes on chain.
func CodeAt(seed []byte, slots, i int) string {
	return hex.EncodeToString(Hash(seed, slots-1-i))
}

// Anchor returns the anchor of a door built from seed.
func Anchor(seed []byte, slots int) string {
	return hex.EncodeToString(Hash(seed, slots))
}

func equal(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
