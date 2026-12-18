// Package apprentice is a Gno course whose homework is graded by the chain.
//
// Lesson 1 is a call from your wallet. Lessons 2 and 3 are realms you deploy
// under your own namespace: when the chain activates them, their init hands
// the homework in, and this realm checks it. Only you can deploy under
// gno.land/r/<your address>, so the grader knows the work is yours. Lesson 4
// is answered by reading this realm's source.
package apprentice

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/sys/users"
)

const lessonCount = 4

// Learner is one student's transcript.
type Learner struct {
	Addr     address
	Nick     string
	Joined   int64             // block height of first contact
	Passed   [lessonCount]int64 // block height each lesson was passed, 0 if not yet
	Stall    string            // realm that passed lesson 2
	Measure  string            // realm that passed lesson 3
	Feedback string            // the grader's last message
	Attempts int               // homework hand-ins, passed or not
}

// Event is one graded hand-in, kept for the live feed.
type Event struct {
	Height  int64
	Learner string
	Lesson  int
	Passed  bool
	Realm   string // the realm that handed it in, if any
}

const feedSize = 50

var (
	learners  avl.Tree // address string -> *Learner
	order     []string // addresses in enrolment order
	graduates []string // addresses in the order they passed every lesson
	graded    int      // homework hand-ins graded, all lessons
	feed      []Event  // the latest graded hand-ins, oldest first
)

var (
	admin  address // the deployer; may only set the web app link
	webApp string  // optional link to the Apprentice web app
)

func init(cur realm) {
	admin = cur.Previous().Address()
}

// SetWebApp sets the link to the web app shown on the home page. Admin only.
func SetWebApp(cur realm, url string) {
	if cur.Previous().Address() != admin {
		panic("only the admin can set the web app link")
	}
	if url != "" && !strings.HasPrefix(url, "https://") {
		panic("the link must start with https://")
	}
	if len(url) > 120 || strings.ContainsAny(url, " \"'<>()[]\n") {
		panic("invalid link")
	}
	webApp = url
}

func record(addr address, lesson int, passed bool, realmPath string) {
	feed = append(feed, Event{Height: runtime.ChainHeight(), Learner: addr.String(), Lesson: lesson, Passed: passed, Realm: realmPath})
	if len(feed) > feedSize {
		feed = feed[len(feed)-feedSize:]
	}
}

// ---------------------------------------------------------------------------
// Lesson 1: Sign the guestbook. Called from a wallet.

// Enroll signs the tavern guestbook with a nickname and passes lesson 1.
// Calling it again changes the nickname.
func Enroll(cur realm, nick string) string {
	prev := cur.Previous()
	if prev.PkgPath() != "" {
		panic("sign the guestbook from your wallet, not from a realm")
	}
	nick = strings.TrimSpace(nick)
	if err := checkNick(nick); err != "" {
		panic(err)
	}
	l := learnerFor(prev.Address())
	l.Nick = nick
	graded++
	if l.Passed[0] == 0 {
		record(l.Addr, 1, true, "")
	}
	pass(l, 1)
	return "Welcome to the tavern, " + nick + ". Lesson 1 passed."
}

// ---------------------------------------------------------------------------
// Lesson 2: Open your stall. Called by a realm the learner deployed.

// OpenStall is called from the init of a realm you deployed under your own
// namespace. It passes lesson 2.
func OpenStall(cur realm) string {
	addr, path, err := realmCaller(cur)
	if err != "" {
		panic(err)
	}
	l := learnerFor(addr)
	l.Attempts++
	graded++
	if l.Passed[1] != 0 {
		// A second stall is fine, but it is not news: keep the first one,
		// and keep it out of the feed.
		l.Feedback = "Lesson 2 already passed: your stall " + l.Stall + " is open."
		return l.Feedback
	}
	l.Stall = path
	record(addr, 2, true, path)
	pass(l, 2)
	l.Feedback = "Lesson 2 passed: your stall " + path + " is open."
	return l.Feedback
}

// ---------------------------------------------------------------------------
// Lesson 3: Pour the right measure. The learner's realm hands in a function.

// Pour grades split, a function written in your own realm: given a tavern
// bill total and a number of guests, it must return what each guest pays,
// rounded up to the next unit. Wrong answers are recorded, not rejected, so a
// realm's init never fails because of them: fix your code and deploy it again
// under a new version path.
func Pour(cur realm, split func(total, guests int) int) string {
	addr, path, err := realmCaller(cur)
	if err != "" {
		panic(err)
	}
	if split == nil {
		panic("hand in a function")
	}
	l := learnerFor(addr)
	l.Attempts++
	graded++
	for _, c := range pourCases(path) {
		want := (c[0] + c[1] - 1) / c[1]
		if got := split(c[0], c[1]); got != want {
			l.Feedback = ufmt.Sprintf("Lesson 3 not yet: %s says split(%d, %d) = %d, but each guest owes %d. Fix it and deploy a new version.",
				path, c[0], c[1], got, want)
			chain.Emit("HomeworkFailed", "learner", addr.String(), "lesson", "3", "realm", path)
			record(addr, 3, false, path)
			return l.Feedback
		}
	}
	if l.Passed[2] != 0 {
		l.Feedback = "Lesson 3 already passed with " + l.Measure + ". This one pours right too."
		return l.Feedback
	}
	l.Measure = path
	record(addr, 3, true, path)
	pass(l, 3)
	l.Feedback = "Lesson 3 passed: " + path + " pours the right measure."
	return l.Feedback
}

