// Package gild is a paid task board.
//
// A poster locks a reward in this realm when posting a task. One doer takes
// the task and sends a link to the work. The poster approves and the realm
// pays the doer. These rules protect both sides:
//
//   - If the poster stays silent for ReviewWindow after the work is sent,
//     the doer can claim the reward.
//   - If nobody takes the task, or the doer never sends work before the
//     deadline, the poster gets the reward back.
//   - If the work is not what was asked, the poster can Dispute it instead of
//     paying in full (new in v2, see below).
//
// v2 closes two gaps in v1:
//
//   - Disputes. In v1 a poster could never refuse sent work, so a doer could
//     send junk and claim after silence. In v2 a poster can name an Arbiter
//     when posting; the arbiter decides any dispute by choosing the doer's
//     share (0-100%). With no arbiter, the poster must first ask for changes
//     once; if the second submission is still disputed, the reward is split
//     50/50. Neither side gains from bad faith, and every dispute is counted
//     on both public profiles.
//   - A verified record. Completed still counts every paid task, but gating
//     uses Verified: the number of distinct posters who paid an address at
//     least MinVerifiedReward, where the two addresses never paid each other
//     the other way. Farming it takes many funded wallets instead of one
//     extra wallet. It raises the cost of fake history; it is not proof of
//     identity.
//
// Every full payout is written to a public work record (see
// p/thesithunyein/rep), which other realms can read.
package gild

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/g1jw2yrfqnd4fp90qadw88pnjgpden4vgagjvpe6/rep/v0"
	legacy "gno.land/r/g1jw2yrfqnd4fp90qadw88pnjgpden4vgagjvpe6/gild/v1"
)

// Rules. They are constants so anyone can read them in the source.
const (
	Denom                   = "ugnot"
	MinReward         int64 = 1_000_000             // 1 GNOT
	MaxReward         int64 = 1_000_000_000_000_000 // 1 billion GNOT, a sanity cap
	MinVerifiedReward int64 = 5_000_000             // 5 GNOT: smaller payouts do not count toward Verified
	ReviewWindow            = 7 * 24 * time.Hour    // poster's time to answer sent work
	ChangesExtension        = 3 * 24 * time.Hour    // minimum time a doer gets after changes are asked
	ArbiterWindow           = 14 * 24 * time.Hour   // arbiter's time to decide; then it splits 50/50
	NoArbiterSplit          = 50                    // doer's share (%) when a dispute has no arbiter
	MinDeadline             = time.Hour
	MaxDeadline             = 90 * 24 * time.Hour

	MinTitle   = 3
	MaxTitle   = 120
	MaxDetails = 4000
	MaxDone    = 1000
	MaxURL     = 300
	MaxNote    = 1000
	MaxPage    = 50
	MaxMinDone = 100 // the highest experience a task can require
)

// Status is where a task is in its life.
type Status int

const (
	StatusOpen     Status = iota // reward locked, waiting for a doer
	StatusTaken                  // a doer is working on it
	StatusInReview               // work sent, waiting for the poster
	StatusPaid                   // reward paid to the doer in full
	StatusRefunded               // reward returned to the poster in full
	StatusDisputed               // the poster disputed the work; waiting for the arbiter
	StatusSplit                  // a dispute ended with the reward split between both
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusTaken:
		return "taken"
	case StatusInReview:
		return "in_review"
	case StatusPaid:
		return "paid"
	case StatusRefunded:
		return "refunded"
	case StatusDisputed:
		return "disputed"
	case StatusSplit:
		return "split"
	}
	return "unknown"
}

// Categories a task can have.
var categories = []string{"code", "docs", "design", "testing", "translation", "other"}

// Task is one posted piece of work.
type Task struct {
	ID       seqid.ID
	Title    string
	Details  string
	Done     string // what "done" looks like
	Category string
	Poster   address
	Doer     address
	Reward   int64 // in Denom
	Status   Status

	CreatedAt   time.Time
	Deadline    time.Time // a doer must send work before this
	TakenAt     time.Time
	SubmittedAt time.Time
	ClosedAt    time.Time

	MinDone int     // distinct verified posters the doer must already have; 0 means anyone
	Invite  address // if set, only this address can take the task
	Arbiter address // if set, this address decides disputes

	WorkURL      string
	ChangesAsked bool
	ChangesNote  string

	DisputedAt    time.Time
	DisputeReason string
	DoerShare     int // percent of the reward the doer got after a dispute

	// How the task closed: "approval", "silence", "arbiter",
	// "no_arbiter" or "arbiter_timeout".
	PaidBy string
}

