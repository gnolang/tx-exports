// Package taverntrivia is Tavern Trivia: a daily commit-reveal quiz realm.
//
// Every UTC day has at most one scheduled question with four options. The
// curator commits to the correct answer with a SHA-256 hash when the
// question is created, so the answer cannot be changed after players commit.
// Players commit to their answer with their own hash (answer index + a
// private salt), so nobody can copy another player's answer. The next day
// the curator reveals the answer, and players claim points by opening their
// commitment. Correct answers earn points plus streak and early-claim
// bonuses. Seasons collect points over a fixed window and split a GNOT pot
// between the top three players.
//
// Built for the Gnome Tavern Hackathon (Gno.land).
package taverntrivia

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Scoring constants. A correct answer is worth BasePoints, plus a streak
// bonus of StreakStep per consecutive correct day (capped), plus an
// early-claim bonus for the first EarlySlots correct claims.
const (
	BasePoints  = 100
	StreakStep  = 10
	StreakCap   = 50
	EarlyBonus  = 20
	EarlySlots  = 10
	MaxTextLen  = 280
	MaxOptLen   = 80
	MaxCatLen   = 32
	MaxNameLen  = 64
	MinSeasonDy = 1
	MaxSeasonDy = 30
	DayLayout   = "2006-01-02"
)

// Question is one quiz question. AnswerHash is hex(sha256("index:salt")) of
// the correct option, committed by the curator at creation time.
type Question struct {
	ID           int
	Text         string
	Options      []string
	Category     string
	AnswerHash   string
	Day          string // scheduled UTC day "2006-01-02", "" when unscheduled
	Revealed     bool
	CorrectIndex int // -1 until revealed
	CommitCount  int
	CorrectClaim int // number of correct claims so far (drives early bonus)
	Demo         bool
	Proposer     address
}

// Commit is one player's locked answer for one question.
type Commit struct {
	Commitment string
	Claimed    bool
	Correct    bool
	Points     int
}

// Player is the persistent score record of one address.
type Player struct {
	Addr           address
	Points         int
	Streak         int
	BestStreak     int
	LastCorrectDay string
	Answered       int
	Correct        int
}

// Prize is one season payout slot.
type Prize struct {
	Addr      address
	Amount    int64
	Withdrawn bool
}

// Season is a points window with a GNOT pot split 50/30/20 at the end.
type Season struct {
	ID       int
	Name     string
	Creator  address
	StartDay string
	EndDay   string
	Pot      int64
	Ended    bool
	Prizes   []Prize
}

// Proposal is a community-submitted question awaiting curator approval.
type Proposal struct {
	ID         int
	Author     address
	Text       string
	Options    []string
	Category   string
	AnswerHash string
	Status     string // "pending", "approved", "rejected"
}

var (
	curator    address
	curatorSet bool

	questions    = avl.NewTree() // qid -> *Question
	schedule     = avl.NewTree() // day -> qid (int)
	commits      = avl.NewTree() // "qid:addr" -> *Commit
	players      = avl.NewTree() // addr -> *Player
	seasons      = avl.NewTree() // sid -> *Season
	seasonPoints = avl.NewTree() // "sid:addr" -> int
	proposals    = avl.NewTree() // pid -> *Proposal

	nextQID        int
	nextSeasonID   int
	nextProposalID int
)

// --- helpers ---------------------------------------------------------------

