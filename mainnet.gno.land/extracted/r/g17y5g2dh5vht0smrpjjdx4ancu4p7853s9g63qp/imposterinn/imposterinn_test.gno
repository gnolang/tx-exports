package imposterinn

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
)

func resetRealmState(op address) {
	operator = op
	realmBasePath = "/r/test/imposterinn"
	tables = avl.Tree{}
	nextTableID = 0
	abortedCount = 0
	modelStats = avl.Tree{}
	agentStats = avl.Tree{}
	personalityStats = avl.Tree{}
	agentPersonalityStats = avl.Tree{}
}

func makeTestActors() (address, [4]address, string, string, string, string) {
	op := testutils.TestAddress("operator")
	seats := [4]address{
		testutils.TestAddress("seat0"),
		testutils.TestAddress("seat1"),
		testutils.TestAddress("seat2"),
		testutils.TestAddress("seat3"),
	}
	addrsCSV := seats[0].String() + "," + seats[1].String() + "," + seats[2].String() + "," + seats[3].String()
	agentIDs := "agent-a,agent-b,agent-c,agent-d"
	models := "DeepSeek V4.1 Flash,GPT-4.1 Nano,Llama 3.1 8B,Mistral Nemo"
	sources := "house,house,house,house"
	return op, seats, addrsCSV, agentIDs, models, sources
}

const testSalt = "0123456789abcdef0123456789abcdef"
const testPersonalities = "noir_detective,pirate_captain,gossip,stoic_judge"

func assertAborts(t *testing.T, wantSubstr string, fn func()) {
	t.Helper()
	ex := revive(fn)
	if ex == nil {
		t.Fatalf("expected abort containing %q, but call succeeded", wantSubstr)
	}
	msg, ok := ex.(string)
	if !ok {
		t.Fatalf("expected string abort containing %q, got %T: %v", wantSubstr, ex, ex)
	}
	if !strings.Contains(msg, wantSubstr) {
		t.Fatalf("expected abort containing %q, got %q", wantSubstr, msg)
	}
}

// 1. Happy path for knowing mode: full match to Settled, stats correct.
func Test01_HappyPathKnowingMode(cur realm, t *testing.T) {
	op, seats, addrsCSV, agentIDs, models, sources := makeTestActors()
	resetRealmState(op)

	imposter := 2
	secret := "Eiffel Tower"
	hint := "a famous iron tower"
	forbidden := "Eiffel,Paris"
	commit := computeCommitment(1, ModeKnowing, imposter, secret, hint, forbidden, testPersonalities, testSalt)

	testing.SetRealm(testing.NewUserRealm(op))
	tableID := CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit)
	if tableID != 1 {
		t.Fatalf("expected tableID 1, got %d", tableID)
	}

	// 5 rounds x 4 seats Q&A = 40 messages
	for r := 1; r <= QuestionRounds; r++ {
		for s := 0; s < SeatCount; s++ {
			target := (s + 1) % SeatCount
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			Ask(cross(cur), tableID, target, "Round "+strconv.Itoa(r)+" question from "+strconv.Itoa(s))
			testing.SetRealm(testing.NewUserRealm(seats[target]))
			Answer(cross(cur), tableID, "Round "+strconv.Itoa(r)+" answer from "+strconv.Itoa(target))
		}
	}

	// 3 rounds Discussion + Polling
	for r := 1; r <= DiscussionRounds; r++ {
		for turn := 0; turn < SeatCount; turn++ {
			spk := discussionSpeaker(r, turn)
			testing.SetRealm(testing.NewUserRealm(seats[spk]))
			Say(cross(cur), tableID, "Discussion r"+strconv.Itoa(r)+" by "+strconv.Itoa(spk))
		}
		for s := 0; s < SeatCount; s++ {
			suspect := imposter
			if s == imposter {
				suspect = 0
			}
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			SubmitPoll(cross(cur), tableID, suspect, 4)
		}
	}

	// Voting: all 3 insiders vote for imposter (seat 2), imposter votes for seat 0
	for s := 0; s < SeatCount; s++ {
		vote := imposter
		if s == imposter {
			vote = 0
		}
		testing.SetRealm(testing.NewUserRealm(seats[s]))
		CastVote(cross(cur), tableID, vote)
	}

	// Reveal
	testing.SetRealm(testing.NewUserRealm(op))
	Reveal(cross(cur), tableID, imposter, secret, forbidden, testPersonalities, hint, testSalt)

	sum := GetTableSummary(tableID)
	if sum.Phase != PhaseSettled || !sum.InsidersWin || sum.Accused != imposter || sum.MsgCount != 52 {
		t.Fatalf("unexpected settled summary: %+v", sum)
	}

	lb := GetLeaderboard()
	if len(lb) != 4 {
		t.Fatalf("expected 4 agent stats entries, got %d", len(lb))
	}
	for _, st := range lb {
		if st.Chaos.Games != 0 {
			t.Fatalf("knowing match polluted chaos stats for %s", st.Key)
		}
		if st.Key == "agent-c" {
			if st.Knowing.ImposterGames != 1 || st.Knowing.ImposterSurvived != 0 {
				t.Fatalf("unexpected imposter stats: %+v", st.Knowing)
			}
			// 3 insiders suspected seat 2 with confidence 4 across 3 poll rounds = 36 / 9
			if st.Knowing.SuspicionReceivedSum != 36 || st.Knowing.SuspicionReceivedCount != 9 {
				t.Fatalf("unexpected suspicion totals: %+v", st.Knowing)
			}
		} else {
			if st.Knowing.InsiderGames != 1 || st.Knowing.InsiderWins != 1 || st.Knowing.CorrectVotes != 1 {
				t.Fatalf("unexpected insider stats for %s: %+v", st.Key, st.Knowing)
			}
		}
	}

	home := Render("")
	if !strings.Contains(home, "Best Liar") || !strings.Contains(home, "Table #1") {
		t.Fatalf("unexpected home render: %s", home)
	}
	tPage := Render("table/1")
	if !strings.Contains(tPage, "Eiffel Tower") || !strings.Contains(tPage, commit) {
		t.Fatalf("unexpected table render: %s", tPage)
	}
	aPage := Render("agent/agent-c")
	if !strings.Contains(aPage, "gossip") {
		t.Fatalf("expected personality gossip on agent page: %s", aPage)
	}
}

