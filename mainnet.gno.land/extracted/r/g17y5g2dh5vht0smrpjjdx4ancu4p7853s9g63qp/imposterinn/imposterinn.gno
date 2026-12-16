package imposterinn

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

// CreateTable creates a new 4-seat game table with a pre-play SHA-256 commitment.
// Operator EOA only. Returns the new table ID and starts the table in PhaseQuestions.
func CreateTable(
	cur realm,
	mode int,
	seatAddrsCSV string,
	agentIDsCSV string,
	modelLabelsCSV string,
	sourcesCSV string,
	commit string,
) int {
	requireOperator(0, cur)

	if mode != ModeKnowing && mode != ModeChaos {
		panic("invalid mode")
	}
	validateCommitHex(commit)

	addrStrs := parseCSV4(seatAddrsCSV, "seatAddrs")
	agentIDs := parseCSV4(agentIDsCSV, "agentIDs")
	modelLabels := parseCSV4(modelLabelsCSV, "modelLabels")
	sources := parseCSV4(sourcesCSV, "sources")

	var seats [4]Seat
	for i := 0; i < SeatCount; i++ {
		a := address(addrStrs[i])
		if !a.IsValid() {
			panic("invalid seat address at index " + strconv.Itoa(i))
		}
		for j := 0; j < i; j++ {
			if seats[j].Addr == a {
				panic("duplicate seat address")
			}
		}
		if sources[i] != "house" && sources[i] != "byok" {
			panic("invalid seat source")
		}
		validateSlug(agentIDs[i], "agentID")
		seats[i] = Seat{
			Idx:        i,
			Addr:       a,
			AgentID:    agentIDs[i],
			ModelLabel: modelLabels[i],
			Source:     sources[i],
		}
	}

	nextTableID++
	id := nextTableID
	now := time.Now().Unix()

	t := &Table{
		ID:            id,
		Mode:          mode,
		Phase:         PhaseQuestions,
		Seats:         seats,
		Commit:        commit,
		Votes:         [4]int{-1, -1, -1, -1},
		Round:         1,
		Turn:          0,
		ExpectAnswer:  false,
		PendingTarget: -1,
		CreatedAtUnix: now,
		DeadlineUnix:  now + StepTimeoutSeconds,
	}
	tables.Set(padID(id), t)

	chain.Emit(
		"TableCreated",
		"tableId", strconv.Itoa(id),
		"mode", strconv.Itoa(mode),
		"commit", commit,
	)
	return id
}

// Ask posts a question from the active seat to another seat during PhaseQuestions.
// Must be signed directly by the active seat's registered EOA address.
func Ask(cur realm, tableID int, to int, text string) {
	caller := requireDirectUser(0, cur)
	t := getTable(tableID)
	if t.Phase != PhaseQuestions {
		panic("not in questions phase")
	}
	checkStepNotExpired(t)
	if t.ExpectAnswer {
		panic("awaiting answer, not question")
	}
	if caller != t.Seats[t.Turn].Addr {
		panic("not your turn to ask")
	}
	if to < 0 || to >= SeatCount || to == t.Turn {
		panic("invalid question target")
	}

	clean := validateText(text)
	seq := len(t.Msgs) + 1
	t.Msgs = append(t.Msgs, Msg{
		Seq:   seq,
		Kind:  "question",
		From:  t.Turn,
		To:    to,
		Text:  clean,
		Round: t.Round,
	})
	t.ExpectAnswer = true
	t.PendingTarget = to
	refreshDeadline(t)

	chain.Emit(
		"QuestionAsked",
		"tableId", strconv.Itoa(tableID),
		"round", strconv.Itoa(t.Round),
		"from", strconv.Itoa(t.Turn),
		"to", strconv.Itoa(to),
		"text", clean,
	)
}

