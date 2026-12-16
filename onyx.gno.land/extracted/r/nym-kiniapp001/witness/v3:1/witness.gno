// Package witness lets a person report something a realm cannot see, with a
// bond behind it. The report becomes a Kini fact only if nobody challenges it
// in time, or if it is upheld after a challenge. The idea comes from optimistic
// oracles such as UMA and from the drawn juries of Kleros.
//
// The author chooses who decides a challenge: a named judge, or three jurors
// drawn from a pool that anyone with a registered name can join with a stake.
// Check which one it is. A judge can be a friend of the author. A jury can be
// bought: names are cheap, so one person can join many times, and can wait for
// a block whose draw suits them. Someone with enough GNOT could even fill the
// whole pool. That is why the author has to ask for a jury, bonds are capped,
// and large sums do not belong here. GovDAO members would make better jurors,
// but GovDAO does not let other realms read its member list. This code is not
// audited.
package witness

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/nym-kiniapp001/kini/v3"
	"gno.land/r/sys/users"
)

const (
	denom         = "ugnot"
	MinBond int64 = 100000
	MaxBond int64 = 10000000
	Stake   int64 = 1000000 // of a juror

	jurySize = 3
	maxPool  = 500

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
	id                        int
	text, value, state        string
	author, judge, challenger address
	bond                      int64
	deadline                  time.Time // for a challenge, then for a decision
	jury                      []address // drawn for the challenge if there is no judge
	yes, no                   []address
}

var (
	statements avl.Tree  // id -> *statement
	pool       []address // jurors
	cases      avl.Tree  // juror -> number of open cases
)

// hasName is a variable so that the tests need not register names.
var hasName = func(a address) bool { return users.ResolveAddress(a) != nil }

// noCoins refuses coins sent to a call that takes none, because nothing could
// ever pay them back. Calls from other realms are not checked: the coins sent
// with the transaction may be meant for somebody else.
func noCoins(fromUser bool) {
	if fromUser && len(unsafe.OriginSend()) > 0 {
		panic("this call takes no coins")
	}
}

// Join puts the caller in the jury pool. Send the stake with the call.
func Join(cur realm) {
	runtime.AssertOriginCall()
	join(cur, unsafe.OriginSend())
}

func join(cur realm, sent chain.Coins) {
	juror := cur.Previous().Address()
	if !hasName(juror) {
		panic("register a name at gno.land/r/sys/namereg/v0 before you join")
	}
	if amount(sent) != Stake {
		panic("send a stake of " + i64toa(Stake) + " ugnot")
	}
	if has(pool, juror) {
		panic("you are in the jury pool already")
	}
	if len(pool) >= maxPool {
		panic("the jury pool is full")
	}
	pool = append(pool, juror)
}

// Leave takes the caller out of the jury pool and returns the stake.
func Leave(cur realm) {
	noCoins(cur.Previous().IsUser())
	juror := cur.Previous().Address()
	if n, _ := cases.Get(juror.String()).(int); n > 0 {
		panic("decide your open cases first")
	}
	for i, a := range pool {
		if a == juror {
			pool = append(append([]address{}, pool[:i]...), pool[i+1:]...)
			pay(cur, juror, Stake)
			return
		}
	}
	panic("you are not in the jury pool")
}

// draw picks jurors for a challenge to s, or nobody if the pool is too small. The
// bonds then go back when the time is up.
func draw(s *statement) []address {
	var left, out []address
	for _, a := range pool {
		if a != s.author && a != s.challenger {
			left = append(left, a)
		}
	}
	if len(left) < jurySize {
		return nil
	}
	seed := sha256.Sum256([]byte(i64toa(runtime.ChainHeight()) + ":" + i64toa(time.Now().UnixNano()) + ":" + itoa(s.id)))
	for i := 0; i < jurySize; i++ {
		n := (int(seed[2*i])<<8 | int(seed[2*i+1])) % len(left)
		out = append(out, left[n])
		left = append(append([]address{}, left[:n]...), left[n+1:]...)
	}
	return out
}

