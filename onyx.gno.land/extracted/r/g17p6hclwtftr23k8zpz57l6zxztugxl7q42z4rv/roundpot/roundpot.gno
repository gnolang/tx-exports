// Package roundpot is RoundPot: chip in for a round of drinks.
//
// A round is a threshold pot with a last-call deadline. Anyone can open a
// round with a title, a target in ugnot, a duration in minutes, and a payee
// (the barkeep). Anyone can contribute ugnot. The moment the pot reaches the
// target, the whole pot is paid to the payee. If last call passes without
// reaching the target, anyone can trigger refunds and every contributor gets
// their contribution back. The creator can cancel a round only while it has
// no contributions.
//
// This is an assurance contract, not a rotating savings circle and not an
// escrow tab: contributions are open amounts from anyone, there is no fixed
// per-member share, no rotation, and no bidding.
package roundpot

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// Denom is the only coin this realm accepts.
const denom = "ugnot"

// One GNOT in ugnot.
const oneGNOT = 1000000

// Round statuses.
const (
	statusOpen      = "open"
	statusPaid      = "paid"
	statusRefunded  = "refunded"
	statusCancelled = "cancelled"
)

// Limits.
const (
	minTarget   = oneGNOT       // 1 GNOT
	maxTarget   = 1000000000000 // 1,000,000 GNOT
	maxDuration = 43200         // 30 days, in minutes
	maxTitleLen = 64
	minTitleLen = 1
)

// contribution is one contributor's total in a round.
type contribution struct {
	addr   address
	amount int64
}

// round is one pot.
type round struct {
	id       int
	title    string
	creator  address
	payee    address
	target   int64
	raised   int64
	deadline int64 // unix seconds; last call
	status   string
	contribs []contribution
}

// rounds holds every round, in creation order. The id is its index.
var rounds []round

// roundIndex returns the slice index of the round with the given id,
// or -1 when there is no such round.
func roundIndex(id int) int {
	if id < 0 || id >= len(rounds) {
		return -1
	}
	return id
}

// contributionOf returns how much addr has put into r.
func contributionOf(r round, addr address) int64 {
	for _, c := range r.contribs {
		if c.addr == addr {
			return c.amount
		}
	}
	return 0
}

// addContribution records amount from addr into r, merging with an
// earlier contribution from the same address.
func addContribution(r *round, addr address, amount int64) {
	for i := range r.contribs {
		if r.contribs[i].addr == addr {
			r.contribs[i].amount += amount
			return
		}
	}
	r.contribs = append(r.contribs, contribution{addr: addr, amount: amount})
}

// validTitle allows letters, digits, spaces and a small safe punctuation
// set. Titles are rendered raw into the gnoweb markdown page, so anything
// that could break out of plain text is rejected at creation instead of
// sanitised at render time.
func validTitle(title string) bool {
	if len(title) < minTitleLen || len(title) > maxTitleLen {
		return false
	}
	for _, ch := range title {
		switch {
		case ch >= 'a' && ch <= 'z',
			ch >= 'A' && ch <= 'Z',
			ch >= '0' && ch <= '9',
			ch == ' ', ch == '.', ch == ',', ch == '!',
			ch == '?', ch == '&', ch == '-', ch == '\'':
			continue
		default:
			return false
		}
	}
	return true
}