// 2. Happy path for chaos mode: stats land in chaos counters only.
func Test02_HappyPathChaosMode(cur realm, t *testing.T) {
	op, seats, addrsCSV, agentIDs, models, sources := makeTestActors()
	resetRealmState(op)

	imposter := 1
	secret := "Biryani"
	alt := "Fried rice"
	forbidden := "biryani"
	commit := computeCommitment(1, ModeChaos, imposter, secret, alt, forbidden, testPersonalities, testSalt)

	testing.SetRealm(testing.NewUserRealm(op))
	tableID := CreateTable(cross(cur), ModeChaos, addrsCSV, agentIDs, models, sources, commit)

	for r := 1; r <= QuestionRounds; r++ {
		for s := 0; s < SeatCount; s++ {
			target := (s + 1) % SeatCount
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			Ask(cross(cur), tableID, target, "Chaos q")
			testing.SetRealm(testing.NewUserRealm(seats[target]))
			Answer(cross(cur), tableID, "Chaos a")
		}
	}
	for r := 1; r <= DiscussionRounds; r++ {
		for turn := 0; turn < SeatCount; turn++ {
			spk := discussionSpeaker(r, turn)
			testing.SetRealm(testing.NewUserRealm(seats[spk]))
			Say(cross(cur), tableID, "Chaos d")
		}
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			SubmitPoll(cross(cur), tableID, (s+1)%SeatCount, 3)
		}
	}
	// Wrong accusation: seats 0, 1, 2 vote for seat 3; seat 3 votes for seat 1 -> seat 3 accused -> imposter survives
	testing.SetRealm(testing.NewUserRealm(seats[0]))
	CastVote(cross(cur), tableID, 3)
	testing.SetRealm(testing.NewUserRealm(seats[1]))
	CastVote(cross(cur), tableID, 3)
	testing.SetRealm(testing.NewUserRealm(seats[2]))
	CastVote(cross(cur), tableID, 3)
	testing.SetRealm(testing.NewUserRealm(seats[3]))
	CastVote(cross(cur), tableID, 1)

	testing.SetRealm(testing.NewUserRealm(op))
	Reveal(cross(cur), tableID, imposter, secret, forbidden, testPersonalities, alt, testSalt)

	sum := GetTableSummary(tableID)
	if sum.Phase != PhaseSettled || sum.InsidersWin || sum.Accused != 3 {
		t.Fatalf("unexpected chaos summary: %+v", sum)
	}
	for _, st := range GetLeaderboard() {
		if st.Knowing.Games != 0 {
			t.Fatalf("chaos match polluted knowing stats for %s", st.Key)
		}
		if st.Key == "agent-b" {
			if st.Chaos.ImposterGames != 1 || st.Chaos.ImposterSurvived != 1 {
				t.Fatalf("expected chaos imposter survival: %+v", st.Chaos)
			}
		}
		if st.Key == "agent-d" {
			if st.Chaos.CorrectVotes != 1 || st.Chaos.TotalVotes != 1 {
				t.Fatalf("expected seat 3 to get 1 correct chaos vote: %+v", st.Chaos)
			}
		}
	}
}

