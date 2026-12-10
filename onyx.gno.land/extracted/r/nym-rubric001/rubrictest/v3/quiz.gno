package rubrictest

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	jury "gno.land/p/nym-rubric001/jurytest/v3"
)

// Domain qualification quiz. The owner fills a bank of gold questions per
// domain. Each question is stored with the sha256 of its right answer and
// nothing else, never the answer itself. A rater takes a quiz of QuizSize
// questions picked from the bank; QuizPass right answers earn the domain's
// badge (provisional, see levels.gno). Wrong attempts are limited: after a
// failed attempt the rater waits QuizCooldown blocks, and after
// QuizMaxFails failures in a row the domain is locked for QuizLock blocks.
//
// Honest limit: because the realm itself checks answers, the stored hash
// lets anyone try each option (there are at most 4) and learn the answer. The
// hash keeps answers out of plain sight; it does not make them secret. The
// protection that holds is the attempt limit, the provisional badge, and the
// automatic withdrawal of a badge whose holder keeps disagreeing with the
// final rulings. For a stronger quiz, grade off chain and grant the badge.

const (
	QuizSize      = 10
	QuizPass      = 8
	QuizMaxFails  = 3
	QuizCooldown  = 1500   // blocks (about 1.6 hours) between attempts
	QuizLock      = 155000 // blocks (about 7 days) after QuizMaxFails failures
	MaxQuestions  = 60
	maxQuestionLen = 300
	maxOptionsLen  = 200
)

type question struct {
	text    string
	options string // 2 to 4 choices separated by "|"
	hash    string // hex sha256 of AnswerPreimage(domain, id, answer index)
}

type quizRec struct {
	attempts  int
	fails     int
	lastAt    int64
	lockUntil int64
}

var (
	questionBank map[string][]*question
	quizRecs     map[string]*quizRec // domain/address
)

func initQuiz() {
	questionBank = map[string][]*question{}
	quizRecs = map[string]*quizRec{}
}

// AnswerHash is the value to store for a question: hex sha256 of
// "domain:id:answerIndex" (answerIndex counts options from 0, id is the
// question's number in its domain's bank, from 0).
func AnswerHash(domain string, id, answer int) string {
	return jury.SecretHash(domain + ":" + strconv.Itoa(id) + ":" + strconv.Itoa(answer))
}

// AddQuestion adds a gold question to a domain's bank. options is 2 to 4
// choices separated by "|". answerHash is AnswerHash(domain, id, right
// answer) for the id this question will get (QuestionCount before adding).
// Owner only.
func AddQuestion(cur realm, domain, text, options, answerHash string) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	if !isDomain(domain) {
		panic("unknown domain")
	}
	if len(text) < 5 || len(text) > maxQuestionLen {
		panic("the question must be 5 to 300 characters")
	}
	n := len(strings.Split(options, "|"))
	if len(options) > maxOptionsLen || n < 2 || n > 4 {
		panic("give 2 to 4 options separated by |, at most 200 characters")
	}
	if len(answerHash) != 64 {
		panic("answerHash must be 64 hex characters")
	}
	if len(questionBank[domain]) >= MaxQuestions {
		panic("the bank is full")
	}
	questionBank[domain] = append(questionBank[domain], &question{text: text, options: options, hash: answerHash})
	chain.Emit("AddQuestion", "domain", domain, "id", strconv.Itoa(len(questionBank[domain])-1))
}

// QuestionCount is the size of a domain's bank.
func QuestionCount(domain string) int { return len(questionBank[domain]) }

// QuizQuestion is one question of an attempt. The right answer is not here.
type QuizQuestion struct {
	ID      int
	Text    string
	Options string
}

func quizKey(domain string, who address) string { return domain + "/" + who.String() }

// pickQuiz returns the bank positions of who's next attempt: QuizSize
// distinct questions, chosen from who's address and attempt number.
func pickQuiz(domain string, who address, attempt int) []int {
	n := len(questionBank[domain])
	idx := make([]int, n)
	for i := range idx {
		idx[i] = i
	}
	seed := jury.SecretHash(domain + "|" + who.String() + "|" + strconv.Itoa(attempt))
	for i := 0; i < QuizSize; i++ {
		// 8 hex characters per draw from the seed, extended by rehashing
		if (i*8)+8 > len(seed) {
			seed = jury.SecretHash(seed)
		}
		off := (i * 8) % (len(seed) - 7)
		var v int
		for _, ch := range seed[off : off+8] {
			d := int(ch - '0')
			if ch >= 'a' {
				d = int(ch-'a') + 10
			}
			v = v*16 + d
		}
		j := i + v%(n-i)
		idx[i], idx[j] = idx[j], idx[i]
	}
	return idx[:QuizSize]
}

