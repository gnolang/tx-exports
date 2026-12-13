// Package bivr is a habit stake for learning words.
//
// A learner sends GNOT with Join and starts a personal sprint. To keep the
// stake whole they check in once per window, after finishing the day's lesson
// in the Bivr app. Each missed window moves 5% of the stake to the other
// members of the same pool. Whoever reaches the end takes back what is left of
// the stake and a share of everything the others lost while they were in.
//
// There is no administrator and no off-chain keeper. A realm does not run on a
// clock, so every call first replays, in time order, the misses and sprint ends
// that came due since the last one. Waiting never avoids a penalty and never
// earns a bigger share.
//
// What the chain cannot know is whether the lesson really happened: a check-in
// is the learner's own signed statement, with the words they list.
//
// The realm is not audited, so stakes are kept small.
package bivr

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
)

// Money rules, the same for every pool. Amounts are in ugnot; bps are
// hundredths of a percent.
const (
	Denom = "ugnot"

	MinStake   int64 = 100000  // 0.1 GNOT
	MaxStake   int64 = 5000000 // 5 GNOT
	MaxSponsor int64 = 5000000 // 5 GNOT per call

	PenaltyBps  int64 = 500  // of the stake, for each missed window
	FloorBps    int64 = 5000 // out when less than this share of the stake is left
	QuitFeeBps  int64 = 1500 // of what is left, when leaving early
	BonusFeeBps int64 = 1500 // of the bonus of a finished sprint, never of the stake

	MaxWords   = 12 // words in one check-in
	MaxWordLen = 32 // characters in one word or phrase
	LogKeep    = 5  // latest check-ins whose words stay in state; a longer log costs the learner a deposit each day
	MaxEvents  = 15 // misses and sprint ends one call replays, about 1.2M gas each
)

// Statuses of a sprint.
const (
	StatusActive     = "Active"
	StatusFinished   = "Finished"
	StatusEliminated = "Eliminated"
	StatusQuit       = "Quit"
)

const (
	hour int64 = 60 * 60
	day  int64 = 24 * hour
)

// plan is a pool of sprints with the same timing. Money never moves between
// plans. The "demo" plan runs a whole sprint in ten minutes.
type plan struct {
	id       string
	title    string
	length   int64 // seconds a sprint lasts
	unit     int64 // seconds of one mark on the sprint's strip
	cooldown int64 // seconds between two check-ins
	window   int64 // seconds a learner has before a window counts as missed

	weight  int64  // stakes of the running sprints
	acc     uint64 // reward per ugnot of weight so far, times scale
	pending int64  // lost while nobody was left to receive it
	held    int64  // what the realm holds for this plan

	active, joined, finished, eliminated, quit int

	lost      int64 // penalties and quit fees so far
	sponsored int64

	queue avl.Tree // due time + address -> *sprint, running sprints only

	learners avl.Tree   // address -> *learner, kept across sprints
	top      []*learner // the leaderboard, best first
}

type sprint struct {
	owner  address
	p      *plan
	rec    *learner
	status string

	claimed bool

	stake  int64 // sent with Join; also the weight of this sprint
	left   int64 // stake minus penalties
	carry  int64 // bonus handed over at the start
	bonus  int64 // frozen when the sprint finishes
	payout int64 // what was sent back to the owner

	startedAt int64
	endsAt    int64
	windowAt  int64 // start of the running window
	checkedAt int64 // last check-in, 0 before the first one
	closedAt  int64

	entryAcc uint64

	checkIns int
	misses   int
	done     uint64   // a bit for each day (minute in the demo) that has a check-in
	log      []string // "<unix seconds> <words>", the latest LogKeep, oldest first
}

var (
	month = newPlan("month", "30 days", 30*day, day, 12*hour, 36*hour)
	demo  = newPlan("demo", "10 minutes", 10*60, 60, 60, 3*60)

	sprints avl.Tree // address -> *sprint, the latest one of each account

	treasury address // receives the bonus fee; fixed at deployment

	path string // of this realm, such as gno.land/r/<address>/bivr/v2
)

func newPlan(id, title string, length, unit, cooldown, window int64) *plan {
	return &plan{id: id, title: title, length: length, unit: unit, cooldown: cooldown, window: window}
}