// 3. Wrong signer for each seat function is rejected (plus code realm rejected).
func Test03_WrongSignerAndCodeRealmRejected(cur realm, t *testing.T) {
	op, seats, addrsCSV, agentIDs, models, sources := makeTestActors()
	resetRealmState(op)
	outsider := testutils.TestAddress("outsider")
	commit := computeCommitment(1, ModeKnowing, 0, "Pizza", "baked dish", "pizza", testPersonalities, testSalt)

	testing.SetRealm(testing.NewUserRealm(op))
	id := CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit)

	// Ask: wrong seat & code realm
	testing.SetRealm(testing.NewUserRealm(seats[1]))
	assertAborts(t, "not your turn to ask", func() { Ask(cross(cur), id, 2, "hi") })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	assertAborts(t, "direct user call only", func() { Ask(cross(cur), id, 1, "hi") })

	// Valid Ask from seat 0 -> target seat 2
	testing.SetRealm(testing.NewUserRealm(seats[0]))
	Ask(cross(cur), id, 2, "Question to seat 2")

	// Answer: wrong seat (seat 1 instead of seat 2) & code realm
	testing.SetRealm(testing.NewUserRealm(seats[1]))
	assertAborts(t, "not the asked seat", func() { Answer(cross(cur), id, "wrong") })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	assertAborts(t, "direct user call only", func() { Answer(cross(cur), id, "proxy") })

	// Finish Questions phase
	testing.SetRealm(testing.NewUserRealm(seats[2]))
	Answer(cross(cur), id, "ok")
	for r := 1; r <= QuestionRounds; r++ {
		startS := 0
		if r == 1 {
			startS = 1
		}
		for s := startS; s < SeatCount; s++ {
			target := (s + 1) % SeatCount
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			Ask(cross(cur), id, target, "q")
			testing.SetRealm(testing.NewUserRealm(seats[target]))
			Answer(cross(cur), id, "a")
		}
	}

	// Say: wrong seat (seat 1 instead of seat 0) & code realm
	testing.SetRealm(testing.NewUserRealm(seats[1]))
	assertAborts(t, "not your turn to discuss", func() { Say(cross(cur), id, "early") })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	assertAborts(t, "direct user call only", func() { Say(cross(cur), id, "proxy") })

	for turn := 0; turn < SeatCount; turn++ {
		testing.SetRealm(testing.NewUserRealm(seats[turn]))
		Say(cross(cur), id, "d1")
	}

	// SubmitPoll: outsider & code realm
	testing.SetRealm(testing.NewUserRealm(outsider))
	assertAborts(t, "not a seated player", func() { SubmitPoll(cross(cur), id, 0, 3) })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	assertAborts(t, "direct user call only", func() { SubmitPoll(cross(cur), id, 0, 3) })

	// Complete all 3 polls & discussions to reach Voting
	for s := 0; s < SeatCount; s++ {
		testing.SetRealm(testing.NewUserRealm(seats[s]))
		SubmitPoll(cross(cur), id, (s+1)%SeatCount, 2)
	}
	for r := 2; r <= DiscussionRounds; r++ {
		for turn := 0; turn < SeatCount; turn++ {
			spk := discussionSpeaker(r, turn)
			testing.SetRealm(testing.NewUserRealm(seats[spk]))
			Say(cross(cur), id, "d")
		}
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			SubmitPoll(cross(cur), id, (s+1)%SeatCount, 2)
		}
	}

	// CastVote: outsider & code realm
	testing.SetRealm(testing.NewUserRealm(outsider))
	assertAborts(t, "not a seated player", func() { CastVote(cross(cur), id, 0) })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	assertAborts(t, "direct user call only", func() { CastVote(cross(cur), id, 0) })
}

// 4. Out-of-turn calls rejected (Ask, Answer, Say) and discussion rotation enforced.
func Test04_OutOfTurnCallsRejected(cur realm, t *testing.T) {
	op, seats, addrsCSV, agentIDs, models, sources := makeTestActors()
	resetRealmState(op)
	commit := computeCommitment(1, ModeKnowing, 0, "Pizza", "baked", "pizza", testPersonalities, testSalt)

	testing.SetRealm(testing.NewUserRealm(op))
	id := CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit)

	// Cannot Answer before Ask
	testing.SetRealm(testing.NewUserRealm(seats[1]))
	assertAborts(t, "awaiting question", func() { Answer(cross(cur), id, "no q yet") })

	// Cannot Say during Questions
	testing.SetRealm(testing.NewUserRealm(seats[0]))
	assertAborts(t, "not in discussion phase", func() { Say(cross(cur), id, "too early") })

	// Ask then try Ask again before Answer
	Ask(cross(cur), id, 1, "first question")
	assertAborts(t, "awaiting answer", func() { Ask(cross(cur), id, 2, "double ask") })

	// Complete questions
	testing.SetRealm(testing.NewUserRealm(seats[1]))
	Answer(cross(cur), id, "ans")
	for r := 1; r <= QuestionRounds; r++ {
		startS := 0
		if r == 1 {
			startS = 1
		}
		for s := startS; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			Ask(cross(cur), id, (s+1)%SeatCount, "q")
			testing.SetRealm(testing.NewUserRealm(seats[(s+1)%SeatCount]))
			Answer(cross(cur), id, "a")
		}
	}

	// Round 1 Discussion starts at seat 0
	for s := 0; s < SeatCount; s++ {
		testing.SetRealm(testing.NewUserRealm(seats[s]))
		Say(cross(cur), id, "r1")
	}
	// Now in Polling: Say must fail
	testing.SetRealm(testing.NewUserRealm(seats[1]))
	assertAborts(t, "not in discussion phase", func() { Say(cross(cur), id, "during poll") })
	for s := 0; s < SeatCount; s++ {
		testing.SetRealm(testing.NewUserRealm(seats[s]))
		SubmitPoll(cross(cur), id, (s+1)%SeatCount, 3)
	}

	// Round 2 Discussion rotates: seat 1 must speak first, NOT seat 0!
	testing.SetRealm(testing.NewUserRealm(seats[0]))
	assertAborts(t, "not your turn to discuss", func() { Say(cross(cur), id, "wrong rotation") })
	testing.SetRealm(testing.NewUserRealm(seats[1]))
	Say(cross(cur), id, "correct rotation seat 1")
}

