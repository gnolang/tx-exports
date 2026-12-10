// Package dontbreakit keeps streaks that belong to two people.
//
// Pick a habit and invite a friend. Every day (UTC) you both check in and confirm
// each other. If either of you misses a day, you both lose the streak.
//
// The realm has no owner: nobody can edit a streak or stop the app.
package dontbreakit

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	maxHabit = 60
	maxNote  = 140
)

var (
	home   string   // this realm's path on gnoweb
	count  int      // number of pacts ever made
	pacts  avl.Tree // padded id -> *Pact
	byUser avl.Tree // address + "/" + padded id -> *Pact
)

func init(cur realm) {
	home = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// NewPact invites a friend to share a habit and returns the pact's id.
func NewPact(cur realm, friend address, habit string) int {
	me := caller(cur)
	if !friend.IsValid() {
		panic("that friend address is not valid")
	}
	if friend == me {
		panic("a pact needs two different people")
	}
	habit = clean(habit, maxHabit, "the habit")
	count++
	p := &Pact{ID: count, Habit: habit, A: me, B: friend, Status: Waiting}
	pacts.Set(key(count), p)
	byUser.Set(me.String()+"/"+key(count), p)
	byUser.Set(friend.String()+"/"+key(count), p)
	emit("PactCreated", p, me)
	return count
}

// Accept starts a pact you were invited to.
func Accept(cur realm, id int) {
	me := caller(cur)
	p := mustGet(id)
	if p.B != me {
		panic("this invite is not for you")
	}
	if p.Status != Waiting {
		panic("this invite was already answered")
	}
	p.start(today())
	emit("PactStarted", p, me)
}

// CheckIn records that you did your habit today. The note tells your friend what you did.
func CheckIn(cur realm, id int, note string) {
	me := caller(cur)
	p := mustGet(id)
	p.checkIn(me, clean(note, maxNote, "the note"), today())
	emit("CheckedIn", p, me)
}

// Confirm says your friend really did it, and returns the shared streak.
func Confirm(cur realm, id int) int {
	me := caller(cur)
	p := mustGet(id)
	grew := p.confirm(me, today())
	emit("Confirmed", p, me)
	if grew {
		emit("StreakGrew", p, me)
	}
	return p.Streak
}

// Leave ends a pact, turns down an invite, or takes one back.
func Leave(cur realm, id int) {
	me := caller(cur)
	p := mustGet(id)
	p.leave(me)
	emit("PactEnded", p, me)
}

// StreakOf returns a pact's streak today. Other realms can use it to reward pairs.
func StreakOf(id int) int {
	p := mustGet(id).asOf(today())
	return p.Streak
}

// IsPartner reports whether someone belongs to a pact.
func IsPartner(id int, who address) bool { return mustGet(id).has(who) }

func caller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("call this directly from your wallet")
	}
	return cur.Previous().Address()
}

// clean trims text from a user and rejects it if nothing readable is left.
func clean(s string, max int, what string) string {
	s = strings.TrimSpace(s)
	if strings.TrimSpace(sanitize.InlineText(s)) == "" || len([]rune(s)) > max {
		panic(what + " must be 1 to " + strconv.Itoa(max) + " characters")
	}
	return s
}

func emit(event string, p *Pact, by address) {
	chain.Emit(event, "id", strconv.Itoa(p.ID), "by", by.String(), "streak", strconv.Itoa(p.Streak))
}

func mustGet(id int) *Pact {
	v := pacts.Get(key(id))
	if v == nil {
		panic("no such pact")
	}
	return v.(*Pact)
}

// pactsOf returns someone's newest pacts as they stand today.
func pactsOf(who string, limit int) []Pact {
	var list []Pact
	// "0" is the character after "/", so this range holds all of their pacts.
	byUser.ReverseIterate(who+"/", who+"0", func(_ string, v any) bool {
		list = append(list, v.(*Pact).asOf(today()))
		return len(list) >= limit
	})
	return list
}

func today() int64 { return time.Now().Unix() / 86400 }

// key pads ids so the trees stay in numeric order.
func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
