package imposterinn

import (
	"crypto/sha256"
	"encoding/hex"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

func requireOperator(_ int, rlm realm) address {
	if !rlm.IsCurrent() {
		panic("invalid realm")
	}
	if !rlm.Previous().IsUserCall() {
		panic("direct user call only")
	}
	caller := rlm.Previous().Address()
	if caller != operator {
		panic("operator only")
	}
	return caller
}

func requireDirectUser(_ int, rlm realm) address {
	if !rlm.IsCurrent() {
		panic("invalid realm")
	}
	if !rlm.Previous().IsUserCall() {
		panic("direct user call only")
	}
	return rlm.Previous().Address()
}

func validateText(raw string) string {
	if !utf8.ValidString(raw) {
		panic("invalid utf-8 text")
	}
	s := strings.TrimSpace(raw)
	if s == "" {
		panic("text cannot be empty")
	}
	if len(s) > MaxTextBytes {
		panic("text exceeds byte limit")
	}
	runes := 0
	for _, r := range s {
		if r < 32 || r == 127 {
			panic("text contains control characters")
		}
		runes++
	}
	if runes > MaxTextRunes {
		panic("text exceeds 200 characters")
	}
	return s
}

func validateFieldText(raw string, name string, maxRunes int) string {
	if !utf8.ValidString(raw) {
		panic("invalid utf-8 in " + name)
	}
	s := strings.TrimSpace(raw)
	if s == "" {
		panic(name + " cannot be empty")
	}
	runes := 0
	for _, r := range s {
		if r < 32 || r == 127 {
			panic(name + " contains control characters")
		}
		runes++
	}
	if runes > maxRunes {
		panic(name + " exceeds max length")
	}
	return s
}

func validateSlug(s string, name string) {
	if s == "" || len(s) > 48 {
		panic("invalid " + name + " length")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_') {
			panic("invalid character in " + name)
		}
	}
}

func validateNoPipe(s string, name string) {
	if strings.Contains(s, "|") {
		panic(name + " cannot contain pipe delimiter")
	}
}

func validateCommitHex(commit string) {
	if len(commit) != 64 {
		panic("commit must be 64 hex characters")
	}
	for i := 0; i < len(commit); i++ {
		c := commit[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			panic("commit must be lowercase hex")
		}
	}
}

func parseCSV4(raw string, name string) [4]string {
	parts := strings.Split(raw, ",")
	if len(parts) != SeatCount {
		panic(name + " must have exactly 4 comma-separated entries")
	}
	var out [4]string
	for i := 0; i < SeatCount; i++ {
		out[i] = validateFieldText(parts[i], name, 64)
	}
	return out
}

func parseForbiddenCSV(raw string) []string {
	if strings.TrimSpace(raw) == "" {
		return nil
	}
	parts := strings.Split(raw, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		t := strings.TrimSpace(p)
		if t != "" {
			out = append(out, t)
		}
	}
	return out
}

func computeCommitment(tableID, mode, imposterSeat int, secret, hintOrAlt, forbiddenCSV, personalitiesCSV, salt string) string {
	canonical := "v1|" +
		strconv.Itoa(tableID) + "|" +
		strconv.Itoa(mode) + "|" +
		strconv.Itoa(imposterSeat) + "|" +
		secret + "|" +
		hintOrAlt + "|" +
		forbiddenCSV + "|" +
		personalitiesCSV + "|" +
		salt
	sum := sha256.Sum256([]byte(canonical))
	return hex.EncodeToString(sum[:])
}

func toLowerASCII(s string) string {
	b := []byte(s)
	changed := false
	for i := 0; i < len(b); i++ {
		if b[i] >= 'A' && b[i] <= 'Z' {
			b[i] += 'a' - 'A'
			changed = true
		}
	}
	if !changed {
		return s
	}
	return string(b)
}

// containsFoldASCII performs zero-allocation case-insensitive substring matching for ASCII letters
// (exact byte match for non-ASCII UTF-8 bytes), drastically cutting GnoVM CPUCycles compared to
// calling unicode-table strings.ToLower on every message.
func containsFoldASCII(haystack, needleLower string) bool {
	nLen := len(needleLower)
	hLen := len(haystack)
	if nLen == 0 {
		return true
	}
	if nLen > hLen {
		return false
	}
	first := needleLower[0]
	limit := hLen - nLen
	for i := 0; i <= limit; i++ {
		c := haystack[i]
		if c >= 'A' && c <= 'Z' {
			c += 'a' - 'A'
		}
		if c != first {
			continue
		}
		match := true
		for j := 1; j < nLen; j++ {
			hc := haystack[i+j]
			if hc >= 'A' && hc <= 'Z' {
				hc += 'a' - 'A'
			}
			if hc != needleLower[j] {
				match = false
				break
			}
		}
		if match {
			return true
		}
	}
	return false
}