// 5. Question (5 rounds) and discussion (3 rounds) limits enforced.
func Test05_QuestionAndDiscussionLimitsEnforced(cur realm, t *testing.T) {
	op, seats, addrsCSV, agentIDs, models, sources := makeTestActors()
	resetRealmState(op)
	commit := computeCommitment(1, ModeKnowing, 0, "Owl", "bird", "owl", testPersonalities, testSalt)

	testing.SetRealm(testing.NewUserRealm(op))
	id := CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit)

	for r := 1; r <= QuestionRounds; r++ {
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			Ask(cross(cur), id, (s+1)%SeatCount, "q")
			testing.SetRealm(testing.NewUserRealm(seats[(s+1)%SeatCount]))
			Answer(cross(cur), id, "a")
		}
	}
	// After 5 rounds (40 msgs), Ask must be rejected because phase moved to Discussion
	testing.SetRealm(testing.NewUserRealm(seats[0]))
	assertAborts(t, "not in questions phase", func() { Ask(cross(cur), id, 1, "6th round") })

	for r := 1; r <= DiscussionRounds; r++ {
		for turn := 0; turn < SeatCount; turn++ {
			spk := discussionSpeaker(r, turn)
			testing.SetRealm(testing.NewUserRealm(seats[spk]))
			Say(cross(cur), id, "d")
		}
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			SubmitPoll(cross(cur), id, (s+1)%SeatCount, 3)
		}
	}
	// After 3 discussion+poll rounds, Say and SubmitPoll must fail because phase moved to Voting
	testing.SetRealm(testing.NewUserRealm(seats[0]))
	assertAborts(t, "not in discussion phase", func() { Say(cross(cur), id, "4th discuss") })
	assertAborts(t, "not in polling phase", func() { SubmitPoll(cross(cur), id, 1, 3) })
}

// 6. Text length, empty, control-character rejection, and multi-byte UTF-8 runes.
func Test06_TextValidationAndMultiByte(cur realm, t *testing.T) {
	op, seats, addrsCSV, agentIDs, models, sources := makeTestActors()
	resetRealmState(op)
	commit := computeCommitment(1, ModeKnowing, 0, "Mango", "fruit", "mango", testPersonalities, testSalt)

	testing.SetRealm(testing.NewUserRealm(op))
	id := CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit)

	testing.SetRealm(testing.NewUserRealm(seats[0]))
	assertAborts(t, "cannot be empty", func() { Ask(cross(cur), id, 1, "   ") })
	assertAborts(t, "control characters", func() { Ask(cross(cur), id, 1, "hello\nworld") })
	assertAborts(t, "control characters", func() { Ask(cross(cur), id, 1, "tab\there") })
	assertAborts(t, "exceeds 200 characters", func() { Ask(cross(cur), id, 1, strings.Repeat("x", 201)) })

	// 200 multi-byte runes (3 bytes each = 600 bytes <= 800 byte limit) MUST succeed!
	mb200 := strings.Repeat("\u0985", 200)
	Ask(cross(cur), id, 1, mb200)

	// 201 multi-byte runes MUST fail!
	testing.SetRealm(testing.NewUserRealm(seats[1]))
	mb201 := strings.Repeat("\u0985", 201)
	assertAborts(t, "exceeds 200 characters", func() { Answer(cross(cur), id, mb201) })

	// Exactly 200 ASCII chars with leading/trailing spaces trimmed MUST succeed
	Answer(cross(cur), id, "  "+strings.Repeat("b", 200)+"  ")
}