func init(cur realm) {
	treasury = cur.Previous().Address()
	path = cur.PkgPath()
}

// Join starts a sprint in the "month" or "demo" plan. The ugnot sent with the
// call is the stake: between 0.1 and 5 GNOT. One running sprint per account.
func Join(cur realm, planID string) {
	who := userCaller(cur)
	p := mustPlan(planID)
	stake := attached()
	if stake < MinStake || stake > MaxStake {
		panic("stake must be between 0.1 and 5 GNOT")
	}
	if old := get(who); old != nil {
		old.p.catchUp()
		if old.status == StatusActive {
			panic("you already have a running sprint")
		}
		if !old.claimed {
			panic("claim your last sprint first")
		}
	}
	p.catchUp()

	now := time.Now().Unix()
	s := &sprint{
		owner:     who,
		p:         p,
		rec:       p.enroll(who, now),
		status:    StatusActive,
		stake:     stake,
		left:      stake,
		carry:     p.pending,
		startedAt: now,
		endsAt:    now + p.length,
		windowAt:  now,
		entryAcc:  p.acc,
	}
	p.pending = 0
	p.weight += stake
	p.held += stake
	p.joined++
	p.active++
	sprints.Set(who.String(), s)
	p.push(s)

	chain.Emit("Joined", "learner", who.String(), "plan", p.id, "stake", itoa(stake))
}

// CheckIn records a finished lesson: words is a comma separated list of what
// was learned. It restarts the window.
func CheckIn(cur realm, words string) {
	who := userCaller(cur)
	refuseCoins(cur)
	s := mustSprint(who)
	s.p.catchUp()
	s.mustBeActive()

	now := time.Now().Unix()
	if s.checkedAt > 0 && now < s.checkedAt+s.p.cooldown {
		panic("too soon: the next check-in opens in " + itoa(s.checkedAt+s.p.cooldown-now) + " seconds")
	}
	words = cleanWords(words)

	s.p.drop(s)
	s.checkedAt = now
	s.windowAt = now
	s.checkIns++
	s.done |= uint64(1) << uint((now-s.startedAt)/s.p.unit)
	s.remember(itoa(now) + " " + words)
	s.p.lesson(s.rec, wordCount(words), now)
	s.p.push(s)

	chain.Emit("CheckedIn", "learner", who.String(), "plan", s.p.id, "count", strconv.Itoa(s.checkIns))
}

// Quit ends a running sprint early. The caller gets back what is left of the
// stake minus 15%. The fee and any bonus go to the members who stay.
func Quit(cur realm) {
	who := userCaller(cur)
	refuseCoins(cur)
	s := mustSprint(who)
	s.p.catchUp()
	s.mustBeActive()

	p := s.p
	fee := share(s.left, QuitFeeBps)
	refund := s.left - fee
	forfeit := s.accrued()

	p.drop(s)
	p.weight -= s.stake
	p.active--
	p.quit++
	p.lost += fee
	p.reward(fee + forfeit)

	s.status = StatusQuit
	s.rec.streak = 0
	s.claimed = true
	s.payout = refund
	s.closedAt = time.Now().Unix()
	p.held -= refund

	chain.Emit("Quit", "learner", who.String(), "plan", p.id, "refund", itoa(refund), "fee", itoa(fee))
	send(cur, who, refund)
}

// Claim pays out a sprint that is over. A finished sprint gets what is left of
// the stake plus its bonus minus 15% of the bonus. A sprint that was put out
// for missing too much gets what is left of the stake.
func Claim(cur realm) {
	who := userCaller(cur)
	refuseCoins(cur)
	s := mustSprint(who)
	s.p.catchUp()
	if s.status == StatusActive {
		panic("this sprint is still running")
	}
	if s.claimed {
		panic("this sprint is already paid out")
	}

	fee := share(s.bonus, BonusFeeBps)
	pay := s.left + s.bonus - fee
	s.claimed = true
	s.payout = pay
	s.p.held -= pay + fee

	chain.Emit("Claimed", "learner", who.String(), "plan", s.p.id, "paid", itoa(pay), "fee", itoa(fee))
	send(cur, who, pay)
	send(cur, treasury, fee)
}

