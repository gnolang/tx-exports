// Package alerts keeps public alerts about dangerous code.
//
// People work in circles: a circle names its witnesses and its three arbiters
// once, forever. There is no list of people for the whole world, because
// anyone could fill it with invented accounts. Each reader chooses the circles
// to believe. There is no owner and no admin function.
//
// An alert talks about one exact version of code, never about a person. There
// is no answer that means "safe".
package alerts

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g103kg8hm52cs0qnf2ldv6h8h86wdwcnqxdqk6kk/honeyclone/witness"
	"gno.land/p/nt/avl/v0"
)

const (
	denom   = "ugnot"
	hour    = int64(3600)
	hold    = 7 * 24 * hour // bonds stay here after a result
	judging = 7 * 24 * hour // arbiters have this time
	maxBond = int64(100000000)
)

func times() witness.Times { return witness.Times{Join: 24 * hour, Open: 24 * hour} }

type circle struct {
	id        string
	witnesses []string
	arbiters  []string
	bond      int64
	alerts    int
}

type file struct { // one version of code in one circle
	rounds []*round
}

type round struct {
	*witness.Round
	circle    *circle
	tree      string
	number    int
	state     string // "", nothing, no agreement, alert, disputed, retracted
	closedAt  int64
	bondsHeld bool
	challenge *challenge
}

type challenge struct {
	by     string
	reason string
	at     int64
	votes  map[string]string
	over   string
}

var (
	circles = avl.NewTree() // id -> *circle
	files   = avl.NewTree() // circle|tree -> *file
	credits = avl.NewTree() // address -> int64
	owed    int64           // every coin this realm must keep
	recent  []string        // keys of the last alerts
)

// CreateCircle names 3 to 25 witnesses and 3 arbiters, separated by commas.
// Nobody can change the list later: make a new circle instead.
func CreateCircle(cur realm, name, witnesses, arbiters string, bond int64) string {
	me := user(cur)
	must(len(name) >= 3 && len(name) <= 32 && slug(name), "a name has 3 to 32 letters a-z, digits or dashes")
	must(bond > 0 && bond <= maxBond, "wrong bond")
	w, a := people(witnesses), people(arbiters)
	must(len(w) >= witness.Need && len(w) <= 25, "a circle has 3 to 25 witnesses")
	must(len(a) == 3, "a circle has 3 arbiters")
	for _, x := range a {
		must(!has(w, x), "an arbiter cannot be a witness")
	}
	id := me + ":" + name
	must(!circles.Has(id), "you already made a circle with this name")
	circles.Set(id, &circle{id: id, witnesses: w, arbiters: a, bond: bond})
	chain.Emit("Circle", "id", id)
	return id
}

// Join locks a sealed answer and the bond. tree is the git tree fingerprint.
// The first person opens a new round.
func Join(cur realm, circleID, tree, sealed string) int {
	me, paid := payer(cur)
	c := findCircle(circleID)
	must(has(c.witnesses, me), "only a witness of this circle can join")
	must(paid == c.bond, "send exactly the bond of the circle")
	must(witness.IsHex(tree, 40) || witness.IsHex(tree, 64), "wrong code fingerprint")
	key := circleID + "|" + tree
	if !files.Has(key) {
		files.Set(key, &file{})
	}
	f := files.Get(key).(*file)
	r := f.last()
	if r == nil || r.Phase(now()) == "closed" {
		must(r == nil || !r.blocks(), "there is already an alert for this code")
		must(r == nil || r.challenge == nil || r.challenge.over != "", "a challenge is open")
		r = &round{Round: witness.New(times(), now()), circle: c, tree: tree, number: len(f.rounds) + 1}
		f.rounds = append(f.rounds, r)
	}
	r.Join(me, sealed, now())
	owed += paid
	chain.Emit("Join", "circle", circleID, "tree", tree, "round", strconv.Itoa(r.number))
	return r.number
}