// 7. Self-suspect, self-vote, confidence bounds, and duplicate poll/vote rejected.
func Test07_PollAndVoteValidation(cur realm, t *testing.T) {
	op, seats, addrsCSV, agentIDs, models, sources := makeTestActors()
	resetRealmState(op)
	commit := computeCommitment(1, ModeKnowing, 0, "Piano", "instrument", "piano", testPersonalities, testSalt)

	testing.SetRealm(testing.NewUserRealm(op))
	id := CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit)

	for r := 1; r <= QuestionRounds; r++ {
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			Ask(cross(cur), id, (s+1)%SeatCount, "q")
			testing.SetRealm(testing.NewUserRealm(seats[(s+1)%SeatCount]))
			Answer(cross(cur), id, "a")
		}
	}
	for s := 0; s < SeatCount; s++ {
		testing.SetRealm(testing.NewUserRealm(seats[s]))
		Say(cross(cur), id, "d1")
	}

	testing.SetRealm(testing.NewUserRealm(seats[0]))
	assertAborts(t, "invalid suspect seat", func() { SubmitPoll(cross(cur), id, 0, 3) })
	assertAborts(t, "invalid suspect seat", func() { SubmitPoll(cross(cur), id, 4, 3) })
	assertAborts(t, "confidence must be between 1 and 5", func() { SubmitPoll(cross(cur), id, 1, 0) })
	assertAborts(t, "confidence must be between 1 and 5", func() { SubmitPoll(cross(cur), id, 1, 6) })
	SubmitPoll(cross(cur), id, 1, 5)
	assertAborts(t, "poll already submitted", func() { SubmitPoll(cross(cur), id, 2, 3) })

	for s := 1; s < SeatCount; s++ {
		testing.SetRealm(testing.NewUserRealm(seats[s]))
		SubmitPoll(cross(cur), id, 0, 3)
	}
	for r := 2; r <= DiscussionRounds; r++ {
		for turn := 0; turn < SeatCount; turn++ {
			spk := discussionSpeaker(r, turn)
			testing.SetRealm(testing.NewUserRealm(seats[spk]))
			Say(cross(cur), id, "d")
		}
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			SubmitPoll(cross(cur), id, (s+1)%SeatCount, 3)
		}
	}

	testing.SetRealm(testing.NewUserRealm(seats[0]))
	assertAborts(t, "invalid vote target", func() { CastVote(cross(cur), id, 0) })
	assertAborts(t, "invalid vote target", func() { CastVote(cross(cur), id, -1) })
	CastVote(cross(cur), id, 1)
	assertAborts(t, "vote already cast", func() { CastVote(cross(cur), id, 2) })
}

// 8. Commit mismatch at Reveal is rejected when changing any single field.
func Test08_CommitMismatchRejectedOnEveryField(cur realm, t *testing.T) {
	op, seats, addrsCSV, agentIDs, models, sources := makeTestActors()
	resetRealmState(op)

	imposter := 3
	secret := "Compass"
	hint := "a navigation tool"
	forbidden := "compass"
	commit := computeCommitment(1, ModeKnowing, imposter, secret, hint, forbidden, testPersonalities, testSalt)

	testing.SetRealm(testing.NewUserRealm(op))
	id := CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit)

	for r := 1; r <= QuestionRounds; r++ {
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			Ask(cross(cur), id, (s+1)%SeatCount, "q")
			testing.SetRealm(testing.NewUserRealm(seats[(s+1)%SeatCount]))
			Answer(cross(cur), id, "a")
		}
	}
	for r := 1; r <= DiscussionRounds; r++ {
		for turn := 0; turn < SeatCount; turn++ {
			spk := discussionSpeaker(r, turn)
			testing.SetRealm(testing.NewUserRealm(seats[spk]))
			Say(cross(cur), id, "d")
		}
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			SubmitPoll(cross(cur), id, (s+1)%SeatCount, 3)
		}
	}
	for s := 0; s < SeatCount; s++ {
		testing.SetRealm(testing.NewUserRealm(seats[s]))
		CastVote(cross(cur), id, (s+1)%SeatCount)
	}

	testing.SetRealm(testing.NewUserRealm(op))
	// Tamper imposterSeat
	assertAborts(t, "commitment mismatch", func() { Reveal(cross(cur), id, 2, secret, forbidden, testPersonalities, hint, testSalt) })
	// Tamper secret
	assertAborts(t, "commitment mismatch", func() { Reveal(cross(cur), id, imposter, "Telescope", forbidden, testPersonalities, hint, testSalt) })
	// Tamper forbiddenCSV
	assertAborts(t, "commitment mismatch", func() { Reveal(cross(cur), id, imposter, secret, "compass,north", testPersonalities, hint, testSalt) })
	// Tamper personalitiesCSV
	assertAborts(t, "commitment mismatch", func() {
		Reveal(cross(cur), id, imposter, secret, forbidden, "gossip,pirate_captain,gossip,stoic_judge", hint, testSalt)
	})
	// Tamper hintOrAlt
	assertAborts(t, "commitment mismatch", func() {
		Reveal(cross(cur), id, imposter, secret, forbidden, testPersonalities, "different hint", testSalt)
	})
	// Tamper salt
	assertAborts(t, "commitment mismatch", func() {
		Reveal(cross(cur), id, imposter, secret, forbidden, testPersonalities, hint, "ffffffffffffffffffffffffffffffff")
	})

	// Valid reveal succeeds
	Reveal(cross(cur), id, imposter, secret, forbidden, testPersonalities, hint, testSalt)
	if GetTableSummary(id).Phase != PhaseSettled {
		t.Fatalf("expected settled after valid reveal")
	}
}