// Answer posts the target seat's answer to the pending question during PhaseQuestions.
// Must be signed directly by the asked seat's registered EOA address.
func Answer(cur realm, tableID int, text string) {
	caller := requireDirectUser(0, cur)
	t := getTable(tableID)
	if t.Phase != PhaseQuestions {
		panic("not in questions phase")
	}
	checkStepNotExpired(t)
	if !t.ExpectAnswer {
		panic("awaiting question, not answer")
	}
	target := t.PendingTarget
	if target < 0 || target >= SeatCount || caller != t.Seats[target].Addr {
		panic("not the asked seat")
	}

	clean := validateText(text)
	asker := t.Turn
	seq := len(t.Msgs) + 1
	t.Msgs = append(t.Msgs, Msg{
		Seq:   seq,
		Kind:  "answer",
		From:  target,
		To:    asker,
		Text:  clean,
		Round: t.Round,
	})

	t.ExpectAnswer = false
	t.PendingTarget = -1

	if t.Turn < SeatCount-1 {
		t.Turn++
	} else if t.Round < QuestionRounds {
		t.Round++
		t.Turn = 0
	} else {
		t.Phase = PhaseDiscussion
		t.Round = 1
		t.Turn = 0
	}
	refreshDeadline(t)

	chain.Emit(
		"AnswerGiven",
		"tableId", strconv.Itoa(tableID),
		"round", strconv.Itoa(t.Msgs[len(t.Msgs)-1].Round),
		"from", strconv.Itoa(target),
		"to", strconv.Itoa(asker),
		"text", clean,
	)
}

// Say posts a discussion message from the active seat during PhaseDiscussion.
// Starting seat rotates each round; after 4 messages, transitions to PhasePolling.
func Say(cur realm, tableID int, text string) {
	caller := requireDirectUser(0, cur)
	t := getTable(tableID)
	if t.Phase != PhaseDiscussion {
		panic("not in discussion phase")
	}
	checkStepNotExpired(t)

	speaker := discussionSpeaker(t.Round, t.Turn)
	if caller != t.Seats[speaker].Addr {
		panic("not your turn to discuss")
	}

	clean := validateText(text)
	round := t.Round
	seq := len(t.Msgs) + 1
	t.Msgs = append(t.Msgs, Msg{
		Seq:   seq,
		Kind:  "discuss",
		From:  speaker,
		To:    -1,
		Text:  clean,
		Round: round,
	})

	if t.Turn < SeatCount-1 {
		t.Turn++
	} else {
		t.Phase = PhasePolling
		t.Turn = 0
	}
	refreshDeadline(t)

	chain.Emit(
		"MessagePosted",
		"tableId", strconv.Itoa(tableID),
		"round", strconv.Itoa(round),
		"from", strconv.Itoa(speaker),
		"text", clean,
	)
}

// SubmitPoll records a seat's suspicion poll (suspect != self, confidence 1..5) during PhasePolling.
// When all 4 seats submit for the round, transitions to the next discussion round or PhaseVoting.
func SubmitPoll(cur realm, tableID int, suspect int, confidence int) {
	caller := requireDirectUser(0, cur)
	t := getTable(tableID)
	if t.Phase != PhasePolling {
		panic("not in polling phase")
	}
	checkStepNotExpired(t)

	seatIdx := findSeatByAddr(t, caller)
	if seatIdx < 0 {
		panic("caller is not a seated player")
	}
	if suspect < 0 || suspect >= SeatCount || suspect == seatIdx {
		panic("invalid suspect seat")
	}
	if confidence < 1 || confidence > 5 {
		panic("confidence must be between 1 and 5")
	}

	roundIdx := t.Round - 1
	if t.Polls[roundIdx][seatIdx].Submitted {
		panic("poll already submitted for this round")
	}
	t.Polls[roundIdx][seatIdx] = Poll{
		Submitted:  true,
		Suspect:    suspect,
		Confidence: confidence,
	}

	allIn := true
	for i := 0; i < SeatCount; i++ {
		if !t.Polls[roundIdx][i].Submitted {
			allIn = false
			break
		}
	}
	if allIn {
		if t.Round < DiscussionRounds {
			t.Phase = PhaseDiscussion
			t.Round++
			t.Turn = 0
		} else {
			t.Phase = PhaseVoting
			t.Turn = 0
		}
	}
	refreshDeadline(t)

	chain.Emit(
		"PollSubmitted",
		"tableId", strconv.Itoa(tableID),
		"round", strconv.Itoa(roundIdx+1),
		"seat", strconv.Itoa(seatIdx),
		"suspect", strconv.Itoa(suspect),
		"confidence", strconv.Itoa(confidence),
	)
}