// pourCases returns fixed edge cases plus cases derived from the block
// height and the handing-in realm, so a table of memorised answers fails.
func pourCases(path string) [][2]int {
	cases := [][2]int{{100, 4}, {101, 4}, {0, 3}, {7, 7}, {1, 3}, {99999, 1}}
	seed := hash(path) ^ uint64(runtime.ChainHeight())
	for i := 0; i < 6; i++ {
		seed = seed*6364136223846793005 + 1442695040888963407
		total := int(seed>>33) % 100000
		guests := int(seed>>17)%12 + 1
		cases = append(cases, [2]int{total, guests})
	}
	return cases
}

// ---------------------------------------------------------------------------
// Lesson 4: Read the recipe. Answered from a wallet after reading recipe.gno.

// Taste checks your answer to lesson 4: the recipe for your own ticket.
func Taste(cur realm, answer string) string {
	prev := cur.Previous()
	if prev.PkgPath() != "" {
		panic("answer from your wallet")
	}
	addr := prev.Address()
	l := getLearner(addr)
	if l == nil {
		panic("sign the guestbook first (lesson 1)")
	}
	graded++
	if strings.ToLower(strings.TrimSpace(answer)) != Recipe(Ticket(addr)) {
		panic("not quite: read recipe.gno again, and use your own ticket")
	}
	if l.Passed[3] == 0 {
		record(addr, 4, true, "")
	}
	pass(l, 4)
	l.Feedback = "Lesson 4 passed: you read the recipe straight from the chain."
	return l.Feedback
}

// ---------------------------------------------------------------------------
// Read API, for other realms that want to trust Apprentice graduates.

// HasPassed reports whether addr passed the given lesson (1-4).
func HasPassed(addr address, lesson int) bool {
	l := getLearner(addr)
	return l != nil && lesson >= 1 && lesson <= lessonCount && l.Passed[lesson-1] != 0
}

// PassedCount returns how many lessons addr has passed.
func PassedCount(addr address) int {
	l := getLearner(addr)
	if l == nil {
		return 0
	}
	return l.passedCount()
}

// Rank returns "", "Apprentice", "Journeyman" or "Master".
func Rank(addr address) string {
	l := getLearner(addr)
	if l == nil {
		return ""
	}
	return l.rank()
}

// Stats returns the number of learners, graduates and graded hand-ins.
func Stats() (learnerCount, graduateCount, gradedCount int) {
	return len(order), len(graduates), graded
}

// ---------------------------------------------------------------------------
// helpers

func (l *Learner) passedCount() int {
	n := 0
	for _, h := range l.Passed {
		if h != 0 {
			n++
		}
	}
	return n
}

func (l *Learner) rank() string {
	switch n := l.passedCount(); {
	case n == lessonCount:
		return "Master"
	case n >= 2:
		return "Journeyman"
	case n >= 1:
		return "Apprentice"
	}
	return ""
}

func getLearner(addr address) *Learner {
	v := learners.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Learner)
}

func learnerFor(addr address) *Learner {
	if l := getLearner(addr); l != nil {
		return l
	}
	s := addr.String()
	l := &Learner{Addr: addr, Nick: shortAddr(s), Joined: runtime.ChainHeight()}
	learners.Set(s, l)
	order = append(order, s)
	chain.Emit("Enrolled", "learner", s)
	return l
}

func pass(l *Learner, lesson int) {
	if l.Passed[lesson-1] != 0 {
		return
	}
	l.Passed[lesson-1] = runtime.ChainHeight()
	chain.Emit("LessonPassed", "learner", l.Addr.String(), "lesson", ufmt.Sprintf("%d", lesson))
	if l.passedCount() == lessonCount {
		graduates = append(graduates, l.Addr.String())
		chain.Emit("Graduated", "learner", l.Addr.String())
	}
}

// realmCaller returns the owner of the realm that called, and its path. The
// owner is the namespace the realm was deployed under: either an address or
// a name registered in r/sys/users. Only that owner can deploy there.
func realmCaller(cur realm) (address, string, string) {
	path := cur.Previous().PkgPath()
	if path == "" {
		return "", "", "hand homework in from a realm you deployed, not from your wallet"
	}
	const prefix = "gno.land/r/"
	if !strings.HasPrefix(path, prefix) {
		return "", "", "homework must come from a /r/ realm, not " + path
	}
	ns := strings.SplitN(strings.TrimPrefix(path, prefix), "/", 2)[0]
	if addr := address(ns); strings.HasPrefix(ns, "g1") && addr.IsValid() {
		return addr, path, ""
	}
	if data, _ := users.ResolveName(ns); data != nil && !data.IsDeleted() {
		return data.Addr(), path, ""
	}
	return "", "", "deploy your homework under gno.land/r/<your address>/..., not " + path
}

func checkNick(nick string) string {
	if len(nick) < 2 || len(nick) > 20 {
		return "nickname must be 2 to 20 characters"
	}
	for _, r := range nick {
		ok := r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '_' || r == '-'
		if !ok {
			return "nickname may only use letters, digits, _ and -"
		}
	}
	return ""
}

func shortAddr(s string) string {
	if len(s) <= 10 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

// hash is 64-bit FNV-1a.
func hash(s string) uint64 {
	h := uint64(14695981039346656037)
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= 1099511628211
	}
	return h
}