// Open shows the answer that was sealed.
func Open(cur realm, circleID, tree, answer, salt string) {
	me := user(cur)
	r := current(circleID, tree)
	must(witness.IsHex(salt, 64), "a salt has 64 characters, 0-9 and a-f")
	r.Open(me, answer, witness.Seal(cur.PkgPath(), circleID, tree, r.number, me, answer, salt), now())
}

// Close counts the answers. Anyone can call it.
func Close(cur realm, circleID, tree string) string {
	user(cur)
	r := current(circleID, tree)
	result := r.Round.Close(now())
	r.closedAt = now()
	switch result {
	case "":
		r.state = "no agreement"
	case witness.Nothing:
		r.state = "nothing"
	default:
		r.state = "alert"
		r.circle.alerts++
		recent = append(recent, circleID+"|"+tree)
		if len(recent) > 20 {
			recent = recent[1:]
		}
	}
	// Someone who sealed an answer and then hid it pays those who spoke.
	hidden, spoke := []string{}, []string{}
	if r.Size() >= witness.Need {
		hidden = r.With("")
		for _, p := range r.People() {
			if !has(hidden, p) {
				spoke = append(spoke, p)
			}
		}
	}
	if len(spoke) > 0 {
		share(spoke, int64(len(hidden))*r.circle.bond)
	}
	for _, p := range r.People() {
		stays := r.state == "alert" && has(r.With(result), p)
		if !stays && (len(spoke) == 0 || !has(hidden, p)) {
			credit(p, r.circle.bond)
		}
	}
	r.bondsHeld = r.state == "alert"
	chain.Emit("Result", "circle", circleID, "tree", tree, "state", r.state, "facts", result)
	return r.state
}

// Release gives their bonds back to the witnesses of an old alert.
func Release(cur realm, circleID, tree string) {
	user(cur)
	r := current(circleID, tree)
	must(r.bondsHeld, "no bond is held")
	must(r.challenge == nil || r.challenge.over != "", "a challenge is open")
	must(now() >= r.closedAt+hold, "the bonds are still held")
	r.refund()
}

// Challenge asks the arbiters to look again. It costs three bonds, returned
// unless the arbiters uphold the alert. reason is the fingerprint of a text.
func Challenge(cur realm, circleID, tree, reason string) {
	me, paid := payer(cur)
	r := current(circleID, tree)
	must(r.state == "alert", "there is no alert to challenge")
	must(r.challenge == nil, "this alert was already challenged")
	must(witness.IsHex(reason, 64), "wrong reason fingerprint")
	must(!has(r.circle.arbiters, me), "an arbiter cannot challenge")
	must(paid == 3*r.circle.bond, "send exactly three bonds")
	owed += paid
	r.challenge = &challenge{by: me, reason: reason, at: now(), votes: map[string]string{}}
	chain.Emit("Challenge", "circle", circleID, "tree", tree, "reason", reason)
}

// Judge is the vote of one arbiter: uphold, mistake (honest) or fraud.
// Two equal votes decide. The alert stays during the whole challenge.
func Judge(cur realm, circleID, tree, vote string) string {
	me := user(cur)
	r := current(circleID, tree)
	c := openChallenge(r)
	must(has(r.circle.arbiters, me), "only an arbiter of this circle can judge")
	must(vote == "uphold" || vote == "mistake" || vote == "fraud", "vote uphold, mistake or fraud")
	must(now() < c.at+judging, "the time to judge is over")
	_, voted := c.votes[me]
	must(!voted, "you have already judged")
	c.votes[me] = vote
	n := 0
	for _, a := range r.circle.arbiters {
		if c.votes[a] == vote {
			n++
		}
	}
	if n < 2 {
		return "waiting"
	}
	c.over = vote
	guilty := r.With(r.Result())
	stake := 3 * r.circle.bond
	switch vote {
	case "uphold":
		share(guilty, stake)
	case "mistake":
		r.state = "retracted"
		credit(c.by, stake)
		if r.bondsHeld {
			r.refund()
		}
	case "fraud":
		r.state = "retracted"
		credit(c.by, stake)
		if r.bondsHeld {
			r.bondsHeld = false
			credit(c.by, int64(len(guilty))*r.circle.bond)
		}
	}
	chain.Emit("Judged", "circle", circleID, "tree", tree, "vote", vote)
	return vote
}

