package pickproof

import (
	"chain"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1v4v3y2zv9dj4vn7m3ye89gpksll63263fwm28z/fairdraw/v0"
	"gno.land/r/g1v4v3y2zv9dj4vn7m3ye89gpksll63263fwm28z/drand/v0"
)

// CreateRound opens a new round and returns its id. Registration opens now.
// Durations are in minutes. deposit is in ugnot (1 GNOT = 1,000,000 ugnot)
// and may be zero. minEntries may be zero (no minimum).
func CreateRound(cur realm, title, description, category, eligibility string,
	slots, minEntries int, deposit int64, regMinutes, claimMinutes int) string {
	title = clean(title, MaxTitleLen)
	description = clean(description, MaxDescLen)
	category = clean(category, MaxCategoryLen)
	eligibility = clean(eligibility, MaxEligLen)
	if title == "" {
		panic("title is required")
	}
	if slots < 1 || slots > MaxSlots {
		panic("slots must be between 1 and " + strconv.Itoa(MaxSlots))
	}
	if minEntries < 0 || minEntries > MaxEntries {
		panic("minimum entries must be between 0 and " + strconv.Itoa(MaxEntries))
	}
	if deposit < 0 || deposit > MaxDeposit {
		panic("deposit must be between 0 and 1000000 GNOT")
	}
	if regMinutes < 1 || regMinutes > MaxRegMinutes {
		panic("registration must last between 1 minute and 30 days")
	}
	if claimMinutes < 1 || claimMinutes > MaxClaimMinutes {
		panic("claim window must last between 1 minute and 7 days")
	}

	now := time.Now().Unix()
	lastID++
	id := strconv.Itoa(lastID)
	r := &Round{
		ID:          id,
		Organiser:   cur.Previous().Address(),
		Title:       title,
		Description: description,
		Category:    category,
		Eligibility: eligibility,
		Slots:       slots,
		MinEntries:  minEntries,
		Deposit:     deposit,
		CreatedAt:   now,
		RegEnd:      now + int64(regMinutes)*60,
		ClaimWindow: int64(claimMinutes) * 60,
		State:       StateRegistrationOpen,
	}
	rounds.Set(key(id), r)
	chain.Emit("RoundCreated", "id", id, "organiser", r.Organiser.String())
	return id
}

// Close freezes the entry list once registration time is over. Anyone can
// call it. With more entries than slots it requests drand randomness; with
// entries <= slots everyone is offered a slot; below the minimum the round is
// cancelled and every deposit is refunded.
func Close(cur realm, id string) {
	r := mustGet(id)
	if r.State != StateRegistrationOpen {
		panic("round is not open")
	}
	now := time.Now().Unix()
	if now < r.RegEnd {
		panic("registration is still open")
	}

	// Freeze: the commitment covers the list exactly as it stands now.
	h := fairdraw.EntriesHash(entryStrings(r.Entries))
	r.EntriesHash = hex.EncodeToString(h[:])
	r.ClosedAt = now

	n := len(r.Entries)
	if n == 0 || n < r.MinEntries {
		r.CancelReason = "not enough entries (" + strconv.Itoa(n) + " of minimum " + strconv.Itoa(r.MinEntries) + ")"
		if n == 0 {
			r.CancelReason = "no entries"
		}
		cancel(r, now)
		return
	}
	if n <= r.Slots {
		r.NeedsDraw = false
		r.Order = make([]address, n)
		copy(r.Order, r.Entries) // everyone is offered, in registration order
		transition(r, StateClaiming)
		startClaims(r, now)
		chain.Emit("Closed", "id", id, "draw", "not needed")
		return
	}

	// Inputs are frozen above; only now ask for randomness.
	r.NeedsDraw = true
	r.RequestID = drand.RequestAfter(cross(cur), now+RandomnessDelay)
	r.DrandRound, _ = drand.Status(r.RequestID)
	transition(r, StateAwaitingRandomness)
	chain.Emit("Closed", "id", id, "drandRound", strconv.FormatUint(r.DrandRound, 10))
}

func cancel(r *Round, now int64) {
	transition(r, StateCancelled)
	r.refundAll = true
	r.FinishedAt = now
	chain.Emit("Cancelled", "id", r.ID, "reason", r.CancelReason)
}

func mustGet(id string) *Round {
	v := rounds.Get(key(id))
	if v == nil {
		panic("unknown round " + id)
	}
	return v.(*Round)
}

func validID(id string) bool {
	n, err := strconv.Atoi(id)
	return err == nil && n >= 1
}

// key pads ids so the tree iterates in numeric order.
func key(id string) string {
	if !validID(id) {
		panic("bad round id")
	}
	n, _ := strconv.Atoi(id)
	s := strconv.Itoa(n)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func entryStrings(list []address) []string {
	out := make([]string, len(list))
	for i, a := range list {
		out[i] = a.String()
	}
	return out
}

// clean strips characters that would break Markdown rendering and trims to
// limit runes.
func clean(s string, limit int) string {
	s = strings.TrimSpace(s)
	s = strings.NewReplacer("\n", " ", "\r", " ", "|", "/", "<", "", ">", "", "[", "(", "]", ")", "`", "'").Replace(s)
	rs := []rune(s)
	if len(rs) > limit {
		rs = rs[:limit]
	}
	return string(rs)
}