// CastVote records a seat's final accusation vote (suspect != self) during PhaseVoting.
// When all 4 seats have voted, transitions to PhaseAwaitingReveal.
func CastVote(cur realm, tableID int, suspect int) {
	caller := requireDirectUser(0, cur)
	t := getTable(tableID)
	if t.Phase != PhaseVoting {
		panic("not in voting phase")
	}
	checkStepNotExpired(t)

	seatIdx := findSeatByAddr(t, caller)
	if seatIdx < 0 {
		panic("caller is not a seated player")
	}
	if suspect < 0 || suspect >= SeatCount || suspect == seatIdx {
		panic("invalid vote target")
	}
	if t.Votes[seatIdx] != -1 {
		panic("vote already cast")
	}
	t.Votes[seatIdx] = suspect

	allIn := true
	for i := 0; i < SeatCount; i++ {
		if t.Votes[i] == -1 {
			allIn = false
			break
		}
	}
	if allIn {
		t.Phase = PhaseAwaitingReveal
	}
	refreshDeadline(t)

	chain.Emit(
		"VoteCast",
		"tableId", strconv.Itoa(tableID),
		"seat", strconv.Itoa(seatIdx),
		"suspect", strconv.Itoa(suspect),
	)
}

// Reveal opens the pre-play dealer commitment, verifies its SHA-256 hash, runs the
// forbidden-word leak check, computes the match winner, updates leaderboards, and settles the table.
// Operator EOA only.
func Reveal(
	cur realm,
	tableID int,
	imposterSeat int,
	secret string,
	forbiddenCSV string,
	personalitiesCSV string,
	hintOrAlt string,
	salt string,
) {
	requireOperator(0, cur)
	t := getTable(tableID)
	if t.Phase != PhaseAwaitingReveal {
		panic("table is not awaiting reveal")
	}
	if imposterSeat < 0 || imposterSeat >= SeatCount {
		panic("invalid imposter seat")
	}
	if strings.TrimSpace(secret) == "" {
		panic("secret cannot be empty")
	}
	if len(salt) < MinSaltLen || len(salt) > 128 {
		panic("invalid salt length")
	}
	for i := 0; i < len(salt); i++ {
		c := salt[i]
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_') {
			panic("invalid character in salt")
		}
	}
	validateNoPipe(secret, "secret")
	validateNoPipe(hintOrAlt, "hintOrAlt")
	validateNoPipe(forbiddenCSV, "forbiddenCSV")
	validateNoPipe(personalitiesCSV, "personalitiesCSV")
	validateNoPipe(salt, "salt")

	// Note: Reveal intentionally remains callable while Phase == PhaseAwaitingReveal even if
	// StepTimeoutSeconds has elapsed, unless someone already finalized AbortStale (PhaseAborted).
	personalities := parseCSV4(personalitiesCSV, "personalities")
	for i := 0; i < SeatCount; i++ {
		validateSlug(personalities[i], "personalityID")
	}
	expectedCommit := computeCommitment(
		tableID,
		t.Mode,
		imposterSeat,
		secret,
		hintOrAlt,
		forbiddenCSV,
		personalitiesCSV,
		salt,
	)
	if expectedCommit != t.Commit {
		panic("commitment mismatch")
	}

	forbidden := parseForbiddenCSV(forbiddenCSV)
	leakers, imposterSpoke := checkLeaks(t.Msgs, imposterSeat, secret, forbidden)
	accused, counts := tallyVotes(t.Votes)
	insidersWin := (accused != -1 && accused == imposterSeat)

	t.Reveal = &RevealData{
		ImposterSeat:        imposterSeat,
		Secret:              secret,
		HintOrAlt:           hintOrAlt,
		Forbidden:           forbidden,
		Personalities:       personalities,
		Salt:                salt,
		ImposterSpokeSecret: imposterSpoke,
	}
	t.Result = &Result{
		ImposterSeat: imposterSeat,
		Accused:      accused,
		InsidersWin:  insidersWin,
		Leakers:      leakers,
		Votes:        counts,
	}
	t.Phase = PhaseSettled

	recordTableStats(t)
	pruneOldTranscript(t.ID)

	leakerStrs := make([]string, len(leakers))
	for i, idx := range leakers {
		leakerStrs[i] = strconv.Itoa(idx)
	}
	chain.Emit(
		"TableSettled",
		"tableId", strconv.Itoa(tableID),
		"imposterSeat", strconv.Itoa(imposterSeat),
		"accused", strconv.Itoa(accused),
		"insidersWin", strconv.FormatBool(insidersWin),
		"leakers", strings.Join(leakerStrs, ","),
	)
}