// checkLeaks checks all posted messages for case-insensitive substring matches against
// secret and every word in forbidden.
// Rule:
//   - Any non-imposter seat (msg.From != imposterSeat) whose text contains secret or a
//     forbidden word is recorded as a leaker ("Spilled the beans").
//   - If the imposter seat speaks the secret phrase, imposterSpokeSecret is set to true
//     for informational display, but it is NOT counted as a leak (neither in knowing mode,
//     where the imposter may guess/bluff, nor in chaos mode, where the odd agent holds alt).
func checkLeaks(msgs []Msg, imposterSeat int, secret string, forbidden []string) ([]int, bool) {
	terms := make([]string, 0, 1+len(forbidden))
	secretLower := toLowerASCII(strings.TrimSpace(secret))
	if secretLower != "" {
		terms = append(terms, secretLower)
	}
	for _, w := range forbidden {
		wl := toLowerASCII(strings.TrimSpace(w))
		if wl != "" {
			terms = append(terms, wl)
		}
	}

	var leaked [4]bool
	imposterSpokeSecret := false

	for _, m := range msgs {
		if m.From == imposterSeat {
			if !imposterSpokeSecret && secretLower != "" && containsFoldASCII(m.Text, secretLower) {
				imposterSpokeSecret = true
			}
			continue
		}
		if m.From < 0 || m.From >= SeatCount || leaked[m.From] {
			continue
		}
		for _, term := range terms {
			if containsFoldASCII(m.Text, term) {
				leaked[m.From] = true
				break
			}
		}
	}

	var leakers []int
	for i := 0; i < SeatCount; i++ {
		if leaked[i] {
			leakers = append(leakers, i)
		}
	}
	return leakers, imposterSpokeSecret
}

// tallyVotes counts votes for seats 0..3. Returns accused seat index, or -1 if tied for highest votes.
func tallyVotes(votes [4]int) (int, [4]int) {
	var counts [4]int
	for i := 0; i < SeatCount; i++ {
		v := votes[i]
		if v >= 0 && v < SeatCount {
			counts[v]++
		}
	}
	maxVotes := -1
	accused := -1
	tied := false
	for i := 0; i < SeatCount; i++ {
		if counts[i] > maxVotes {
			maxVotes = counts[i]
			accused = i
			tied = false
		} else if counts[i] == maxVotes {
			tied = true
		}
	}
	if tied {
		return -1, counts
	}
	return accused, counts
}

func getTable(tableID int) *Table {
	if tableID <= 0 {
		panic("invalid table id")
	}
	raw := tables.Get(padID(tableID))
	if raw == nil {
		panic("table not found")
	}
	return raw.(*Table)
}

func checkStepNotExpired(t *Table) {
	if time.Now().Unix() > t.DeadlineUnix {
		panic("step deadline expired; call AbortStale")
	}
}

func refreshDeadline(t *Table) {
	t.DeadlineUnix = time.Now().Unix() + StepTimeoutSeconds
}

func discussionSpeaker(round int, turn int) int {
	start := (round - 1) % SeatCount
	return (start + turn) % SeatCount
}

func findSeatByAddr(t *Table, addr address) int {
	for i := 0; i < SeatCount; i++ {
		if t.Seats[i].Addr == addr {
			return i
		}
	}
	return -1
}

