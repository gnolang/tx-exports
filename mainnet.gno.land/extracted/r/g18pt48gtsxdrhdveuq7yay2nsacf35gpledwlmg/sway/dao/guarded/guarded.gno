// Package guarded is a Sway demo DAO with a treasury of demo points.
// Sway guard: true. Every change in voting power is reported to the Sway
// checker realm. The operator (the account that calls Setup first) acts for
// the five demo members, so the whole story can be shown with one wallet.
package guarded

import (
	"strconv"

	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/daokit"
	"gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/checker"
)

const (
	checkerLink = "/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/checker"
	selfPath    = "gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/dao/guarded"
)

var (
	dao      = daokit.New("Guarded DAO", true, 1000)
	operator address
)

func report(cur realm, cause string) {
	checker.Report(cross(cur), dao.Name, dao.Book.Holders(), dao.Book.Delegations(), dao.Book.Threshold, dao.Book.SmallGroup, cause)
}

func callerID(cur realm) string {
	return string(cur.Previous().Address())
}

func requireOperator(cur realm) {
	if operator == "" || cur.Previous().Address() != operator {
		panic("guarded: only the operator can do this")
	}
}

func requireDemo(id string) {
	if !daokit.IsDemoMember(id) {
		panic("guarded: the operator can only act for demo members")
	}
}

// Setup makes the caller the operator and sends the first report. It works once.
func Setup(cur realm) {
	if operator != "" {
		panic("guarded: already set up")
	}
	operator = cur.Previous().Address()
	report(cur, "setup: 5 demo members, 1000 points in the treasury")
}

// DemoDelegate hands a demo member's votes to another member.
func DemoDelegate(cur realm, from, to string) {
	requireOperator(cur)
	requireDemo(from)
	if err := dao.Book.Delegate(from, to); err != nil {
		panic(err.Error())
	}
	report(cur, from+" handed votes to "+to)
}

// DemoUndelegate takes a demo member's votes back.
func DemoUndelegate(cur realm, from string) {
	requireOperator(cur)
	requireDemo(from)
	dao.Book.Undelegate(from)
	report(cur, from+" took votes back")
}

// DemoPropose opens a proposal for a demo member.
func DemoPropose(cur realm, by, to string, amount int64) int {
	requireOperator(cur)
	requireDemo(by)
	id, err := dao.Propose(by, to, amount)
	if err != nil {
		panic(err.Error())
	}
	return id
}

// DemoVote casts a yes vote for a demo member.
func DemoVote(cur realm, id int, member string) {
	requireOperator(cur)
	requireDemo(member)
	if err := dao.Vote(id, member); err != nil {
		panic(err.Error())
	}
}

// Execute pays out a proposal if it passes right now. Anyone can call it.
func Execute(cur realm, id int) {
	if err := dao.Execute(id); err != nil {
		panic(err.Error())
	}
}

// Join adds the caller as a member with 1 to 30 votes.
func Join(cur realm, votes int64) {
	id := callerID(cur)
	if votes < 1 || votes > 30 {
		panic("guarded: votes must be between 1 and 30")
	}
	if dao.Book.IsMember(id) {
		panic("guarded: already a member")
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
		panic("guarded: not a member")
	}
	dao.Book.Undelegate(id)
	report(cur, id+" took votes back")
}

// Propose opens a proposal from the caller.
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

// Render shows the DAO, its treasury, its proposals and its Sway check.
func Render(path string) string {
	return dao.Render(checkerLink+":check/"+selfPath, checkerLink+":history/"+selfPath)
}