func pad(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func today() string {
	return time.Now().UTC().Format(DayLayout)
}

func prevDay(day string) string {
	t, err := time.Parse(DayLayout, day)
	if err != nil {
		return ""
	}
	return t.AddDate(0, 0, -1).Format(DayLayout)
}

func addDays(day string, n int) string {
	t, err := time.Parse(DayLayout, day)
	if err != nil {
		return ""
	}
	return t.AddDate(0, 0, n).Format(DayLayout)
}

func validDay(day string) bool {
	if len(day) != 10 {
		return false
	}
	_, err := time.Parse(DayLayout, day)
	return err == nil
}

func validHash(h string) bool {
	if len(h) != 64 {
		return false
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

// HashAnswer computes the commitment for an answer: hex(sha256("index:salt")).
// Players and the curator use the same helper; the salt stays off-chain
// until reveal/claim time.
func HashAnswer(index int, salt string) string {
	sum := sha256.Sum256([]byte(strconv.Itoa(index) + ":" + salt))
	return hex.EncodeToString(sum[:])
}

func getQuestion(qid int) *Question {
	v := questions.Get(pad(qid))
	if v == nil {
		return nil
	}
	return v.(*Question)
}

func getPlayer(addr address) *Player {
	v := players.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Player)
}

func getOrCreatePlayer(addr address) *Player {
	p := getPlayer(addr)
	if p == nil {
		p = &Player{Addr: addr}
		players.Set(addr.String(), p)
	}
	return p
}

func getSeason(sid int) *Season {
	v := seasons.Get(pad(sid))
	if v == nil {
		return nil
	}
	return v.(*Season)
}

func commitKey(qid int, addr address) string {
	return pad(qid) + ":" + addr.String()
}

func assertCurator(cur realm) {
	if !curatorSet {
		panic("curator not set: call ClaimCurator first")
	}
	if cur.Previous().Address() != curator {
		panic("only the curator can do that")
	}
}

func validateQuestionInput(text, o0, o1, o2, o3, answerHash, category string) []string {
	if len(strings.TrimSpace(text)) == 0 {
		panic("question text is empty")
	}
	if len(text) > MaxTextLen {
		panic("question text too long")
	}
	opts := []string{o0, o1, o2, o3}
	for _, o := range opts {
		if len(strings.TrimSpace(o)) == 0 {
			panic("every option must be non-empty")
		}
		if len(o) > MaxOptLen {
			panic("option too long")
		}
	}
	if !validHash(answerHash) {
		panic("answerHash must be 64 lowercase hex chars (see HashAnswer)")
	}
	if len(category) > MaxCatLen {
		panic("category too long")
	}
	return opts
}

// --- curator ---------------------------------------------------------------

// ClaimCurator sets the caller as curator. It can be called exactly once,
// right after deployment, by the deployer.
func ClaimCurator(cur realm) {
	if curatorSet {
		panic("curator already set")
	}
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call can claim the curator role")
	}
	curator = cur.Previous().Address()
	curatorSet = true
	chain.Emit("CuratorClaimed", "curator", curator.String())
}

// TransferCurator hands the curator role to a new address.
func TransferCurator(cur realm, next address) {
	assertCurator(cur)
	if next == "" {
		panic("next curator address is empty")
	}
	curator = next
	chain.Emit("CuratorTransferred", "curator", next.String())
}

// Curator returns the current curator address (zero when unset).
func Curator() address {
	return curator
}

// --- questions -------------------------------------------------------------

// AddQuestion adds a question to the bank. answerHash must be
// HashAnswer(correctIndex, curatorSalt); the salt is revealed later.
func AddQuestion(cur realm, text, o0, o1, o2, o3, answerHash, category string) int {
	assertCurator(cur)
	return addQuestion(text, o0, o1, o2, o3, answerHash, category, curator)
}

func addQuestion(text, o0, o1, o2, o3, answerHash, category string, proposer address) int {
	opts := validateQuestionInput(text, o0, o1, o2, o3, answerHash, category)
	nextQID++
	q := &Question{
		ID:           nextQID,
		Text:         text,
		Options:      opts,
		Category:     category,
		AnswerHash:   answerHash,
		CorrectIndex: -1,
		Proposer:     proposer,
	}
	questions.Set(pad(q.ID), q)
	chain.Emit("QuestionAdded", "qid", strconv.Itoa(q.ID), "category", category)
	return q.ID
}

// AddDemoQuestion adds a demo question that may be revealed on its own day
// once at least one player has committed, so the full loop can be shown in
// one sitting. Demo salts are published in the README on purpose.
func AddDemoQuestion(cur realm, text, o0, o1, o2, o3, answerHash, category string) int {
	assertCurator(cur)
	id := addQuestion(text, o0, o1, o2, o3, answerHash, category, curator)
	getQuestion(id).Demo = true
	return id
}

// ScheduleQuestion assigns a bank question to a UTC day (today or later).
// One question per day.
func ScheduleQuestion(cur realm, qid int, day string) {
	assertCurator(cur)
	scheduleQuestion(qid, day)
}

func scheduleQuestion(qid int, day string) {
	q := getQuestion(qid)
	if q == nil {
		panic("question not found")
	}
	if q.Day != "" {
		panic("question already scheduled")
	}
	if !validDay(day) {
		panic("day must be YYYY-MM-DD")
	}
	if day < today() {
		panic("cannot schedule in the past")
	}
	if schedule.Has(day) {
		panic("that day already has a question")
	}
	q.Day = day
	schedule.Set(day, qid)
	chain.Emit("QuestionScheduled", "qid", strconv.Itoa(qid), "day", day)
}

// CommitAnswer locks the caller's answer for today's question. commitment
// must be HashAnswer(myIndex, mySalt); keep the salt for ClaimPoints.
func CommitAnswer(cur realm, qid int, commitment string) {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call can commit an answer")
	}
	q := getQuestion(qid)
	if q == nil {
		panic("question not found")
	}
	if q.Day == "" {
		panic("question is not scheduled")
	}
	if q.Day != today() {
		panic("answers can only be committed on the question's day")
	}
	if q.Revealed {
		panic("answer already revealed")
	}
	if !validHash(commitment) {
		panic("commitment must be 64 lowercase hex chars (see HashAnswer)")
	}
	caller := cur.Previous().Address()
	key := commitKey(qid, caller)
	if commits.Has(key) {
		panic("already committed for this question")
	}
	commits.Set(key, &Commit{Commitment: commitment})
	q.CommitCount++
	chain.Emit("AnswerCommitted", "qid", strconv.Itoa(qid), "player", caller.String())
}

