// Package playground is an open Sway demo DAO that anyone can play with.
// Sway guard: on by default. Any account can act for the five demo members,
// join with its own votes, try to take over the treasury, turn the guard off
// or on, and reset the DAO to its starting state. Every change in voting
// power is reported to the Sway checker realm.
package playground

import (
	"strconv"

	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/demokit"
	"gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway"
)

const (
	swayLink = "/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway"
	selfPath = "gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/playground"
)

var dao = demokit.New("Playground DAO", true, 1000)

func report(cur realm, cause string) {
	sway.Report(cross(cur), dao.Book.Holders(), dao.Book.Delegations(), dao.Book.Threshold, dao.Book.SmallGroup, cause)
}

func callerID(cur realm) string {
	return string(cur.Previous().Address())
}

func requireDemo(id string) {
	if !demokit.IsDemoMember(id) {
		panic("playground: from must be a demo member: bob, ann, cy, di or ed")
	}
}

// Reset puts the DAO back to its starting state: five demo members,
// 1000 points in the treasury, no proposals, guard on.
func Reset(cur realm) {
	dao = demokit.New("Playground DAO", true, 1000)
	report(cur, "reset by "+callerID(cur))
}

// Guard turns the Sway guard on or off.
func Guard(cur realm, on bool) {
	dao.Book.Guard = on
	state := "off"
	if on {
		state = "on"
	}
	report(cur, "guard turned "+state+" by "+callerID(cur))
}

// Hand hands a demo member's votes to another member (a demo member or a joined address).
func Hand(cur realm, from, to string) {
	requireDemo(from)
	if err := dao.Book.Delegate(from, to); err != nil {
		panic(err.Error())
	}
	report(cur, from+" handed votes to "+to)
}

// TakeBack takes a demo member's votes back.
func TakeBack(cur realm, from string) {
	requireDemo(from)
	dao.Book.Undelegate(from)
	report(cur, from+" took votes back")
}

// ProposeFor opens a proposal for a demo member. Returns the proposal ID.
func ProposeFor(cur realm, by, to string, amount int64) int {
	requireDemo(by)
	id, err := dao.Propose(by, to, amount)
	if err != nil {
		panic(err.Error())
	}
	return id
}

// VoteFor casts a yes vote for a demo member.
func VoteFor(cur realm, id int, member string) {
	requireDemo(member)
	if err := dao.Vote(id, member); err != nil {
		panic(err.Error())
	}
}

// Execute pays out a proposal if it passes right now.
func Execute(cur realm, id int) {
	if err := dao.Execute(id); err != nil {
		panic(err.Error())
	}
}

// Join adds the caller as a member with 1 to 30 votes.
func Join(cur realm, votes int64) {
	id := callerID(cur)
	if votes < 1 || votes > 30 {
		panic("playground: votes must be between 1 and 30")
	}
	if dao.Book.IsMember(id) {
		panic("playground: already a member")
	}
	if err := dao.Book.SetWeight(id, votes); err != nil {
		panic(err.Error())
	}
	report(cur, "new member "+id+" with "+strconv.FormatInt(votes, 10)+" votes")
}

// Delegate hands the caller's votes to another member.
func Delegate(cur realm, to string) {
	id := callerID(cur)
	if err := dao.Book.Delegate(id, to); err != nil {
		panic(err.Error())
	}
	report(cur, id+" handed votes to "+to)
}

// Undelegate takes the caller's votes back.
func Undelegate(cur realm) {
	id := callerID(cur)
	if !dao.Book.IsMember(id) {
		panic("playground: not a member")
	}
	dao.Book.Undelegate(id)
	report(cur, id+" took votes back")
}

// Propose opens a proposal from the caller. Returns the proposal ID.
func Propose(cur realm, to string, amount int64) int {
	id, err := dao.Propose(callerID(cur), to, amount)
	if err != nil {
		panic(err.Error())
	}
	return id
}

// Vote casts the caller's yes vote.
func Vote(cur realm, id int) {
	if err := dao.Vote(id, callerID(cur)); err != nil {
		panic(err.Error())
	}
}

// Render shows the DAO, its treasury, its proposals, its Sway check and how to play.
func Render(path string) string {
	page := dao.Render(swayLink+":check/"+selfPath, swayLink+":history/"+selfPath)
	return page + "\n## Try it yourself\n\n" +
		"Anyone can play here. Call these functions with gnokey or from the Actions page of this realm. " +
		"Points are demo points, not real coins.\n\n" +
		"1. `Hand(\"ann\", \"bob\")`: Ann hands her 20 votes to Bob. Bob now holds 50 of 100.\n" +
		"2. `Hand(\"di\", \"bob\")`: Di tries to hand her 15 votes to Bob. With the guard on, this is refused.\n" +
		"3. `Guard(false)`, then `Hand(\"di\", \"bob\")` again: now it goes through and Sway shows RED.\n" +
		"4. `ProposeFor(\"bob\", \"bob\", 1000)`, `VoteFor(1, \"bob\")`, `Execute(1)`: Bob empties the treasury alone.\n" +
		"5. Try it with your own account: `Join(30)`, then hand demo votes to your address and watch the guard stop you.\n" +
		"6. `Reset()` puts everything back to the start.\n\n" +
		"Example:\n\n" +
		"```\ngnokey maketx call -pkgpath " + selfPath + " -func Hand -args ann -args bob \\\n" +
		"  -gas-fee 2000000ugnot -gas-wanted 60000000 -broadcast \\\n" +
		"  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 YOUR_KEY\n```\n"
}
