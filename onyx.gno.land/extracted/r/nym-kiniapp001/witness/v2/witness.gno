// Package witness lets a person report something a realm cannot see, with a
// bond behind it. The report becomes a Kini fact only if nobody challenges it
// in time, or if the judge named in it upholds it. The idea comes from
// optimistic oracles such as UMA, with a named judge instead of a vote.
//
// The author picks the judge, so check who that is before you rely on a
// statement or challenge one. Bonds are capped because this code is not audited.
package witness

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/nym-kiniapp001/kini/v2"
)

const (
	denom         = "ugnot"
	MinBond int64 = 100000
	MaxBond int64 = 10000000

	maxText   = 120
	maxHours  = 168
	judgeTime = 7 * 24 * time.Hour
	pageSize  = 20
)

const (
	open       = "open to challenge"
	challenged = "waiting for the judge"
	accepted   = "accepted"
	rejected   = "rejected"
	refunded   = "not decided, bonds returned"
	retracted  = "retracted"
)

type statement struct {
	id                        int
	text, value, state        string
	author, judge, challenger address
	bond                      int64
	deadline                  time.Time // for a challenge, then for the judge
}

var statements avl.Tree // id -> *statement

// State reports value as the answer to text. Send the bond with the call. The
// judge decides if somebody challenges the statement within hours.
func State(cur realm, text, value string, judge address, hours int) int {
	runtime.AssertOriginCall() // elsewhere the coins sent may belong to somebody else
	return state(cur, unsafe.OriginSend(), text, value, judge, hours)
}

func state(cur realm, sent chain.Coins, text, value string, judge address, hours int) int {
	author, bond := cur.Previous().Address(), amount(sent)
	if bond < MinBond || bond > MaxBond {
		panic("send a bond of " + i64toa(MinBond) + " to " + i64toa(MaxBond) + " ugnot")
	}
	if !oneLine(text) || !oneLine(value) {
		panic("the statement and the value must each be one line of 1 to " + itoa(maxText) + " bytes")
	}
	if !judge.IsValid() {
		panic("the judge must be a valid address")
	}
	if judge == author {
		panic("the judge must be somebody else")
	}
	if hours < 1 || hours > maxHours {
		panic("leave 1 to " + itoa(maxHours) + " hours for a challenge")
	}
	s := &statement{
		id: statements.Size() + 1, text: text, value: value, state: open,
		author: author, judge: judge, bond: bond,
		deadline: time.Now().Add(time.Duration(hours) * time.Hour),
	}
	statements.Set(key(s.id), s)
	s.emit()
	return s.id
}

// Challenge disputes an open statement. Send the same bond with the call.
func Challenge(cur realm, id int) {
	runtime.AssertOriginCall()
	challenge(cur, unsafe.OriginSend(), id)
}

func challenge(cur realm, sent chain.Coins, id int) {
	caller := cur.Previous().Address()
	s := must(id)
	if s.state != open || !time.Now().Before(s.deadline) {
		panic("the statement is not open to challenge")
	}
	if caller == s.author {
		panic("the author cannot challenge")
	}
	if caller == s.judge {
		panic("the judge cannot challenge")
	}
	if amount(sent) != s.bond {
		panic("send exactly the bond of the statement")
	}
	s.challenger = caller
	s.deadline = time.Now().Add(judgeTime)
	s.set(challenged)
}

// Judge decides a challenged statement. The winner gets both bonds.
func Judge(cur realm, id int, upheld bool) {
	s := must(id)
	if cur.Previous().Address() != s.judge {
		panic("only the named judge can decide")
	}
	if s.state != challenged {
		panic("there is nothing to decide")
	}
	if upheld {
		s.set(accepted)
		record(cur, s, s.value)
		pay(cur, s.author, 2*s.bond)
		return
	}
	s.set(rejected)
	pay(cur, s.challenger, 2*s.bond)
}

// Settle closes a statement whose time is up. Anyone may call it. Without a
// challenge the statement is accepted; without a decision both bonds go back.
func Settle(cur realm, id int) {
	s := must(id)
	if (s.state != open && s.state != challenged) || time.Now().Before(s.deadline) {
		panic("the challenge period is not over")
	}
	if s.state == open {
		s.set(accepted)
		record(cur, s, s.value)
		pay(cur, s.author, s.bond)
		return
	}
	s.set(refunded)
	pay(cur, s.author, s.bond)
	pay(cur, s.challenger, s.bond)
}

// Retract takes back a statement. If it was already accepted, its fact becomes
// "retracted", and every claim that relied on it changes at once.
func Retract(cur realm, id int) {
	s := must(id)
	if cur.Previous().Address() != s.author {
		panic("only the author can retract")
	}
	switch s.state {
	case open:
		s.set(retracted)
		pay(cur, s.author, s.bond)
	case accepted:
		s.set(retracted)
		record(cur, s, retracted)
	default:
		panic("there is nothing to retract")
	}
}

// amount refuses other coins, which would be stranded here.
func amount(sent chain.Coins) int64 {
	if len(sent) > 1 || (len(sent) == 1 && sent[0].Denom != denom) {
		panic("send ugnot only")
	}
	return sent.AmountOf(denom)
}

func pay(cur realm, to address, n int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{denom, n}})
}

func record(cur realm, s *statement, value string) {
	if !kini.RecordWithNote(cross(cur), "s-"+itoa(s.id), value, s.text) {
		panic("Kini refused the value")
	}
}

func (s *statement) set(state string) {
	s.state = state
	s.emit()
}

func (s *statement) emit() { chain.Emit("Statement", "id", itoa(s.id), "state", s.state) }

func must(id int) *statement {
	s, ok := statements.Get(key(id)).(*statement)
	if !ok {
		panic("no such statement")
	}
	return s
}

// Render lists the statements, newest first.
func Render(path string) string {
	self := "/r/nym-kiniapp001/witness/v2"
	out := "# Witness\n\nA person can report here what no realm can see, with a bond behind it. If nobody challenges the report in time, it becomes a fact that [Kini](/r/nym-kiniapp001/kini/v2) articles can use.\n\n" +
		"The author names the judge. Look at who that is before you rely on a statement.\n\n" +
		"<gno-button href=\"" + self + "$help&func=State\" label=\"Report something\" />\n\n"
	if statements.Size() == 0 {
		return out + "Nothing has been reported yet.\n"
	}
	// ponytail: newest 20 only; page this when there are more.
	statements.ReverseIterateByOffset(0, pageSize, func(_ string, v any) bool {
		s := v.(*statement)
		out += "### " + itoa(s.id) + ". " + sanitize.InlineText(s.text) + "\n\n**" + sanitize.InlineText(s.value) + "**, says " + s.author.String() + "\n\n" +
			"- State: " + s.state + "\n- Bond: " + i64toa(s.bond) + " ugnot\n- Judge: " + s.judge.String() + "\n"
		if s.state == open || s.state == challenged {
			out += "- Until: " + s.deadline.UTC().Format(time.RFC3339) + "\n"
		}
		if s.state == accepted {
			out += "- Fact: `gno.land" + self + ":s-" + itoa(s.id) + "`\n"
		}
		out += "\n"
		return false
	})
	return out
}

func oneLine(s string) bool {
	if len(s) > maxText || strings.TrimSpace(s) == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < ' ' || s[i] == 0x7f {
			return false
		}
	}
	return true
}

func key(id int) string { return seqid.ID(id).String() }

func itoa(n int) string { return strconv.Itoa(n) }

func i64toa(n int64) string { return strconv.FormatInt(n, 10) }
