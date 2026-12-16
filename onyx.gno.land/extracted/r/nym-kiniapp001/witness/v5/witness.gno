// Package witness lets a person report something a realm cannot see, with a
// bond behind it. The report becomes a Kini fact only if nobody challenges it
// in time, or if it is upheld after a challenge. The idea comes from optimistic
// oracles such as UMA.
//
// The author names 1, 3 or 5 judges up front, and most of them decide a challenge.
// Everybody can see who they are before they rely on a report, or challenge it.
// They can still be friends of the author, so look. Bonds are capped and large sums
// do not belong here. This code is not audited.
//
// There is no jury drawn at random, on purpose. Gno gives a realm no number that
// nobody can predict, so whoever sends the transaction that draws could try again
// until friends of theirs are drawn, for the price of the gas.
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
	"gno.land/r/nym-kiniapp001/kini/v5"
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
	challenged = "waiting for a decision"
	accepted   = "accepted"
	rejected   = "rejected"
	refunded   = "not decided, bonds returned"
	retracted  = "retracted"
)

type statement struct {
	id                 int
	text, value, state string
	author, challenger address
	judges             []address
	bond               int64
	deadline           time.Time // for a challenge, then for a decision
	yes, no            []address // the votes so far
}

var statements avl.Tree // id -> *statement

// noCoins refuses coins sent to a call that takes none, because nothing could
// ever pay them back. Calls from other realms are not checked: the coins sent
// with the transaction may be meant for somebody else.
func noCoins(fromUser bool) {
	if fromUser && len(unsafe.OriginSend()) > 0 {
		panic("this call takes no coins")
	}
}

func has(list []address, a address) bool {
	for _, b := range list {
		if a == b {
			return true
		}
	}
	return false
}

// State reports value as the answer to text. Send the bond with the call. judges
// is a list of 1, 3 or 5 addresses separated by commas. If somebody challenges the
// report within hours, most of them decide.
func State(cur realm, text, value, judges string, hours int) int {
	runtime.AssertOriginCall() // elsewhere the coins sent may belong to somebody else
	return state(cur, unsafe.OriginSend(), text, value, judges, hours)
}

func state(cur realm, sent chain.Coins, text, value, judges string, hours int) int {
	author, bond := cur.Previous().Address(), amount(sent)
	if bond < MinBond || bond > MaxBond {
		panic("send a bond of " + i64toa(MinBond) + " to " + i64toa(MaxBond) + " ugnot")
	}
	if !oneLine(text) || !oneLine(value) {
		panic("the statement and the value must each be one line of 1 to " + itoa(maxText) + " bytes")
	}
	var named []address
	for _, one := range strings.Split(judges, ",") {
		judge := address(strings.TrimSpace(one))
		if !judge.IsValid() {
			panic("every judge must be a valid address")
		}
		if judge == author {
			panic("the judges must be other people")
		}
		if has(named, judge) {
			panic("a judge is listed twice")
		}
		named = append(named, judge)
	}
	if n := len(named); n != 1 && n != 3 && n != 5 {
		panic("name 1, 3 or 5 judges")
	}
	if hours < 1 || hours > maxHours {
		panic("leave 1 to " + itoa(maxHours) + " hours for a challenge")
	}
	s := &statement{
		id: statements.Size() + 1, text: text, value: value, state: open,
		author: author, judges: named, bond: bond,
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
	if has(s.judges, caller) {
		panic("a judge cannot challenge")
	}
	if amount(sent) != s.bond {
		panic("send exactly the bond of the statement")
	}
	s.challenger = caller
	s.deadline = time.Now().Add(judgeTime)
	s.set(challenged)
}

// Judge is how a named judge votes on a challenged statement. Once most of them
// agree it is decided. They share a fifth of the losing bond for it, and the winner
// gets the rest.
func Judge(cur realm, id int, upheld bool) {
	noCoins(cur.Previous().IsUser())
	s, judge := must(id), cur.Previous().Address()
	if s.state != challenged {
		panic("there is nothing to decide")
	}
	if !time.Now().Before(s.deadline) {
		panic("the time to decide is over")
	}
	if !has(s.judges, judge) {
		panic("only a named judge can decide")
	}
	if has(s.yes, judge) || has(s.no, judge) {
		panic("you already voted")
	}
	agree, winner, state := &s.no, s.challenger, rejected
	if upheld {
		agree, winner, state = &s.yes, s.author, accepted
	}
	*agree = append(*agree, judge)
	if len(*agree) <= len(s.judges)/2 {
		return
	}
	s.set(state)
	if upheld {
		record(cur, s, s.value)
	}
	fee := s.bond / 5 / int64(len(*agree))
	for _, a := range *agree {
		pay(cur, a, fee)
	}
	pay(cur, winner, 2*s.bond-fee*int64(len(*agree)))
}

// Settle closes a statement whose time is up. Anyone may call it. Without a
// challenge the statement is accepted; without a decision both bonds go back.
func Settle(cur realm, id int) {
	noCoins(cur.Previous().IsUser())
	s := must(id)
	if (s.state != open && s.state != challenged) || time.Now().Before(s.deadline) {
		panic("the challenge period is not over")
	}
	if s.state == challenged {
		s.set(refunded)
		pay(cur, s.author, s.bond)
		pay(cur, s.challenger, s.bond)
		return
	}
	s.set(accepted)
	record(cur, s, s.value)
	pay(cur, s.author, s.bond)
}

// Retract takes back a statement. If it was already accepted, its fact becomes
// "retracted", and every claim that relied on it changes at once. A decision
// after a challenge is final, so such a statement cannot be retracted.
func Retract(cur realm, id int) {
	noCoins(cur.Previous().IsUser())
	s := must(id)
	if cur.Previous().Address() != s.author {
		panic("only the author can retract")
	}
	switch s.state {
	case open:
		s.set(retracted)
		pay(cur, s.author, s.bond)
	case accepted:
		if s.challenger != "" {
			panic("a challenged statement cannot be retracted")
		}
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
	self := "/r/nym-kiniapp001/witness/v5"
	out := "# Witness\n\nA person can report here what no realm can see, with a bond behind it. If nobody challenges the report in time, it becomes a fact that [Kini](/r/nym-kiniapp001/kini/v5) articles can use.\n\n" +
		"If somebody does, most of the judges named by the author decide. Look at who they are before you rely on a report.\n\n" +
		"<gno-button href=\"" + self + "$help&func=State\" label=\"Report something\" />\n\n"
	if statements.Size() == 0 {
		return out + "Nothing has been reported yet.\n"
	}
	// ponytail: newest 20 only; page this when there are more.
	statements.ReverseIterateByOffset(0, pageSize, func(_ string, v any) bool {
		s := v.(*statement)
		out += "### " + itoa(s.id) + ". " + sanitize.InlineText(s.text) + "\n\n**" + sanitize.InlineText(s.value) + "**, says " + s.author.String() + "\n\n" +
			"- State: " + s.state + "\n- Bond: " + i64toa(s.bond) + " ugnot\n"
		for _, judge := range s.judges {
			did := ""
			if has(s.yes, judge) {
				did = ", upheld it"
			} else if has(s.no, judge) {
				did = ", rejected it"
			}
			out += "- Judge: " + judge.String() + did + "\n"
		}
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