// GiveUp ends a challenge that the arbiters did not decide in time. The alert
// stays, marked as disputed, and everybody gets their coins back.
func GiveUp(cur realm, circleID, tree string) {
	user(cur)
	r := current(circleID, tree)
	c := openChallenge(r)
	must(now() >= c.at+judging, "the arbiters still have time")
	c.over = "undecided"
	r.state = "disputed"
	credit(c.by, 3*r.circle.bond)
	if r.bondsHeld {
		r.refund()
	}
}

// Withdraw sends you what this realm owes you.
func Withdraw(cur realm) int64 {
	me := user(cur)
	must(credits.Has(me), "nothing to withdraw")
	n := credits.Get(me).(int64)
	credits.Remove(me)
	owed -= n
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), address(me), chain.NewCoins(chain.NewCoin(denom, n)))
	return n
}

// ---- inner rules ----

func (f *file) last() *round {
	if len(f.rounds) == 0 {
		return nil
	}
	return f.rounds[len(f.rounds)-1]
}

func (r *round) blocks() bool { return r.state == "alert" || r.state == "disputed" }

func (r *round) refund() {
	r.bondsHeld = false
	for _, p := range r.With(r.Result()) {
		credit(p, r.circle.bond)
	}
}

func openChallenge(r *round) *challenge {
	must(r.challenge != nil && r.challenge.over == "", "no challenge is open")
	return r.challenge
}

func current(circleID, tree string) *round {
	findCircle(circleID)
	key := circleID + "|" + tree
	must(files.Has(key), "nobody has tested this code here")
	return files.Get(key).(*file).last()
}

func findCircle(id string) *circle {
	must(circles.Has(id), "no such circle")
	return circles.Get(id).(*circle)
}

// share splits n; the first people get the coins that do not divide.
func share(who []string, n int64) {
	each, rest := n/int64(len(who)), n%int64(len(who))
	for i, p := range who {
		x := each
		if int64(i) < rest {
			x++
		}
		credit(p, x)
	}
}

func credit(who string, n int64) {
	if n == 0 {
		return
	}
	if credits.Has(who) {
		n += credits.Get(who).(int64)
	}
	credits.Set(who, n)
}

func user(cur realm) string {
	must(cur.IsCurrent(), "wrong call")
	must(cur.Previous().IsUserCall(), "call directly from a wallet")
	must(len(unsafe.OriginSend()) == 0, "this action takes no coins")
	return cur.Previous().Address().String()
}

func payer(cur realm) (string, int64) {
	must(cur.IsCurrent(), "wrong call")
	must(cur.Previous().IsUserCall(), "call directly from a wallet")
	sent := unsafe.OriginSend()
	must(len(sent) == 1 && sent[0].Denom == denom, "send ugnot only")
	return cur.Previous().Address().String(), sent[0].Amount
}

func people(csv string) []string {
	must(len(csv) <= 2000, "too long")
	out := []string{}
	for _, p := range strings.Split(csv, ",") {
		must(address(p).IsValid(), "wrong address")
		must(!has(out, p), "the same address twice")
		out = append(out, p)
	}
	return out
}

func slug(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return true
}

func has(list []string, x string) bool {
	for _, y := range list {
		if x == y {
			return true
		}
	}
	return false
}

func now() int64   { return time.Now().Unix() }
func block() int64 { return runtime.ChainHeight() }

func must(ok bool, why string) {
	if !ok {
		panic(why)
	}
}