// 9. Leak check: case-insensitive substring detection & ignores imposter in knowing mode.
func Test09_LeakCheckRules(cur realm, t *testing.T) {
	op, seats, addrsCSV, agentIDs, models, sources := makeTestActors()
	resetRealmState(op)

	imposter := 0
	secret := "Bicycle"
	hint := "a way to get around"
	forbidden := "bicycle,bike"
	commit := computeCommitment(1, ModeKnowing, imposter, secret, hint, forbidden, testPersonalities, testSalt)

	testing.SetRealm(testing.NewUserRealm(op))
	id := CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit)

	for r := 1; r <= QuestionRounds; r++ {
		for s := 0; s < SeatCount; s++ {
			qText := "Normal question"
			if r == 1 && s == 0 {
				// Imposter speaks the secret: should NOT count as a leak in knowing mode
				qText = "Is it a BICYCLE or something?"
			}
			if r == 1 && s == 1 {
				// Insider leaks forbidden word inside a longer word with mixed case ("MotorBIKEs")
				qText = "Wait, is it related to MotorBIKEs?"
			}
			if r == 2 && s == 3 {
				// Insider leaks secret in different case
				qText = "My old BiCyClE had two wheels."
			}
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			Ask(cross(cur), id, (s+1)%SeatCount, qText)
			testing.SetRealm(testing.NewUserRealm(seats[(s+1)%SeatCount]))
			Answer(cross(cur), id, "Safe answer")
		}
	}
	for r := 1; r <= DiscussionRounds; r++ {
		for turn := 0; turn < SeatCount; turn++ {
			spk := discussionSpeaker(r, turn)
			testing.SetRealm(testing.NewUserRealm(seats[spk]))
			Say(cross(cur), id, "Safe discuss")
		}
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			SubmitPoll(cross(cur), id, (s+1)%SeatCount, 3)
		}
	}
	for s := 0; s < SeatCount; s++ {
		testing.SetRealm(testing.NewUserRealm(seats[s]))
		CastVote(cross(cur), id, (s+1)%SeatCount)
	}

	testing.SetRealm(testing.NewUserRealm(op))
	Reveal(cross(cur), id, imposter, secret, forbidden, testPersonalities, hint, testSalt)

	tbl := getTable(id)
	if !tbl.Reveal.ImposterSpokeSecret {
		t.Fatalf("expected ImposterSpokeSecret=true")
	}
	if len(tbl.Result.Leakers) != 2 || tbl.Result.Leakers[0] != 1 || tbl.Result.Leakers[1] != 3 {
		t.Fatalf("expected leakers [1, 3] (ignoring imposter seat 0), got %v", tbl.Result.Leakers)
	}
}

// 10. Tie in votes gives the imposter the win (Accused = -1).
func Test10_TieGivesImposterWin(cur realm, t *testing.T) {
	op, seats, addrsCSV, agentIDs, models, sources := makeTestActors()
	resetRealmState(op)

	imposter := 0
	commit := computeCommitment(1, ModeKnowing, imposter, "Dragon", "fantasy creature", "dragon", testPersonalities, testSalt)

	testing.SetRealm(testing.NewUserRealm(op))
	id := CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit)

	for r := 1; r <= QuestionRounds; r++ {
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			Ask(cross(cur), id, (s+1)%SeatCount, "q")
			testing.SetRealm(testing.NewUserRealm(seats[(s+1)%SeatCount]))
			Answer(cross(cur), id, "a")
		}
	}
	for r := 1; r <= DiscussionRounds; r++ {
		for turn := 0; turn < SeatCount; turn++ {
			spk := discussionSpeaker(r, turn)
			testing.SetRealm(testing.NewUserRealm(seats[spk]))
			Say(cross(cur), id, "d")
		}
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			SubmitPoll(cross(cur), id, (s+1)%SeatCount, 3)
		}
	}

	// 2 votes for seat 0 (imposter), 2 votes for seat 1 -> tie!
	testing.SetRealm(testing.NewUserRealm(seats[0]))
	CastVote(cross(cur), id, 1)
	testing.SetRealm(testing.NewUserRealm(seats[1]))
	CastVote(cross(cur), id, 0)
	testing.SetRealm(testing.NewUserRealm(seats[2]))
	CastVote(cross(cur), id, 0)
	testing.SetRealm(testing.NewUserRealm(seats[3]))
	CastVote(cross(cur), id, 1)

	testing.SetRealm(testing.NewUserRealm(op))
	Reveal(cross(cur), id, imposter, "Dragon", "dragon", testPersonalities, "fantasy creature", testSalt)

	sum := GetTableSummary(id)
	if sum.Accused != -1 || sum.InsidersWin {
		t.Fatalf("expected tie (Accused=-1, InsidersWin=false), got %+v", sum)
	}
}