// DisputeStats counts disputes on one address. They are public so both
// sides can see who disputes often and whose work is often disputed.
type DisputeStats struct {
	Raised   int // disputes this address raised as a poster
	Received int // disputes raised against this address's work
	Decided  int // disputes this address decided as an arbiter
}

var (
	tasks     avl.Tree // id key -> *Task, every task
	openTasks avl.Tree // id key -> *Task, only open tasks
	byPoster  avl.Tree // address -> *avl.Tree of id key -> *Task
	byDoer    avl.Tree // address -> *avl.Tree of id key -> *Task
	byInvite  avl.Tree // address -> *avl.Tree of id key -> *Task, direct offers
	byArbiter avl.Tree // address -> *avl.Tree of id key -> *Task
	nextID    seqid.ID
	book      = rep.NewBook(20)

	verifiedBy avl.Tree // doer address -> *avl.Tree of poster address -> true
	paidPairs  avl.Tree // "poster/doer" -> true, every full payout on this board
	disputes   avl.Tree // address -> *DisputeStats

	lockedTotal int64 // rewards currently held by this realm
	paidTotal   int64 // rewards paid to doers, including their share of splits

	webPath string // this realm's gnoweb path, e.g. "/r/thesithunyein/gild/v2"
)

func init(cur realm) {
	webPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// Post creates a task and locks the coins sent with the call as its reward.
// It must be called directly by a user (maketx call) with exactly one coin of
// Denom attached. deadline is a Unix time in seconds.
//
// minDone is how many distinct verified posters a doer must already have
// (0 = anyone). invite is an address the task is offered to, or "" for an
// open task. arbiter is an address that decides disputes, or "" for the
// no-arbiter rule (changes first, then a 50/50 split).
func Post(cur realm, title, details, done, category string, deadline int64, minDone int, invite, arbiter string) int64 {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrUserCallOnly)
	}
	reward := rewardFrom(unsafe.OriginSend())
	poster := prev.Address()

	title = trimSpace(title)
	details = trimSpace(details)
	done = trimSpace(done)
	checkText(title, MinTitle, MaxTitle, ErrTitle)
	checkText(details, 0, MaxDetails, ErrDetails)
	checkText(done, 0, MaxDone, ErrDone)
	if !isCategory(category) {
		panic(ErrCategory)
	}

	if minDone < 0 || minDone > MaxMinDone {
		panic(ErrMinDone)
	}
	inv := optionalAddress(invite, ErrInvite)
	if inv != "" && inv == poster {
		panic(ErrInviteSelf)
	}
	arb := optionalAddress(arbiter, ErrArbiter)
	if arb != "" {
		if arb == poster {
			panic(ErrArbiterSelf)
		}
		if arb == inv {
			panic(ErrArbiterInvite)
		}
	}

	now := time.Now()
	dl := time.Unix(deadline, 0)
	if dl.Before(now.Add(MinDeadline)) || dl.After(now.Add(MaxDeadline)) {
		panic(ErrDeadline)
	}

	t := &Task{
		ID:        nextID.Next(),
		Title:     title,
		Details:   details,
		Done:      done,
		Category:  category,
		Poster:    poster,
		Reward:    reward,
		Status:    StatusOpen,
		CreatedAt: now,
		Deadline:  dl,
		MinDone:   minDone,
		Invite:    inv,
		Arbiter:   arb,
	}
	key := t.ID.Binary()
	tasks.Set(key, t)
	openTasks.Set(key, t)
	index(&byPoster, t.Poster, key, t)
	if inv != "" {
		index(&byInvite, inv, key, t)
	}
	if arb != "" {
		index(&byArbiter, arb, key, t)
	}
	lockedTotal += reward
	return int64(t.ID)
}

// Take assigns an open task to the caller. The poster and the arbiter cannot
// take the task, and nobody can take it after its deadline. A direct offer
// can only be taken by the invited address, and a gated task only by someone
// whose Verified count meets its MinDone.
func Take(cur realm, id int64) {
	caller := cur.Previous().Address()
	t := mustGet(id)
	if t.Status != StatusOpen {
		panic(ErrNotOpen)
	}
	if caller == t.Poster {
		panic(ErrOwnTask)
	}
	if t.Arbiter != "" && caller == t.Arbiter {
		panic(ErrArbiterTake)
	}
	now := time.Now()
	if !now.Before(t.Deadline) {
		panic(ErrPastDeadline)
	}
	if t.Invite != "" && caller != t.Invite {
		panic(ErrInviteOnly)
	}
	if t.MinDone > 0 && !HasVerified(caller, t.MinDone) {
		panic(ErrNeedRecord)
	}
	t.Doer = caller
	t.Status = StatusTaken
	t.TakenAt = now
	key := t.ID.Binary()
	openTasks.Remove(key)
	index(&byDoer, caller, key, t)
}

