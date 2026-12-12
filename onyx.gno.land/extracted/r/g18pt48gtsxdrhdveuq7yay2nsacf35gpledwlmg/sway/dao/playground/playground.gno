// Package playground is an open Sway demo DAO that anyone can play with.
// Sway guard: on by default. Any account can act for the five demo members,
// join with its own votes, try to take over the treasury, turn the guard off
// or on, and reset the DAO to its starting state. Every change in voting
// power is reported to the Sway checker realm.
package playground

import (
	"strconv"
	"strings"

	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/daokit"
	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/view"
	"gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/checker"
)

const (
	checkerLink = "/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/checker"
	selfPath    = "gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/dao/playground"
	selfLink    = "/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/dao/playground"
)

var dao = daokit.New("Playground DAO", true, 1000)

func report(cur realm, cause string) {
	checker.Report(cross(cur), dao.Name, dao.Book.Holders(), dao.Book.Delegations(), dao.Book.Threshold, dao.Book.SmallGroup, cause)
}

func callerID(cur realm) string {
	return string(cur.Previous().Address())
}

func requireDemo(id string) {
	if !daokit.IsDemoMember(id) {
		panic("playground: from must be a demo member: bob, ann, cy, di or ed")
	}
}

// Reset puts the DAO back to its starting state: five demo members,
// 1000 points in the treasury, no proposals, guard on.
func Reset(cur realm) {
	dao = daokit.New("Playground DAO", true, 1000)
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

// form builds a gnoweb form that calls one function of this realm.
func form(fn string, inputs ...string) string {
	out := "<gno-form exec=\"" + fn + "\">\n"
	for _, in := range inputs {
		out += in + "\n"
	}
	return out + "</gno-form>\n\n"
}

func input(name, placeholder string) string {
	return "<gno-input name=\"" + name + "\" placeholder=\"" + placeholder + "\" />"
}

// Render shows the DAO, its treasury, its proposals, its Sway check, and
// forms to try the takeover yourself.
func Render(path string) string {
	page := dao.Render(checkerLink+":check/"+selfPath, checkerLink+":history/"+selfPath)
	var sb strings.Builder
	sb.WriteString(page)
	sb.WriteString("\n## Try it yourself\n\n")
	sb.WriteString("Anyone can play here, with any Gno account and a little test GNOT from the faucet. ")
	sb.WriteString("Each form below builds the command for you. The points are demo points, not real coins.\n\n")

	sb.WriteString("### 1. Hand votes over\n\n")
	sb.WriteString("Try ann to bob first, then di to bob. With the guard on, the second one is refused.\n\n")
	sb.WriteString(form("Hand", input("from", "Who hands over: bob, ann, cy, di or ed"), input("to", "Who receives, e.g. bob")))

	sb.WriteString("### 2. Turn the guard off or on\n\n")
	sb.WriteString(form("Guard", input("on", "false turns the guard off, true turns it on")))

	sb.WriteString("### 3. Ask for the treasury\n\n")
	sb.WriteString("Propose for a demo member, vote yes for them, then pay out. It only pays if the yes votes pass right now.\n\n")
	sb.WriteString(form("ProposeFor", input("by", "Who proposes, e.g. bob"), input("to", "Who gets paid, e.g. bob"), input("amount", "How many points, e.g. 1000")))
	sb.WriteString(form("VoteFor", input("id", "Proposal number, e.g. 1"), input("member", "Who votes yes, e.g. bob")))
	sb.WriteString(form("Execute", input("id", "Proposal number, e.g. 1")))

	sb.WriteString("### 4. Join with your own account\n\n")
	sb.WriteString("Join, then hand demo votes to your own address and watch the guard stop you too.\n\n")
	sb.WriteString(form("Join", input("votes", "Your votes, 1 to 30")))

	sb.WriteString("### 5. Start again\n\n")
	sb.WriteString(view.Button("Reset the Playground", selfLink+"$help&func=Reset") + "\n")
	return sb.String()
}