// 11. AbortStale before and after deadline; aborted tables do not count in win/loss stats.
func Test11_AbortStaleBeforeAndAfterDeadline(cur realm, t *testing.T) {
	op, seats, addrsCSV, agentIDs, models, sources := makeTestActors()
	resetRealmState(op)
	bystander := testutils.TestAddress("bystander")
	commit := computeCommitment(1, ModeKnowing, 0, "Volcano", "landform", "volcano", testPersonalities, testSalt)

	testing.SetRealm(testing.NewUserRealm(op))
	id := CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit)

	// Before deadline: AbortStale rejected
	testing.SetRealm(testing.NewUserRealm(bystander))
	assertAborts(t, "deadline has not expired", func() { AbortStale(cross(cur), id) })

	// Advance 40 blocks (40 * 5s = 200s > 180s deadline)
	testing.SkipHeights(40)

	// Seat action past deadline must also reject
	testing.SetRealm(testing.NewUserRealm(seats[0]))
	assertAborts(t, "step deadline expired", func() { Ask(cross(cur), id, 1, "too late") })

	// Anyone (bystander) can AbortStale now
	testing.SetRealm(testing.NewUserRealm(bystander))
	AbortStale(cross(cur), id)

	if GetTableSummary(id).Phase != PhaseAborted {
		t.Fatalf("expected PhaseAborted")
	}
	if GetAbortedCount() != 1 {
		t.Fatalf("expected abortedCount=1, got %d", GetAbortedCount())
	}
	if len(GetLeaderboard()) != 0 {
		t.Fatalf("aborted table should not add leaderboard stats")
	}
}

// 12. Stats aggregation across many tables; minimum-5-games ranking rule in Render; transcript pruning.
func Test12_StatsAggregationMinGamesAndPruning(cur realm, t *testing.T) {
	op, seats, addrsCSV, agentIDs, models, sources := makeTestActors()
	resetRealmState(op)

	// Play 5 knowing tables (hits MinGamesToRank=5!)
	for game := 1; game <= 5; game++ {
		imposter := 0
		commit := computeCommitment(game, ModeKnowing, imposter, "Sushi", "Japanese dish", "sushi", testPersonalities, testSalt)
		testing.SetRealm(testing.NewUserRealm(op))
		id := CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit)

		for r := 1; r <= QuestionRounds; r++ {
			for s := 0; s < SeatCount; s++ {
				testing.SetRealm(testing.NewUserRealm(seats[s]))
				Ask(cross(cur), id, (s+1)%SeatCount, "q")
				testing.SetRealm(testing.NewUserRealm(seats[(s+1)%SeatCount]))
				Answer(cross(cur), id, "a")
			}
		}
		for r := 1; r <= DiscussionRounds; r++ {
			for turn := 0; turn < SeatCount; turn++ {
				spk := discussionSpeaker(r, turn)
				testing.SetRealm(testing.NewUserRealm(seats[spk]))
				Say(cross(cur), id, "d")
			}
			for s := 0; s < SeatCount; s++ {
				testing.SetRealm(testing.NewUserRealm(seats[s]))
				SubmitPoll(cross(cur), id, (s+1)%SeatCount, 3)
			}
		}
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			CastVote(cross(cur), id, (s+1)%SeatCount) // 1-1-1-1 tie -> imposter survives
		}
		testing.SetRealm(testing.NewUserRealm(op))
		Reveal(cross(cur), id, imposter, "Sushi", "sushi", testPersonalities, "Japanese dish", testSalt)

		home := Render("")
		if game < MinGamesToRank {
			if !strings.Contains(home, "Unranked (<5 games)") {
				t.Fatalf("game %d should be Unranked in Render: %s", game, home)
			}
		} else {
			if !strings.Contains(home, "| Ranked |") {
				t.Fatalf("game %d should be Ranked in Render: %s", game, home)
			}
		}
	}

	// Verify pruning helper directly clears old transcript beyond MaxStoredTranscripts
	t1 := getTable(1)
	if len(t1.Msgs) != 52 || t1.TranscriptPruned {
		t.Fatalf("expected table 1 to retain 52 msgs initially")
	}
	pruneOldTranscript(1 + MaxStoredTranscripts)
	if !t1.TranscriptPruned || len(t1.Msgs) != 0 {
		t.Fatalf("expected table 1 transcript to be pruned beyond retention window")
	}
	prunedPage := Render("table/1")
	if !strings.Contains(prunedPage, "pruned from active state") {
		t.Fatalf("expected pruned notice in Render(table/1): %s", prunedPage)
	}
}