// RevealAnswer opens the correct answer. Allowed the day after the
// question's day, or on the same day for demo questions with at least one
// commit. The (index, salt) pair must match the committed answer hash.
func RevealAnswer(cur realm, qid int, correctIndex int, salt string) {
	assertCurator(cur)
	q := getQuestion(qid)
	if q == nil {
		panic("question not found")
	}
	if q.Day == "" {
		panic("question is not scheduled")
	}
	if q.Revealed {
		panic("answer already revealed")
	}
	if correctIndex < 0 || correctIndex > 3 {
		panic("correctIndex must be 0..3")
	}
	now := today()
	if now <= q.Day && !(q.Demo && q.CommitCount >= 1) {
		panic("too early to reveal: wait until the day after the question")
	}
	if HashAnswer(correctIndex, salt) != q.AnswerHash {
		panic("reveal does not match the committed answer hash")
	}
	q.Revealed = true
	q.CorrectIndex = correctIndex
	chain.Emit("AnswerRevealed", "qid", strconv.Itoa(qid), "correctIndex", strconv.Itoa(correctIndex))
}

// ClaimPoints opens the caller's commitment after the reveal and awards
// points. Returns the points earned (0 for a wrong answer).
func ClaimPoints(cur realm, qid int, answerIndex int, salt string) int {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call can claim points")
	}
	q := getQuestion(qid)
	if q == nil {
		panic("question not found")
	}
	if !q.Revealed {
		panic("answer not revealed yet")
	}
	if answerIndex < 0 || answerIndex > 3 {
		panic("answerIndex must be 0..3")
	}
	caller := cur.Previous().Address()
	v := commits.Get(commitKey(qid, caller))
	if v == nil {
		panic("no commitment found for this question")
	}
	c := v.(*Commit)
	if c.Claimed {
		panic("points already claimed")
	}
	if HashAnswer(answerIndex, salt) != c.Commitment {
		panic("opening does not match your commitment")
	}
	c.Claimed = true

	p := getOrCreatePlayer(caller)
	p.Answered++
	points := 0
	if answerIndex == q.CorrectIndex {
		c.Correct = true
		// Streak: consecutive question days answered correctly.
		if p.LastCorrectDay == prevDay(q.Day) {
			p.Streak++
		} else {
			p.Streak = 1
		}
		if p.Streak > p.BestStreak {
			p.BestStreak = p.Streak
		}
		p.LastCorrectDay = q.Day
		p.Correct++
		bonus := (p.Streak - 1) * StreakStep
		if bonus > StreakCap {
			bonus = StreakCap
		}
		points = BasePoints + bonus
		if q.CorrectClaim < EarlySlots {
			points += EarlyBonus
		}
		q.CorrectClaim++
	} else {
		p.Streak = 0
	}
	c.Points = points
	p.Points += points

	// Season points count when the question day falls inside a live season.
	if points > 0 {
		if s := seasonForDay(q.Day); s != nil && !s.Ended {
			key := pad(s.ID) + ":" + caller.String()
			curPts := 0
			if sv := seasonPoints.Get(key); sv != nil {
				curPts = sv.(int)
			}
			seasonPoints.Set(key, curPts+points)
		}
	}

	chain.Emit("PointsClaimed",
		"qid", strconv.Itoa(qid),
		"player", caller.String(),
		"points", strconv.Itoa(points))
	return points
}