// formatGNOT renders an ugnot amount as "1.5 GNOT".
func formatGNOT(ugnot int64) string {
	whole := ugnot / oneGNOT
	frac := ugnot % oneGNOT
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	for len(fracStr) > 0 && fracStr[len(fracStr)-1] == '0' {
		fracStr = fracStr[:len(fracStr)-1]
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

// CreateRound opens a new round. The caller is the creator. The payee
// receives the pot when the target is reached. durationMinutes counts
// from now; 0 means last call is immediate (useful for testing refunds).
// Returns the round id.
func CreateRound(cur realm, title string, target int64, durationMinutes int64, payee address) int {
	// Caller guard: direct user calls only. Together with the
	// OriginSend amount check in Contribute this keeps the payment
	// proof honest: the send envelope is guaranteed to have landed
	// at this realm. See docs/resources/effective-gno.md
	// "Verifying inbound Coin payments".
	if !cur.Previous().IsUserCall() {
		panic("CreateRound: must be called directly by a user")
	}
	creator := cur.Previous().Address()
	if !validTitle(title) {
		panic("CreateRound: title must be 1-64 chars of letters, digits, spaces and .,!?&-'")
	}
	if target < minTarget {
		panic("CreateRound: target must be at least 1 GNOT (1000000 ugnot)")
	}
	if target > maxTarget {
		panic("CreateRound: target too large")
	}
	if durationMinutes < 0 || durationMinutes > maxDuration {
		panic("CreateRound: duration must be 0-43200 minutes")
	}
	if payee.String() == "" {
		panic("CreateRound: payee address required")
	}
	id := len(rounds)
	rounds = append(rounds, round{
		id:       id,
		title:    title,
		creator:  creator,
		payee:    payee,
		target:   target,
		raised:   0,
		deadline: time.Now().Unix() + durationMinutes*60,
		status:   statusOpen,
	})
	return id
}

// Contribute sends ugnot into an open round. Attach the coins with the
// call (-send). When the pot reaches the target the whole pot is paid to
// the payee immediately and the round closes as paid.
func Contribute(cur realm, id int) string {
	if !cur.Previous().IsUserCall() {
		panic("Contribute: must be called directly by a user")
	}
	caller := cur.Previous().Address()
	// OriginSend is trustworthy here only because of the IsUserCall
	// guard above: for a pure EOA call the send envelope has landed
	// at this realm's address.
	sent := unsafe.OriginSend().AmountOf(denom)
	if sent <= 0 {
		panic("Contribute: send some ugnot with the call")
	}
	i := roundIndex(id)
	if i < 0 {
		panic("Contribute: unknown round")
	}
	r := &rounds[i]
	if r.status != statusOpen {
		panic("Contribute: round is not open")
	}
	if time.Now().Unix() >= r.deadline {
		panic("Contribute: round has passed last call")
	}
	addContribution(r, caller, sent)
	r.raised += sent
	if r.raised >= r.target {
		bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bk.SendCoins(cur.Address(), r.payee, chain.Coins{{denom, r.raised}})
		r.status = statusPaid
		return "paid: round reached its target, pot sent to the payee"
	}
	return "contributed"
}

// Refund pays every contributor back after last call, when the round never
// reached its target. Anyone may call it.
func Refund(cur realm, id int) string {
	if !cur.Previous().IsUserCall() {
		panic("Refund: must be called directly by a user")
	}
	i := roundIndex(id)
	if i < 0 {
		panic("Refund: unknown round")
	}
	r := &rounds[i]
	if r.status != statusOpen {
		panic("Refund: round is not open")
	}
	if time.Now().Unix() < r.deadline {
		panic("Refund: round has not reached last call yet")
	}
	if r.raised >= r.target {
		panic("Refund: round reached its target, nothing to refund")
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for _, c := range r.contribs {
		bk.SendCoins(cur.Address(), c.addr, chain.Coins{{denom, c.amount}})
	}
	r.status = statusRefunded
	return "refunded"
}

// Cancel closes an empty round. Only the creator may cancel, and only
// while nobody has contributed.
func Cancel(cur realm, id int) string {
	if !cur.Previous().IsUserCall() {
		panic("Cancel: must be called directly by a user")
	}
	caller := cur.Previous().Address()
	i := roundIndex(id)
	if i < 0 {
		panic("Cancel: unknown round")
	}
	r := &rounds[i]
	if r.creator != caller {
		panic("Cancel: only the creator can cancel")
	}
	if r.status != statusOpen {
		panic("Cancel: round is not open")
	}
	if r.raised > 0 {
		panic("Cancel: round already has contributions; wait for last call to refund")
	}
	r.status = statusCancelled
	return "cancelled"
}

// RoundCount returns how many rounds exist.
func RoundCount() int {
	return len(rounds)
}

// StatusOf returns the status of a round ("open", "paid", "refunded",
// "cancelled"), or "unknown" when there is no such round.
func StatusOf(id int) string {
	i := roundIndex(id)
	if i < 0 {
		return "unknown"
	}
	return rounds[i].status
}

// ContributionOf returns how much addr has put into the round, or 0.
func ContributionOf(id int, addr address) int64 {
	i := roundIndex(id)
	if i < 0 {
		return 0
	}
	return contributionOf(rounds[i], addr)
}

// RoundInfo returns a one-line machine-readable summary of a round.
func RoundInfo(id int) string {
	i := roundIndex(id)
	if i < 0 {
		return "unknown round"
	}
	r := rounds[i]
	return "round " + strconv.Itoa(r.id) + ": " + r.title +
		" | status " + r.status +
		" | raised " + formatGNOT(r.raised) + " of " + formatGNOT(r.target) +
		" | payee " + r.payee.String() +
		" | deadline (unix) " + strconv.FormatInt(r.deadline, 10)
}

// Render serves the gnoweb pages: "" lists all rounds,
// "round/<id>" shows one round in detail.
func Render(cur realm, path string) string {
	// Single-denom read: GetCoin, not GetCoins, so a stranger cannot
	// inflate the read cost by sending this realm a new denom.
	bal := banker.NewReadonlyBanker().GetCoin(cur.Address(), denom)
	res := "# RoundPot — chip in for a round\n\n"
	res += "Realm balance: " + formatGNOT(bal) + "\n\n"
	if path == "" {
		res += "## Rounds\n\n"
		if len(rounds) == 0 {
			res += "No rounds yet. Create one with CreateRound.\n"
			return res
		}
		for _, r := range rounds {
			res += "* round " + strconv.Itoa(r.id) + " — " + r.title +
				" — " + r.status +
				" — " + formatGNOT(r.raised) + " / " + formatGNOT(r.target) + "\n"
		}
		return res
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "round" {
		id, err := strconv.Atoi(parts[1])
		if err != nil || id < 0 || id >= len(rounds) {
			return res + "Round not found.\n"
		}
		r := rounds[id]
		res += "## Round " + strconv.Itoa(r.id) + ": " + r.title + "\n\n"
		res += "Status: " + r.status + "\n\n"
		res += "Raised: " + formatGNOT(r.raised) + " of target " + formatGNOT(r.target) + "\n\n"
		res += "Payee: " + r.payee.String() + "\n\n"
		res += "Creator: " + r.creator.String() + "\n\n"
		res += "Contributors: " + strconv.Itoa(len(r.contribs)) + "\n"
		return res
	}
	return res + "Unknown page.\n"
}