// Sponsor adds the ugnot sent with the call to the bonus of everybody who is
// running a sprint in that plan, split by stake.
func Sponsor(cur realm, planID string) {
	who := userCaller(cur)
	p := mustPlan(planID)
	amount := attached()
	if amount <= 0 || amount > MaxSponsor {
		panic("a sponsorship is at most 5 GNOT per call")
	}
	p.catchUp()
	p.held += amount
	p.sponsored += amount
	p.reward(amount)

	chain.Emit("Sponsored", "by", who.String(), "plan", p.id, "amount", itoa(amount))
}

// Sync replays the misses and sprint ends that are due in a plan, at most
// MaxEvents of them, and returns how many it applied. Anyone may call it.
func Sync(cur realm, planID string) int {
	refuseCoins(cur)
	n, _ := mustPlan(planID).replay(MaxEvents)
	return n
}

// remember keeps the line of a check-in, dropping the oldest one past LogKeep.
// The array is reused, so from then on a check-in adds almost no storage.
func (s *sprint) remember(line string) {
	if len(s.log) < LogKeep {
		s.log = append(s.log, line)
		return
	}
	copy(s.log, s.log[1:])
	s.log[LogKeep-1] = line
}

// logged splits a kept line into its time and words.
func logged(line string) (at, words string) {
	i := strings.IndexByte(line, ' ')
	return line[:i], line[i+1:]
}

// marks lists, counting from 1, the days (minutes in the demo) with a check-in.
func (s *sprint) marks() []string {
	out := []string{}
	for i := int64(0); i < s.p.length/s.p.unit; i++ {
		if s.done&(uint64(1)<<uint(i)) != 0 {
			out = append(out, itoa(i+1))
		}
	}
	return out
}

func get(who address) *sprint {
	if v := sprints.Get(who.String()); v != nil {
		return v.(*sprint)
	}
	return nil
}

func mustSprint(who address) *sprint {
	s := get(who)
	if s == nil {
		panic("you have no sprint: use Join")
	}
	return s
}

func (s *sprint) mustBeActive() {
	if s.status != StatusActive {
		panic("this sprint is " + s.status)
	}
}

func mustPlan(id string) *plan {
	switch id {
	case month.id:
		return month
	case demo.id:
		return demo
	}
	panic("plan must be month or demo")
}

// attached is the ugnot sent with this call.
func attached() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("send ugnot, and nothing else, with this call")
	}
	return sent[0].Amount
}

// userCaller names the account that signed a direct call. Coins sent with a
// call are only certain to be here when the caller is the signing account.
func userCaller(cur realm) address {
	if !cur.IsCurrent() {
		panic("unauthorized: realm token is not current")
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call this directly from your account")
	}
	return prev.Address()
}

// refuseCoins fails a direct call that carries coins to a function that takes
// none, so that they go back to the sender instead of staying here unrecorded.
func refuseCoins(cur realm) {
	if !cur.IsCurrent() {
		panic("unauthorized: realm token is not current")
	}
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("this call does not take coins")
	}
}

// cleanWords accepts 1 to 12 comma separated words or short phrases made of
// letters, digits, spaces, hyphens and apostrophes.
func cleanWords(s string) string {
	if !utf8.ValidString(s) || len(s) > MaxWords*MaxWordLen*4 {
		panic("words are not valid text")
	}
	out := []string{}
	for _, w := range strings.Split(s, ",") {
		w = strings.TrimSpace(w)
		if w == "" {
			continue
		}
		if utf8.RuneCountInString(w) > MaxWordLen {
			panic("a word is longer than 32 characters")
		}
		for _, r := range w {
			if !unicode.IsLetter(r) && !unicode.IsDigit(r) && r != ' ' && r != '-' && r != '\'' {
				panic("words may hold letters, digits, spaces, hyphens and apostrophes")
			}
		}
		out = append(out, w)
	}
	if len(out) == 0 || len(out) > MaxWords {
		panic("list between 1 and 12 words, separated by commas")
	}
	return strings.Join(out, ", ")
}

func itoa(n int64) string {
	return strconv.FormatInt(n, 10)
}