// QuizFor returns the questions of who's next attempt in domain.
func QuizFor(who address, domain string) []QuizQuestion {
	if len(questionBank[domain]) < QuizSize {
		return nil
	}
	rec := quizRecs[quizKey(domain, who)]
	attempt := 0
	if rec != nil {
		attempt = rec.attempts
	}
	var out []QuizQuestion
	for _, id := range pickQuiz(domain, who, attempt) {
		q := questionBank[domain][id]
		out = append(out, QuizQuestion{ID: id, Text: q.text, Options: q.options})
	}
	return out
}

// QuizStatus says when who may next take the domain's quiz (0 = now) and
// how many failures count against the limit.
type QuizStatus struct {
	Fails       int
	NextAttempt int64 // block height; 0 when allowed now
	Locked      bool  // true while the long lock after QuizMaxFails failures runs
	Passed      bool  // holds the badge now
}

func QuizStatusOf(who address, domain string) QuizStatus {
	st := QuizStatus{Passed: BadgeSource(domain, who) != ""}
	rec := quizRecs[quizKey(domain, who)]
	if rec == nil {
		return st
	}
	now := runtime.ChainHeight()
	st.Fails = rec.fails
	if rec.lockUntil > now {
		st.NextAttempt, st.Locked = rec.lockUntil, true
	} else if next := rec.lastAt + QuizCooldown; rec.fails > 0 && next > now {
		st.NextAttempt = next
	}
	return st
}

// SubmitQuiz answers the attempt QuizFor shows: answers is QuizSize option
// numbers separated by commas, counted from 0, in the same order as the
// questions. Returns true when QuizPass or more are right and the badge was
// granted. The number right is not revealed.
func SubmitQuiz(cur realm, domain, answers string) bool {
	caller := cur.Previous().Address()
	noCoins(cur)
	if getRater(caller) == nil {
		panic("register as a rater first")
	}
	if !isDomain(domain) {
		panic("unknown domain")
	}
	if len(questionBank[domain]) < QuizSize {
		panic("this domain has no quiz yet")
	}
	key := quizKey(domain, caller)
	if autoRevoked[badgeKey(domain, caller)] {
		panic("your badge was withdrawn for low accuracy: ask the owner")
	}
	if BadgeSource(domain, caller) != "" {
		panic("you already hold this badge")
	}
	rec := quizRecs[key]
	if rec == nil {
		rec = &quizRec{}
		quizRecs[key] = rec
	}
	now := runtime.ChainHeight()
	if rec.lockUntil > now {
		panic("too many failed attempts: locked until block " + strconv.FormatInt(rec.lockUntil, 10))
	}
	if rec.fails > 0 && now < rec.lastAt+QuizCooldown {
		panic("wait until block " + strconv.FormatInt(rec.lastAt+QuizCooldown, 10) + " for the next attempt")
	}
	parts := strings.Split(answers, ",")
	if len(parts) != QuizSize {
		panic("give " + strconv.Itoa(QuizSize) + " answers separated by commas")
	}
	ids := pickQuiz(domain, caller, rec.attempts)
	right := 0
	for i, p := range parts {
		a, err := strconv.Atoi(strings.TrimSpace(p))
		if err != nil || a < 0 || a > 3 {
			panic("each answer must be an option number from 0 to 3")
		}
		if AnswerHash(domain, ids[i], a) == questionBank[domain][ids[i]].hash {
			right++
		}
	}
	rec.attempts++
	rec.lastAt = now
	if right >= QuizPass {
		rec.fails = 0
		badges[badgeKey(domain, caller)] = BadgeQuiz
		chain.Emit("Quiz", "rater", caller.String(), "domain", domain, "passed", "true")
		return true
	}
	rec.fails++
	if rec.fails >= QuizMaxFails {
		rec.lockUntil = now + QuizLock
		rec.fails = 0
	}
	chain.Emit("Quiz", "rater", caller.String(), "domain", domain, "passed", "false")
	return false
}
