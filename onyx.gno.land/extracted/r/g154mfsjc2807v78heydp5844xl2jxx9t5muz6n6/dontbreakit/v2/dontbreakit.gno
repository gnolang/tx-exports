// Package dontbreakit keeps streaks that belong to a group of people.
//
// Friends, families and teams make a circle of 2 to 8 people around one habit.
// Every day they check in and confirm each other. If too many of them miss a
// day, the whole circle loses the streak.
//
// The realm has no owner: nobody can edit a streak, change a circle's rules or
// stop the app.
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
	maxName  = 20
)

var (
	home    string   // this realm's path on gnoweb
	count   int      // number of circles ever made
	circles avl.Tree // padded id -> *Circle
	byUser  avl.Tree // address + "/" + padded id -> *Circle they joined
	invites avl.Tree // address + "/" + padded id -> *Circle they can join
)

func init(cur realm) {
	home = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// NewCircle makes a circle and returns its id. Friends are wallet addresses separated
// by commas. The timezone looks like "+1". Grace is how many hours after midnight a
// check-in still counts for yesterday. Misses is how many people may miss a day.
func NewCircle(cur realm, habit, friends, timezone string, grace, misses int) int {
	me := caller(cur)
	c := &Circle{
		ID:      count + 1,
		Habit:   clean(habit, maxHabit, "the habit"),
		Founder: me,
		Rules:   newRules(timezone, grace, misses),
		Status:  Forming,
		Members: []member{{Who: me}},
	}
	for _, f := range strings.Split(strings.ReplaceAll(friends, " ", ","), ",") {
		if f != "" {
			c.invite(me, address(f))
		}
	}
	count++
	circles.Set(key(c.ID), c)
	byUser.Set(mine(me, c), c)
	for _, who := range c.Invited {
		invites.Set(mine(who, c), c)
	}
	emit("CircleMade", c, me)
	return c.ID
}

// Invite asks one more person to join. Only the founder can invite.
func Invite(cur realm, id int, friend address) {
	me := caller(cur)
	c := mustGet(id)
	c.invite(me, friend)
	invites.Set(mine(friend, c), c)
	emit("Invited", c, friend)
}

// Join accepts an invite and the circle's rules.
func Join(cur realm, id int) {
	me := caller(cur)
	c := mustGet(id)
	c.join(me, c.now())
	invites.Remove(mine(me, c))
	byUser.Set(mine(me, c), c)
	emit("Joined", c, me)
}

// Leave takes you out of a circle, or turns down an invite.
func Leave(cur realm, id int) {
	me := caller(cur)
	c := mustGet(id)
	c.leave(me, c.now())
	invites.Remove(mine(me, c))
	if c.Status != Ended {
		byUser.Remove(mine(me, c))
	}
	emit("Left", c, me)
}

// CheckIn records that you did your habit. The note tells your circle what you did.
func CheckIn(cur realm, id int, note string) {
	me := caller(cur)
	c := mustGet(id)
	c.checkIn(me, clean(note, maxNote, "the note"), c.now())
	emit("CheckedIn", c, me)
}

// Confirm says that someone in your circle really did it. It also takes back a dispute.
// The day is "today" or "yesterday".
func Confirm(cur realm, id int, who address, day string) {
	me := caller(cur)
	c := mustGet(id)
	c.confirm(me, who, day, c.now())
	emit("Confirmed", c, me)
}

// ConfirmAll confirms everyone you have not voted on yet.
func ConfirmAll(cur realm, id int) {
	me := caller(cur)
	c := mustGet(id)
	c.confirmAll(me, c.now())
	emit("Confirmed", c, me)
}

// Dispute says that a check-in is not right. The day is "today" or "yesterday".
func Dispute(cur realm, id int, who address, day, reason string) {
	me := caller(cur)
	c := mustGet(id)
	c.dispute(me, who, day, clean(reason, maxNote, "the reason"), c.now())
	emit("Disputed", c, me)
}

// StreakOf returns a circle's streak, with the days that are still open to dispute.
func StreakOf(id int) int {
	c := mustGet(id)
	s := c.standing(c.now())
	return s.Streak
}

// FinalStreakOf returns a circle's streak without the days that can still change.
func FinalStreakOf(id int) int {
	c := mustGet(id)
	s := c.asOf(c.now())
	return s.Streak
}

// IsMember reports whether someone belongs to a circle.
func IsMember(id int, who address) bool { return mustGet(id).isMember(who) }

func caller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("call this directly from your wallet")
	}
	return cur.Previous().Address()
}

// now is the current moment in the circle's timezone.
func (c *Circle) now() moment { return c.Rules.at(time.Now().Unix()) }

// clean trims text from a user and rejects it if nothing readable is left.
func clean(s string, max int, what string) string {
	s = strings.TrimSpace(s)
	if strings.TrimSpace(sanitize.InlineText(s)) == "" || len([]rune(s)) > max {
		panic(what + " must be 1 to " + strconv.Itoa(max) + " characters")
	}
	return s
}

// emit ends every change to a circle: it updates the records and leaves a trace on chain.
func emit(event string, c *Circle, who address) {
	c.save()
	chain.Emit(event, "id", strconv.Itoa(c.ID), "who", who.String())
}

func mustGet(id int) *Circle {
	v := circles.Get(key(id))
	if v == nil {
		panic("no such circle")
	}
	return v.(*Circle)
}

// mine is the place of a circle on someone's lists.
func mine(who address, c *Circle) string { return who.String() + "/" + key(c.ID) }

// circlesOf returns someone's newest circles.
func circlesOf(who address) []*Circle { return newest(&byUser, who) }

// invitesOf returns someone's newest open invites. They are kept apart, so that
// nobody can bury your circles under invites.
func invitesOf(who address) []*Circle {
	var list []*Circle
	for _, c := range newest(&invites, who) {
		if c.Status != Ended {
			list = append(list, c)
		}
	}
	return list
}

func newest(tree *avl.Tree, who address) []*Circle {
	var list []*Circle
	// "0" is the character after "/", so this range holds everything of theirs.
	tree.ReverseIterate(who.String()+"/", who.String()+"0", func(_ string, v any) bool {
		list = append(list, v.(*Circle))
		return len(list) >= listSize
	})
	return list
}

// key pads ids so the trees stay in numeric order.
func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