// Release gives a taken task back so someone else can take it. Only the doer
// can call it, and only before work is sent. Any change request is cleared,
// so the next doer starts fresh.
func Release(cur realm, id int64) {
	caller := cur.Previous().Address()
	t := mustGet(id)
	if caller != t.Doer {
		panic(ErrNotDoer)
	}
	if t.Status != StatusTaken {
		panic(ErrNotTaken)
	}
	key := t.ID.Binary()
	unindex(&byDoer, t.Doer, key)
	t.Doer = ""
	t.TakenAt = time.Time{}
	t.WorkURL = ""
	t.ChangesAsked = false
	t.ChangesNote = ""
	t.Status = StatusOpen
	openTasks.Set(key, t)
}

// Submit sends a link to the finished work. Only the doer can call it, and
// only while the task is taken.
func Submit(cur realm, id int64, workURL string) {
	caller := cur.Previous().Address()
	t := mustGet(id)
	if caller != t.Doer {
		panic(ErrNotDoer)
	}
	if t.Status != StatusTaken {
		panic(ErrNotTaken)
	}
	workURL = trimSpace(workURL)
	if !isWorkURL(workURL) {
		panic(ErrURL)
	}
	t.WorkURL = workURL
	t.SubmittedAt = time.Now()
	t.Status = StatusInReview
}

// Approve pays the doer. Only the poster can call it, and only after work
// was sent.
func Approve(cur realm, id int64) {
	caller := cur.Previous().Address()
	t := mustGet(id)
	if caller != t.Poster {
		panic(ErrNotPoster)
	}
	if t.Status != StatusInReview {
		panic(ErrNotInReview)
	}
	pay(t, cur, "approval")
}

// RequestChanges sends the task back to the doer once. The doer gets at least
// ChangesExtension from now before the poster can take the reward back.
func RequestChanges(cur realm, id int64, note string) {
	caller := cur.Previous().Address()
	t := mustGet(id)
	if caller != t.Poster {
		panic(ErrNotPoster)
	}
	if t.Status != StatusInReview {
		panic(ErrNotInReview)
	}
	if t.ChangesAsked {
		panic(ErrChangesUsed)
	}
	note = trimSpace(note)
	checkText(note, 1, MaxNote, ErrNote)

	t.ChangesAsked = true
	t.ChangesNote = note
	t.Status = StatusTaken
	t.SubmittedAt = time.Time{}
	if floor := time.Now().Add(ChangesExtension); t.Deadline.Before(floor) {
		t.Deadline = floor
	}
}

// ClaimAfterSilence pays the doer when the poster has not answered within
// ReviewWindow of the work being sent.
func ClaimAfterSilence(cur realm, id int64) {
	caller := cur.Previous().Address()
	t := mustGet(id)
	if caller != t.Doer {
		panic(ErrNotDoer)
	}
	if t.Status != StatusInReview {
		panic(ErrNotInReview)
	}
	if time.Now().Before(t.SubmittedAt.Add(ReviewWindow)) {
		panic(ErrTooEarly)
	}
	pay(t, cur, "silence")
}

// Dispute is the poster's answer to work that is not what was asked. It works
// only while the task is in review and before the doer can claim after
// silence, so a poster cannot wait out the window and then dispute.
//
//   - With an arbiter, the task waits for the arbiter to Resolve it.
//   - Without one, the poster must have asked for changes first, so the doer
//     always gets one chance to fix the work. The reward is then split
//     NoArbiterSplit/100 at once.
//
// Every dispute is counted on the public profiles of both the poster and the
// doer.
func Dispute(cur realm, id int64, reason string) {
	caller := cur.Previous().Address()
	t := mustGet(id)
	if caller != t.Poster {
		panic(ErrNotPoster)
	}
	if t.Status != StatusInReview {
		panic(ErrNotInReview)
	}
	if !time.Now().Before(t.SubmittedAt.Add(ReviewWindow)) {
		panic(ErrReviewEnded)
	}
	if t.Arbiter == "" && !t.ChangesAsked {
		panic(ErrChangesFirst)
	}
	reason = trimSpace(reason)
	checkText(reason, 1, MaxNote, ErrReason)

	t.DisputeReason = reason
	t.DisputedAt = time.Now()
	stats(t.Poster).Raised++
	stats(t.Doer).Received++

	if t.Arbiter == "" {
		settle(t, NoArbiterSplit, "no_arbiter", cur)
		return
	}
	t.Status = StatusDisputed
}