func padID(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func getOrCreateStats(tree *avl.Tree, key, label, source string) *Stats {
	if raw := tree.Get(key); raw != nil {
		return raw.(*Stats)
	}
	st := &Stats{
		Key:    key,
		Label:  label,
		Source: source,
	}
	tree.Set(key, st)
	return st
}

func modeCountersFor(st *Stats, mode int) *ModeCounters {
	if mode == ModeChaos {
		return &st.Chaos
	}
	return &st.Knowing
}

func recordTableStats(t *Table) {
	res := t.Result
	rev := t.Reveal

	// Precompute per-seat suspicion received across all 3 poll rounds, leaks, and timeouts.
	var suspSum [4]int
	var suspCnt [4]int
	for r := 0; r < DiscussionRounds; r++ {
		for voter := 0; voter < SeatCount; voter++ {
			p := t.Polls[r][voter]
			if p.Submitted && p.Suspect >= 0 && p.Suspect < SeatCount {
				suspSum[p.Suspect] += p.Confidence
				suspCnt[p.Suspect]++
			}
		}
	}

	var isLeaker [4]bool
	for _, idx := range res.Leakers {
		if idx >= 0 && idx < SeatCount {
			isLeaker[idx] = true
		}
	}

	var timeouts [4]int
	for _, m := range t.Msgs {
		if m.Text == FallbackMarker && m.From >= 0 && m.From < SeatCount {
			timeouts[m.From]++
		}
	}

	for i := 0; i < SeatCount; i++ {
		seat := t.Seats[i]
		pID := rev.Personalities[i]
		isImposter := (i == res.ImposterSeat)
		votedCorrect := (!isImposter && t.Votes[i] == res.ImposterSeat)

		targets := []*Stats{
			getOrCreateStats(&modelStats, seat.ModelLabel+"|"+seat.Source, seat.ModelLabel, seat.Source),
			getOrCreateStats(&agentStats, seat.AgentID, seat.ModelLabel, seat.Source),
			getOrCreateStats(&personalityStats, pID, pID, ""),
			getOrCreateStats(&agentPersonalityStats, seat.AgentID+"|"+pID, pID, seat.Source),
		}

		for _, st := range targets {
			mc := modeCountersFor(st, t.Mode)
			mc.Games++
			if isImposter {
				mc.ImposterGames++
				if !res.InsidersWin {
					mc.ImposterSurvived++
				}
			} else {
				mc.InsiderGames++
				if res.InsidersWin {
					mc.InsiderWins++
				}
				mc.TotalVotes++
				if votedCorrect {
					mc.CorrectVotes++
				}
			}
			if isLeaker[i] {
				mc.Leaks++
			}
			mc.Timeouts += timeouts[i]
			mc.SuspicionReceivedSum += suspSum[i]
			mc.SuspicionReceivedCount += suspCnt[i]
		}
	}
}

// pruneOldTranscript clears the Msgs slice for tables older than MaxStoredTranscripts
// to bound state growth and trigger storage deposit refunds on chains where refunds are enabled.
func pruneOldTranscript(settledID int) {
	if settledID <= MaxStoredTranscripts {
		return
	}
	oldID := settledID - MaxStoredTranscripts
	raw := tables.Get(padID(oldID))
	if raw == nil {
		return
	}
	old := raw.(*Table)
	if old.Phase == PhaseSettled && !old.TranscriptPruned && len(old.Msgs) > 0 {
		old.Msgs = nil
		old.TranscriptPruned = true
	}
}

func modeName(mode int) string {
	if mode == ModeChaos {
		return "Chaos"
	}
	return "Liar knows"
}

func phaseName(phase int) string {
	switch phase {
	case PhaseCreated:
		return "Created"
	case PhaseQuestions:
		return "Questions"
	case PhaseDiscussion:
		return "Discussion"
	case PhasePolling:
		return "Polling"
	case PhaseVoting:
		return "Voting"
	case PhaseAwaitingReveal:
		return "AwaitingReveal"
	case PhaseSettled:
		return "Settled"
	case PhaseAborted:
		return "Aborted"
	default:
		return "Unknown"
	}
}

func safeInline(s string) string {
	return strings.ReplaceAll(sanitize.InlineText(s), "$", `\$`)
}

func safeCell(s string) string {
	return strings.ReplaceAll(sanitize.TableCell(s), "$", `\$`)
}

func formatPct(num, den int) string {
	if den <= 0 {
		return "-"
	}
	// Fixed 1 decimal place without floats: (num * 1000 / den) -> XX.X%
	tenths := (num * 1000) / den
	whole := tenths / 10
	frac := tenths % 10
	return strconv.Itoa(whole) + "." + strconv.Itoa(frac) + "%"
}

func formatAvg(sum, cnt int) string {
	if cnt <= 0 {
		return "-"
	}
	hundredths := (sum * 100) / cnt
	whole := hundredths / 100
	frac := hundredths % 100
	fracStr := strconv.Itoa(frac)
	if frac < 10 {
		fracStr = "0" + fracStr
	}
	return strconv.Itoa(whole) + "." + fracStr
}

type rankedRow struct {
	key        string
	label      string
	source     string
	games      int
	ranked     bool
	primaryNum int
	primaryDen int
	secondary  string
	extraCount int
}

type byRateDesc []rankedRow

func (a byRateDesc) Len() int      { return len(a) }
func (a byRateDesc) Swap(i, j int) { a[i], a[j] = a[j], a[i] }
func (a byRateDesc) Less(i, j int) bool {
	if a[i].ranked != a[j].ranked {
		return a[i].ranked
	}
	// Cross-multiply primaryNum/primaryDen vs j to avoid float non-determinism
	lhs := a[i].primaryNum * maxInt(1, a[j].primaryDen)
	rhs := a[j].primaryNum * maxInt(1, a[i].primaryDen)
	if lhs != rhs {
		return lhs > rhs
	}
	if a[i].games != a[j].games {
		return a[i].games > a[j].games
	}
	return a[i].key < a[j].key
}

type byCountDesc []rankedRow

func (a byCountDesc) Len() int      { return len(a) }
func (a byCountDesc) Swap(i, j int) { a[i], a[j] = a[j], a[i] }
func (a byCountDesc) Less(i, j int) bool {
	if a[i].extraCount != a[j].extraCount {
		return a[i].extraCount > a[j].extraCount
	}
	if a[i].games != a[j].games {
		return a[i].games > a[j].games
	}
	return a[i].key < a[j].key
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}

func sortByRate(rows []rankedRow) {
	sort.Sort(byRateDesc(rows))
}

func sortByCount(rows []rankedRow) {
	sort.Sort(byCountDesc(rows))
}