// --- seasons ---------------------------------------------------------------

func seasonForDay(day string) *Season {
	var found *Season
	seasons.Iterate("", "", func(key string, value any) bool {
		s := value.(*Season)
		if day >= s.StartDay && day <= s.EndDay {
			found = s
			return true
		}
		return false
	})
	return found
}

// CreateSeason starts a season today lasting `days` days (inclusive). The
// ugnot sent with the call becomes the pot. Returns the season id.
func CreateSeason(cur realm, name string, days int) int {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call can create a season")
	}
	if len(strings.TrimSpace(name)) == 0 || len(name) > MaxNameLen {
		panic("season name must be 1..64 chars")
	}
	if days < MinSeasonDy || days > MaxSeasonDy {
		panic("season length must be 1..30 days")
	}
	pot := unsafe.OriginSend().AmountOf("ugnot")
	if pot <= 0 {
		panic("send ugnot with the call to fund the season pot")
	}
	start := today()
	nextSeasonID++
	s := &Season{
		ID:       nextSeasonID,
		Name:     name,
		Creator:  cur.Previous().Address(),
		StartDay: start,
		EndDay:   addDays(start, days-1),
		Pot:      pot,
	}
	seasons.Set(pad(s.ID), s)
	chain.Emit("SeasonCreated",
		"sid", strconv.Itoa(s.ID),
		"pot", strconv.FormatInt(pot, 10),
		"endDay", s.EndDay)
	return s.ID
}

// EndSeason locks a finished season and splits its pot 50/30/20 between the
// top three scorers. Rounding dust and unassigned shares go to rank 1. With
// no scorers at all, the whole pot becomes refundable to the creator.
func EndSeason(cur realm, sid int) {
	s := getSeason(sid)
	if s == nil {
		panic("season not found")
	}
	if s.Ended {
		panic("season already ended")
	}
	if today() <= s.EndDay {
		panic("season is still running")
	}

	type scored struct {
		addr   address
		points int
	}
	var table []scored
	prefix := pad(sid) + ":"
	seasonPoints.Iterate(prefix, prefix+"~", func(key string, value any) bool {
		pts := value.(int)
		if pts > 0 {
			table = append(table, scored{addr: address(key[len(prefix):]), points: pts})
		}
		return false
	})
	// Sort by points desc, then address asc for determinism.
	for i := 0; i < len(table); i++ {
		for j := i + 1; j < len(table); j++ {
			if table[j].points > table[i].points ||
				(table[j].points == table[i].points && table[j].addr.String() < table[i].addr.String()) {
				table[i], table[j] = table[j], table[i]
			}
		}
	}

	s.Ended = true
	if len(table) == 0 {
		s.Prizes = []Prize{{Addr: s.Creator, Amount: s.Pot}}
		chain.Emit("SeasonEnded", "sid", strconv.Itoa(sid), "winners", "0")
		return
	}
	shares := []int64{50, 30, 20}
	n := len(table)
	if n > 3 {
		n = 3
	}
	var assigned int64
	prizes := make([]Prize, n)
	for i := 0; i < n; i++ {
		amt := s.Pot * shares[i] / 100
		prizes[i] = Prize{Addr: table[i].addr, Amount: amt}
		assigned += amt
	}
	prizes[0].Amount += s.Pot - assigned
	s.Prizes = prizes
	chain.Emit("SeasonEnded", "sid", strconv.Itoa(sid), "winners", strconv.Itoa(n))
}

// WithdrawPrize pays the caller's prize (or creator refund) for an ended
// season. Returns the amount paid in ugnot.
func WithdrawPrize(cur realm, sid int) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call can withdraw a prize")
	}
	s := getSeason(sid)
	if s == nil {
		panic("season not found")
	}
	if !s.Ended {
		panic("season not ended yet")
	}
	caller := cur.Previous().Address()
	for i := range s.Prizes {
		if s.Prizes[i].Addr == caller {
			if s.Prizes[i].Withdrawn {
				panic("prize already withdrawn")
			}
			amt := s.Prizes[i].Amount
			s.Prizes[i].Withdrawn = true
			b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
			b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin("ugnot", amt)))
			chain.Emit("PrizeWithdrawn",
				"sid", strconv.Itoa(sid),
				"player", caller.String(),
				"amount", strconv.FormatInt(amt, 10))
			return amt
		}
	}
	panic("no prize for this address in this season")
}