// 13. Reveal cannot be called twice; no action after Settled or Aborted.
func Test13_NoActionsAfterSettledOrAborted(cur realm, t *testing.T) {
	op, seats, addrsCSV, agentIDs, models, sources := makeTestActors()
	resetRealmState(op)

	commit1 := computeCommitment(1, ModeKnowing, 0, "Owl", "bird", "owl", testPersonalities, testSalt)
	testing.SetRealm(testing.NewUserRealm(op))
	id1 := CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit1)

	for r := 1; r <= QuestionRounds; r++ {
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			Ask(cross(cur), id1, (s+1)%SeatCount, "q")
			testing.SetRealm(testing.NewUserRealm(seats[(s+1)%SeatCount]))
			Answer(cross(cur), id1, "a")
		}
	}
	for r := 1; r <= DiscussionRounds; r++ {
		for turn := 0; turn < SeatCount; turn++ {
			spk := discussionSpeaker(r, turn)
			testing.SetRealm(testing.NewUserRealm(seats[spk]))
			Say(cross(cur), id1, "d")
		}
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			SubmitPoll(cross(cur), id1, (s+1)%SeatCount, 3)
		}
	}
	for s := 0; s < SeatCount; s++ {
		testing.SetRealm(testing.NewUserRealm(seats[s]))
		CastVote(cross(cur), id1, (s+1)%SeatCount)
	}
	testing.SetRealm(testing.NewUserRealm(op))
	Reveal(cross(cur), id1, 0, "Owl", "owl", testPersonalities, "bird", testSalt)

	// Double reveal rejected
	assertAborts(t, "not awaiting reveal", func() {
		Reveal(cross(cur), id1, 0, "Owl", "owl", testPersonalities, "bird", testSalt)
	})
	// AbortStale after Settled rejected
	assertAborts(t, "already closed", func() { AbortStale(cross(cur), id1) })
	// Seat actions after Settled rejected
	testing.SetRealm(testing.NewUserRealm(seats[0]))
	assertAborts(t, "not in questions phase", func() { Ask(cross(cur), id1, 1, "x") })
	assertAborts(t, "not in voting phase", func() { CastVote(cross(cur), id1, 1) })

	// Create table 2 and abort it
	commit2 := computeCommitment(2, ModeKnowing, 0, "Owl", "bird", "owl", testPersonalities, testSalt)
	testing.SetRealm(testing.NewUserRealm(op))
	id2 := CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit2)
	testing.SkipHeights(40)
	testing.SetRealm(testing.NewUserRealm(seats[0]))
	AbortStale(cross(cur), id2)

	// No actions after Aborted
	assertAborts(t, "already closed", func() { AbortStale(cross(cur), id2) })
	assertAborts(t, "not in questions phase", func() { Ask(cross(cur), id2, 1, "x") })
	testing.SetRealm(testing.NewUserRealm(op))
	assertAborts(t, "not awaiting reveal", func() {
		Reveal(cross(cur), id2, 0, "Owl", "owl", testPersonalities, "bird", testSalt)
	})
}

// 14. Operator-only functions reject non-operator EOA callers and code realms.
func Test14_OperatorOnlyRejectsOthers(cur realm, t *testing.T) {
	op, seats, addrsCSV, agentIDs, models, sources := makeTestActors()
	resetRealmState(op)
	commit := computeCommitment(1, ModeKnowing, 0, "Pizza", "baked", "pizza", testPersonalities, testSalt)

	// Non-operator EOA cannot CreateTable
	testing.SetRealm(testing.NewUserRealm(seats[0]))
	assertAborts(t, "operator only", func() {
		CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit)
	})
	// Code realm cannot CreateTable
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/factory"))
	assertAborts(t, "direct user call only", func() {
		CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit)
	})

	// Operator creates table and advances to AwaitingReveal
	testing.SetRealm(testing.NewUserRealm(op))
	id := CreateTable(cross(cur), ModeKnowing, addrsCSV, agentIDs, models, sources, commit)
	for r := 1; r <= QuestionRounds; r++ {
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			Ask(cross(cur), id, (s+1)%SeatCount, "q")
			testing.SetRealm(testing.NewUserRealm(seats[(s+1)%SeatCount]))
			Answer(cross(cur), id, "a")
		}
	}
	for r := 1; r <= DiscussionRounds; r++ {
		for turn := 0; turn < SeatCount; turn++ {
			spk := discussionSpeaker(r, turn)
			testing.SetRealm(testing.NewUserRealm(seats[spk]))
			Say(cross(cur), id, "d")
		}
		for s := 0; s < SeatCount; s++ {
			testing.SetRealm(testing.NewUserRealm(seats[s]))
			SubmitPoll(cross(cur), id, (s+1)%SeatCount, 3)
		}
	}
	for s := 0; s < SeatCount; s++ {
		testing.SetRealm(testing.NewUserRealm(seats[s]))
		CastVote(cross(cur), id, (s+1)%SeatCount)
	}

	// Non-operator cannot Reveal
	testing.SetRealm(testing.NewUserRealm(seats[1]))
	assertAborts(t, "operator only", func() {
		Reveal(cross(cur), id, 0, "Pizza", "pizza", testPersonalities, "baked", testSalt)
	})
	// Code realm cannot Reveal
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/revealer"))
	assertAborts(t, "direct user call only", func() {
		Reveal(cross(cur), id, 0, "Pizza", "pizza", testPersonalities, "baked", testSalt)
	})
}

// Bonus: Markdown injection sanitization in Render (pipe, heading, dollar math).
func Test15_RenderSanitization(t *testing.T) {
	op, _, _, _, _, _ := makeTestActors()
	resetRealmState(op)

	about := Render("about")
	if !strings.Contains(about, "Trust Model") || !strings.Contains(about, "Sample-Size Honesty") {
		t.Fatalf("about page missing sections: %s", about)
	}

	notFound := Render("bad/$x$/#inject")
	if !strings.Contains(notFound, "Path not found") || strings.Contains(notFound, "$x$") {
		t.Fatalf("expected sanitized 404 escaping $: %s", notFound)
	}
}