// Resolve ends a dispute. Only the task's arbiter can call it. doerShare is
// the percent of the reward the doer gets (0 to 100); the poster gets the
// rest. 100 counts as a full payout on the work record.
func Resolve(cur realm, id int64, doerShare int) {
	caller := cur.Previous().Address()
	t := mustGet(id)
	if t.Arbiter == "" || caller != t.Arbiter {
		panic(ErrNotArbiter)
	}
	if t.Status != StatusDisputed {
		panic(ErrNotDisputed)
	}
	if doerShare < 0 || doerShare > 100 {
		panic(ErrShare)
	}
	stats(t.Arbiter).Decided++
	settle(t, doerShare, "arbiter", cur)
}

// SettleStale splits a dispute NoArbiterSplit/100 when the arbiter has not
// decided within ArbiterWindow. The poster or the doer can call it, so an
// absent arbiter can never lock the reward forever.
func SettleStale(cur realm, id int64) {
	caller := cur.Previous().Address()
	t := mustGet(id)
	if caller != t.Poster && caller != t.Doer {
		panic(ErrNotParty)
	}
	if t.Status != StatusDisputed {
		panic(ErrNotDisputed)
	}
	if time.Now().Before(t.DisputedAt.Add(ArbiterWindow)) {
		panic(ErrArbiterHasTime)
	}
	settle(t, NoArbiterSplit, "arbiter_timeout", cur)
}

// Cancel returns the reward to the poster. It works while the task is open,
// or when a doer took it but sent no work before the deadline. It never works
// once work has been sent, so a poster cannot cancel to avoid paying.
func Cancel(cur realm, id int64) {
	caller := cur.Previous().Address()
	t := mustGet(id)
	if caller != t.Poster {
		panic(ErrNotPoster)
	}
	switch t.Status {
	case StatusOpen:
		openTasks.Remove(t.ID.Binary())
	case StatusTaken:
		if time.Now().Before(t.Deadline) {
			panic(ErrDoerHasTime)
		}
	default:
		panic(ErrCannotCancel)
	}
	refund(t, cur)
}

// ---- The work record ----

// Completed returns how many tasks addr finished and was paid for in full on
// Gild, across every board (v0, v1, v2). It counts everything, so do not use
// it alone to gate anything valuable: use Verified.
func Completed(addr address) int { return legacy.Completed(addr) + book.Completed(addr) }

// Earned returns the total paid to addr on Gild across every board, in Denom.
func Earned(addr address) int64 { return legacy.Earned(addr) + book.Earned(addr) }

// HasCompleted reports whether addr finished at least n tasks on Gild.
func HasCompleted(addr address, n int) bool { return n <= 0 || Completed(addr) >= n }

// Verified returns how many distinct posters paid addr in full on this board
// for a task worth at least MinVerifiedReward, leaving out any poster that
// addr had already paid the other way. Gated tasks use it.
func Verified(addr address) int {
	if v := verifiedBy.Get(addr.String()); v != nil {
		return v.(*avl.Tree).Size()
	}
	return 0
}

// HasVerified reports whether Verified(addr) is at least n. Other realms can
// call it to gate features by work that is costly to fake.
func HasVerified(addr address, n int) bool { return n <= 0 || Verified(addr) >= n }

// Disputes returns the dispute counts of addr on this board.
func Disputes(addr address) DisputeStats {
	if v := disputes.Get(addr.String()); v != nil {
		return *v.(*DisputeStats)
	}
	return DisputeStats{}
}

// ---- Money ----

// pay marks the task paid in full, records it, then sends the reward. State
// changes come before the transfer.
func pay(t *Task, rlm realm, by string) {
	now := time.Now()
	t.Status = StatusPaid
	t.ClosedAt = now
	t.PaidBy = by
	if !t.DisputedAt.IsZero() {
		t.DoerShare = 100
	}
	lockedTotal -= t.Reward
	paidTotal += t.Reward
	book.Add(rep.Record{
		TaskID: idStr(t.ID),
		Title:  t.Title,
		Poster: t.Poster,
		Doer:   t.Doer,
		Amount: t.Reward,
		Denom:  Denom,
		At:     now,
	})
	verify(t)
	send(t.Doer, t.Reward, rlm)
}