// --- community proposals ---------------------------------------------------

// ProposeQuestion lets anyone suggest a question. The answer hash hides the
// correct option exactly like curator questions.
func ProposeQuestion(cur realm, text, o0, o1, o2, o3, answerHash, category string) int {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call can propose a question")
	}
	opts := validateQuestionInput(text, o0, o1, o2, o3, answerHash, category)
	nextProposalID++
	p := &Proposal{
		ID:         nextProposalID,
		Author:     cur.Previous().Address(),
		Text:       text,
		Options:    opts,
		Category:   category,
		AnswerHash: answerHash,
		Status:     "pending",
	}
	proposals.Set(pad(p.ID), p)
	chain.Emit("QuestionProposed", "pid", strconv.Itoa(p.ID), "author", p.Author.String())
	return p.ID
}

// ApproveProposal moves a pending proposal into the question bank.
func ApproveProposal(cur realm, pid int) int {
	assertCurator(cur)
	v := proposals.Get(pad(pid))
	if v == nil {
		panic("proposal not found")
	}
	p := v.(*Proposal)
	if p.Status != "pending" {
		panic("proposal already decided")
	}
	p.Status = "approved"
	qid := addQuestion(p.Text, p.Options[0], p.Options[1], p.Options[2], p.Options[3],
		p.AnswerHash, p.Category, p.Author)
	chain.Emit("ProposalApproved", "pid", strconv.Itoa(pid), "qid", strconv.Itoa(qid))
	return qid
}

// RejectProposal marks a pending proposal as rejected.
func RejectProposal(cur realm, pid int) {
	assertCurator(cur)
	v := proposals.Get(pad(pid))
	if v == nil {
		panic("proposal not found")
	}
	p := v.(*Proposal)
	if p.Status != "pending" {
		panic("proposal already decided")
	}
	p.Status = "rejected"
	chain.Emit("ProposalRejected", "pid", strconv.Itoa(pid))
}

// --- demo seed -------------------------------------------------------------

// SeedDemo schedules three demo questions (today, tomorrow, +2 days) so the
// full loop can be played immediately. Demo salts are public by design and
// documented in the README; production questions must use secret salts.
func SeedDemo(cur realm) {
	assertCurator(cur)
	type seed struct {
		text string
		opts [4]string
		ans  int
		salt string
		cat  string
	}
	seeds := []seed{
		{
			text: "Which language is Gno based on?",
			opts: [4]string{"Rust", "Go", "Solidity", "Python"},
			ans:  1, salt: "demo-salt-1", cat: "Gno",
		},
		{
			text: "How many ugnot make one GNOT?",
			opts: [4]string{"1,000", "100,000", "1,000,000", "1,000,000,000"},
			ans:  2, salt: "demo-salt-2", cat: "Gno",
		},
		{
			text: "In Tavern Trivia, what stops a player from copying another player's answer?",
			opts: [4]string{"A password", "The commit hash hides every answer until reveal", "A moderator", "Nothing"},
			ans:  1, salt: "demo-salt-3", cat: "Tavern",
		},
	}
	base := today()
	for i, sd := range seeds {
		id := addQuestion(sd.text, sd.opts[0], sd.opts[1], sd.opts[2], sd.opts[3],
			HashAnswer(sd.ans, sd.salt), sd.cat, curator)
		getQuestion(id).Demo = true
		scheduleQuestion(id, addDays(base, i))
	}
	chain.Emit("DemoSeeded", "questions", strconv.Itoa(len(seeds)))
}

// --- views -----------------------------------------------------------------

// Today returns the realm's current UTC day.
func Today() string {
	return today()
}

// QuestionCount returns how many questions exist in the bank.
func QuestionCount() int {
	return questions.Size()
}

// PlayerPoints returns the all-time points of an address (0 when unknown).
func PlayerPoints(addr address) int {
	p := getPlayer(addr)
	if p == nil {
		return 0
	}
	return p.Points
}

// HasCommitted reports whether an address committed to a question.
func HasCommitted(qid int, addr address) bool {
	return commits.Has(commitKey(qid, addr))
}

// SeasonPot returns the pot of a season in ugnot (0 when unknown).
func SeasonPot(sid int) int64 {
	s := getSeason(sid)
	if s == nil {
		return 0
	}
	return s.Pot
}