// busy adds n to the open cases of every juror of s.
func (s *statement) busy(n int) {
	for _, a := range s.jury {
		old, _ := cases.Get(a.String()).(int)
		cases.Set(a.String(), old+n)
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

// State reports value as the answer to text. Send the bond with the call. If
// somebody challenges it within hours, judge decides, or a drawn jury if judge
// is empty.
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
	if judge != "" && !judge.IsValid() {
		panic("the judge must be a valid address, or empty for a jury")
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
	if s.judge == "" {
		s.jury = draw(s)
	}
	s.busy(1)
	s.set(challenged)
}

// Judge decides a challenged statement. With a jury, two equal votes decide, and
// those two share a fifth of the losing bond. The winner gets the rest.
func Judge(cur realm, id int, upheld bool) {
	noCoins(cur.Previous().IsUser())
	s, caller := must(id), cur.Previous().Address()
	if s.state != challenged {
		panic("there is nothing to decide")
	}
	if !time.Now().Before(s.deadline) {
		panic("the time to decide is over")
	}
	majority := []address{}
	if s.judge != "" {
		if caller != s.judge {
			panic("only the named judge can decide")
		}
	} else {
		if !has(s.jury, caller) {
			panic("only the drawn jurors can decide")
		}
		if has(s.yes, caller) || has(s.no, caller) {
			panic("you already voted")
		}
		if upheld {
			s.yes = append(s.yes, caller)
			majority = s.yes
		} else {
			s.no = append(s.no, caller)
			majority = s.no
		}
		if len(majority) <= jurySize/2 {
			return
		}
	}
	winner, state := s.challenger, rejected
	if upheld {
		winner, state = s.author, accepted
	}
	s.busy(-1)
	s.set(state)
	if upheld {
		record(cur, s, s.value)
	}
	fee := int64(0)
	if len(majority) > 0 {
		fee = s.bond / 5 / int64(len(majority))
	}
	for _, juror := range majority {
		pay(cur, juror, fee)
	}
	pay(cur, winner, 2*s.bond-fee*int64(len(majority)))
}

// Settle closes a statement whose time is up. Anyone may call it. Without a
// challenge the statement is accepted; without a decision both bonds go back.
func Settle(cur realm, id int) {
	noCoins(cur.Previous().IsUser())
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
	s.busy(-1)
	s.set(refunded)
	pay(cur, s.author, s.bond)
	pay(cur, s.challenger, s.bond)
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
	self := "/r/nym-kiniapp001/witness/v3"
	out := "# Witness\n\nA person can report here what no realm can see, with a bond behind it. If nobody challenges the report in time, it becomes a fact that [Kini](/r/nym-kiniapp001/kini/v3) articles can use.\n\n" +
		"If somebody does, the judge named by the author decides, or three jurors drawn from a pool of " + itoa(len(pool)) + ". Look at who that is before you rely on a report.\n\n" +
		"<gno-button href=\"" + self + "$help&func=State\" label=\"Report something\" />\n" +
		"<gno-button href=\"" + self + "$help&func=Join&.send=" + i64toa(Stake) + "ugnot\" label=\"Join the jury pool\" variant=\"outline\" />\n\n"
	if statements.Size() == 0 {
		return out + "Nothing has been reported yet.\n"
	}
	// ponytail: newest 20 only; page this when there are more.
	statements.ReverseIterateByOffset(0, pageSize, func(_ string, v any) bool {
		s := v.(*statement)
		out += "### " + itoa(s.id) + ". " + sanitize.InlineText(s.text) + "\n\n**" + sanitize.InlineText(s.value) + "**, says " + s.author.String() + "\n\n" +
			"- State: " + s.state + "\n- Bond: " + i64toa(s.bond) + " ugnot\n"
		if s.judge != "" {
			out += "- Judge: " + s.judge.String() + "\n"
		} else {
			out += "- Decided by a drawn jury\n"
		}
		for _, juror := range s.jury {
			out += "- Juror: " + juror.String() + "\n"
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