// AbortStale marks a stalled table as Aborted once its current step deadline has passed.
// Callable by any direct EOA user. Aborted tables do not count in win/loss leaderboards.
func AbortStale(cur realm, tableID int) {
	requireDirectUser(0, cur)
	t := getTable(tableID)
	if t.Phase == PhaseSettled || t.Phase == PhaseAborted {
		panic("table is already closed")
	}
	if time.Now().Unix() <= t.DeadlineUnix {
		panic("table deadline has not expired")
	}
	t.Phase = PhaseAborted
	abortedCount++

	chain.Emit("TableAborted", "tableId", strconv.Itoa(tableID))
}

// --- Read-only value-copy getters (never return internal pointers) ---

// NextTableID returns the ID that the next CreateTable call will assign.
func NextTableID() int {
	return nextTableID + 1
}

// GetAbortedCount returns the total number of aborted tables.
func GetAbortedCount() int {
	return abortedCount
}

// GetOperator returns the operator dealer address as a string.
func GetOperator() string {
	return operator.String()
}

// GetTableSummary returns a value-copy snapshot of a table for vm/qeval_json clients.
func GetTableSummary(tableID int) TableSummary {
	t := getTable(tableID)
	sum := TableSummary{
		ID:               t.ID,
		Mode:             t.Mode,
		Phase:            t.Phase,
		Commit:           t.Commit,
		Round:            t.Round,
		Turn:             t.Turn,
		ExpectAnswer:     t.ExpectAnswer,
		PendingTarget:    t.PendingTarget,
		MsgCount:         len(t.Msgs),
		TranscriptPruned: t.TranscriptPruned,
		DeadlineUnix:     t.DeadlineUnix,
		ImposterSeat:     -1,
		Accused:          -1,
	}
	for i := 0; i < SeatCount; i++ {
		sum.SeatAddrs[i] = t.Seats[i].Addr.String()
		sum.AgentIDs[i] = t.Seats[i].AgentID
		sum.ModelLabels[i] = t.Seats[i].ModelLabel
	}
	if t.Result != nil {
		sum.ImposterSeat = t.Result.ImposterSeat
		sum.Accused = t.Result.Accused
		sum.InsidersWin = t.Result.InsidersWin
	}
	return sum
}

// GetLeaderboard returns a value-copy slice of per-agent stats for vm/qeval_json clients.
func GetLeaderboard() []AgentStatsView {
	out := make([]AgentStatsView, 0, agentStats.Size())
	agentStats.Iterate("", "", func(_ string, val any) bool {
		st := val.(*Stats)
		out = append(out, AgentStatsView{
			Key:     st.Key,
			Label:   st.Label,
			Source:  st.Source,
			Knowing: st.Knowing,
			Chaos:   st.Chaos,
		})
		return false
	})
	return out
}

// GetModelLeaderboard returns a value-copy slice of per-(ModelLabel|Source) stats.
func GetModelLeaderboard() []AgentStatsView {
	out := make([]AgentStatsView, 0, modelStats.Size())
	modelStats.Iterate("", "", func(_ string, val any) bool {
		st := val.(*Stats)
		out = append(out, AgentStatsView{
			Key:     st.Key,
			Label:   st.Label,
			Source:  st.Source,
			Knowing: st.Knowing,
			Chaos:   st.Chaos,
		})
		return false
	})
	return out
}

// GetPersonalityLeaderboard returns a value-copy slice of per-personality stats.
func GetPersonalityLeaderboard() []PersonalityStatsView {
	out := make([]PersonalityStatsView, 0, personalityStats.Size())
	personalityStats.Iterate("", "", func(_ string, val any) bool {
		st := val.(*Stats)
		out = append(out, PersonalityStatsView{
			PersonalityID: st.Key,
			Knowing:       st.Knowing,
			Chaos:         st.Chaos,
		})
		return false
	})
	return out
}