// refund marks the task refunded and returns the whole reward to the poster.
func refund(t *Task, rlm realm) {
	t.Status = StatusRefunded
	t.ClosedAt = time.Now()
	lockedTotal -= t.Reward
	send(t.Poster, t.Reward, rlm)
}

// settle ends a dispute with doerShare percent to the doer and the rest to
// the poster. 100 is a full payout and 0 a full refund; anything between is a
// split, which pays both and does not count on the work record.
func settle(t *Task, doerShare int, by string, rlm realm) {
	t.DoerShare = doerShare
	switch doerShare {
	case 100:
		pay(t, rlm, by)
		return
	case 0:
		t.PaidBy = by
		refund(t, rlm)
		return
	}
	// Split without overflow: MaxReward * 100 does not fit in an int64.
	share := int64(doerShare)
	toDoer := t.Reward/100*share + t.Reward%100*share/100
	toPoster := t.Reward - toDoer
	t.Status = StatusSplit
	t.ClosedAt = time.Now()
	t.PaidBy = by
	lockedTotal -= t.Reward
	paidTotal += toDoer
	send(t.Doer, toDoer, rlm)
	send(t.Poster, toPoster, rlm)
}

// verify adds the poster to the doer's verified set when the payout is big
// enough and the two addresses have not paid each other the other way.
func verify(t *Task) {
	pairs := t.Poster.String() + "/" + t.Doer.String()
	reverse := t.Doer.String() + "/" + t.Poster.String()
	reciprocal := paidPairs.Has(reverse)
	paidPairs.Set(pairs, true)
	if t.Reward < MinVerifiedReward || reciprocal {
		return
	}
	var set *avl.Tree
	if v := verifiedBy.Get(t.Doer.String()); v != nil {
		set = v.(*avl.Tree)
	} else {
		set = avl.NewTree()
		verifiedBy.Set(t.Doer.String(), set)
	}
	set.Set(t.Poster.String(), true)
}

// send pays amount from this realm to addr. rlm must be the live realm handle.
func send(to address, amount int64, rlm realm) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, rlm)
	b.SendCoins(rlm.Address(), to, chain.Coins{{Denom, amount}})
}

func rewardFrom(sent chain.Coins) int64 {
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic(ErrReward)
	}
	amount := sent[0].Amount
	if amount < MinReward || amount > MaxReward {
		panic(ErrRewardRange)
	}
	return amount
}

// ---- Helpers ----

// optionalAddress trims s and returns "" for an empty string, or the address
// if it is valid. It panics with msg otherwise.
func optionalAddress(s, msg string) address {
	s = trimSpace(s)
	if s == "" {
		return ""
	}
	a := address(s)
	if !a.IsValid() {
		panic(msg)
	}
	return a
}

func stats(addr address) *DisputeStats {
	if v := disputes.Get(addr.String()); v != nil {
		return v.(*DisputeStats)
	}
	s := &DisputeStats{}
	disputes.Set(addr.String(), s)
	return s
}

// idStr is the public form of a task id, e.g. "12".
func idStr(id seqid.ID) string { return strconv.FormatInt(int64(id), 10) }

func mustGet(id int64) *Task {
	if id < 1 {
		panic(ErrNotFound)
	}
	v := tasks.Get(seqid.ID(id).Binary())
	if v == nil {
		panic(ErrNotFound)
	}
	return v.(*Task)
}

func index(tree *avl.Tree, addr address, key string, t *Task) {
	var sub *avl.Tree
	if v := tree.Get(addr.String()); v != nil {
		sub = v.(*avl.Tree)
	} else {
		sub = avl.NewTree()
		tree.Set(addr.String(), sub)
	}
	sub.Set(key, t)
}

func unindex(tree *avl.Tree, addr address, key string) {
	v := tree.Get(addr.String())
	if v == nil {
		return
	}
	sub := v.(*avl.Tree)
	sub.Remove(key)
	if sub.Size() == 0 {
		tree.Remove(addr.String())
	}
}

func isCategory(c string) bool {
	for _, k := range categories {
		if c == k {
			return true
		}
	}
	return false
}
