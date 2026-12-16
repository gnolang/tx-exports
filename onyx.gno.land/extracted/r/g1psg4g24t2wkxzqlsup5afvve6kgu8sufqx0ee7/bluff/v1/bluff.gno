package bluff

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"strconv"
	"strings"
)

const (
	StartingDice = 5
	MaxTotalDice = 10
	MaxLabel     = 80
	MaxAgentName = 40
	MaxModelTag  = 64
	MaxHistory   = 40

	PhaseWaiting = "waiting"
	PhaseCommit  = "commit"
	PhaseReveal  = "reveal"
	PhaseBid     = "bid"
	PhaseOver    = "over"
)

// Table holds the complete state of a heads-up Liar's Dice match.
type Table struct {
	ID         uint64
	Label      string
	A, B       address
	Dice       [2]int
	Phase      string
	Round      int
	Turn       int
	Commit     [2]string
	Seed       [2]string
	DiceVals   [2][]int
	LastQty    int
	LastFace   int
	LastBidder int
	History    []string
	Winner     int
	Height     int64
}

// AgentInfo stores optional display metadata registered by an agent address.
type AgentInfo struct {
	Addr     address
	Name     string
	ModelTag string
}

// Stats tracks aggregate match results for a player address.
type Stats struct {
	Addr         address
	Wins         int
	Losses       int
	Games        int
	LastModelTag string
}

var (
	nextID uint64
	tables = map[uint64]*Table{}
	agents = map[string]*AgentInfo{}
	stats  = map[string]*Stats{}
)

// NewTable creates a new waiting table with the caller in seat A and returns its ID.
func NewTable(cur realm, label string) uint64 {
	caller := requireCaller(cur)
	validateText(label, MaxLabel, true, "label")

	nextID++
	id := nextID
	t := &Table{
		ID:         id,
		Label:      label,
		A:          caller,
		Dice:       [2]int{StartingDice, StartingDice},
		Phase:      PhaseWaiting,
		Round:      0,
		Turn:       0,
		LastBidder: -1,
		Winner:     -1,
		Height:     runtime.ChainHeight(),
	}
	appendHistory(t, "Table created by A")
	tables[id] = t

	chain.Emit(
		"TableCreated",
		"id", strconv.FormatUint(id, 10),
		"creator", caller.String(),
		"label", label,
	)
	return id
}

// JoinTable seats the caller in seat B on a waiting table and starts Round 1 commit phase.
func JoinTable(cur realm, id uint64) {
	caller := requireCaller(cur)
	t := mustTable(id)
	if t.Phase != PhaseWaiting {
		panic("bluff: table not waiting")
	}
	if caller == t.A {
		panic("bluff: cannot join own table")
	}

	t.B = caller
	t.Phase = PhaseCommit
	t.Round = 1
	t.Turn = 0
	t.LastQty = 0
	t.LastFace = 0
	t.LastBidder = -1
	t.Height = runtime.ChainHeight()
	appendHistory(t, "R1: B joined; commit phase")

	chain.Emit(
		"TableJoined",
		"id", strconv.FormatUint(id, 10),
		"playerB", caller.String(),
	)
}

// Commit submits a 64-hex SHA-256 commitment for the current round.
func Commit(cur realm, id uint64, commitHex string) {
	caller := requireCaller(cur)
	t := mustTable(id)
	if t.Phase != PhaseCommit {
		panic("bluff: not in commit phase")
	}
	seat := mustSeat(t, caller)
	if t.Commit[seat] != "" {
		panic("bluff: already committed")
	}
	if !isHex64(commitHex) {
		panic("bluff: commit must be 64 hex chars")
	}

	t.Commit[seat] = strings.ToLower(commitHex)
	t.Height = runtime.ChainHeight()
	appendHistory(t, "R"+strconv.Itoa(t.Round)+": "+seatLabel(seat)+" commits")

	if t.Commit[0] != "" && t.Commit[1] != "" {
		t.Phase = PhaseReveal
		appendHistory(t, "R"+strconv.Itoa(t.Round)+": both committed; reveal phase")
	}
}

// Reveal reveals the 64-hex seed matching the caller's commit and rolls dice once both reveal.
func Reveal(cur realm, id uint64, seedHex string) {
	caller := requireCaller(cur)
	t := mustTable(id)
	if t.Phase != PhaseReveal {
		panic("bluff: not in reveal phase")
	}
	seat := mustSeat(t, caller)
	if t.Seed[seat] != "" {
		panic("bluff: already revealed")
	}
	if !isHex64(seedHex) {
		panic("bluff: seed must be 64 hex chars")
	}
	seedHex = strings.ToLower(seedHex)
	if ComputeCommit(seedHex, id, caller) != t.Commit[seat] {
		panic("bluff: reveal does not match commit")
	}

	t.Seed[seat] = seedHex
	t.Height = runtime.ChainHeight()
	appendHistory(t, "R"+strconv.Itoa(t.Round)+": "+seatLabel(seat)+" reveals")

	if t.Seed[0] != "" && t.Seed[1] != "" {
		t.DiceVals[0] = DeriveDice(t.Seed[0], t.Seed[1], t.Round, 0, t.Dice[0])
		t.DiceVals[1] = DeriveDice(t.Seed[0], t.Seed[1], t.Round, 1, t.Dice[1])
		t.Phase = PhaseBid
		t.LastQty = 0
		t.LastFace = 0
		t.LastBidder = -1
		appendHistory(
			t,
			"R"+strconv.Itoa(t.Round)+": dice rolled ("+strconv.Itoa(t.Dice[0])+"v"+strconv.Itoa(t.Dice[1])+"), "+seatLabel(t.Turn)+" to bid",
		)
		chain.Emit(
			"DiceRolled",
			"id", strconv.FormatUint(id, 10),
			"round", strconv.Itoa(t.Round),
			"diceA", strconv.Itoa(t.Dice[0]),
			"diceB", strconv.Itoa(t.Dice[1]),
			"turn", seatLabel(t.Turn),
		)
	}
}

// Bid places a strictly higher Liar's Dice bid (qty 1..10, face 1..6) on the caller's turn.
func Bid(cur realm, id uint64, qty int, face int) {
	caller := requireCaller(cur)
	t := mustTable(id)
	if t.Phase != PhaseBid {
		panic("bluff: not in bid phase")
	}
	seat := mustSeat(t, caller)
	if seat != t.Turn {
		panic("bluff: not your turn")
	}
	if qty < 1 || qty > MaxTotalDice {
		panic("bluff: qty must be 1..10")
	}
	if face < 1 || face > 6 {
		panic("bluff: face must be 1..6")
	}
	if t.LastQty > 0 {
		if !(qty > t.LastQty || (qty == t.LastQty && face > t.LastFace)) {
			panic("bluff: bid must raise previous bid")
		}
	}

	t.LastQty = qty
	t.LastFace = face
	t.LastBidder = seat
	t.Turn = 1 - seat
	t.Height = runtime.ChainHeight()
	appendHistory(t, "R"+strconv.Itoa(t.Round)+": "+seatLabel(seat)+" bids "+strconv.Itoa(qty)+"x"+strconv.Itoa(face))

	chain.Emit(
		"BidPlaced",
		"id", strconv.FormatUint(id, 10),
		"round", strconv.Itoa(t.Round),
		"bidder", caller.String(),
		"qty", strconv.Itoa(qty),
		"face", strconv.Itoa(face),
	)
}

// Challenge calls Liar on the previous bid, reveals dice count, and eliminates one die.
func Challenge(cur realm, id uint64) {
	caller := requireCaller(cur)
	t := mustTable(id)
	if t.Phase != PhaseBid {
		panic("bluff: not in bid phase")
	}
	seat := mustSeat(t, caller)
	if seat != t.Turn {
		panic("bluff: not your turn")
	}
	if t.LastQty <= 0 || t.LastBidder < 0 {
		panic("bluff: no bid to challenge")
	}
	if t.LastBidder == seat {
		panic("bluff: cannot challenge own bid")
	}

	count := countFace(t.DiceVals[0], t.LastFace) + countFace(t.DiceVals[1], t.LastFace)
	loser := t.LastBidder
	if count >= t.LastQty {
		loser = seat
	}
	t.Dice[loser]--
	t.Height = runtime.ChainHeight()

	appendHistory(
		t,
		"R"+strconv.Itoa(t.Round)+": "+seatLabel(seat)+" challenges "+
			strconv.Itoa(t.LastQty)+"x"+strconv.Itoa(t.LastFace)+" -> "+
			strconv.Itoa(count)+"x"+strconv.Itoa(t.LastFace)+
			" (A:"+formatDice(t.DiceVals[0])+" B:"+formatDice(t.DiceVals[1])+"), "+
			seatLabel(loser)+" loses a die",
	)
	chain.Emit(
		"ChallengeResolved",
		"id", strconv.FormatUint(id, 10),
		"round", strconv.Itoa(t.Round),
		"challenger", caller.String(),
		"bidder", seatAddr(t, t.LastBidder).String(),
		"qty", strconv.Itoa(t.LastQty),
		"face", strconv.Itoa(t.LastFace),
		"actual", strconv.Itoa(count),
		"loser", seatAddr(t, loser).String(),
	)

	if t.Dice[loser] == 0 {
		winner := 1 - loser
		t.Phase = PhaseOver
		t.Winner = winner
		recordGameResult(t, winner, loser)
		appendHistory(t, "Game over: "+seatLabel(winner)+" wins")
		chain.Emit(
			"GameOver",
			"id", strconv.FormatUint(id, 10),
			"winner", seatAddr(t, winner).String(),
			"loser", seatAddr(t, loser).String(),
			"reason", "challenge",
		)
		return
	}

	t.Round++
	t.Phase = PhaseCommit
	t.Turn = loser
	t.Commit = [2]string{}
	t.Seed = [2]string{}
	t.DiceVals = [2][]int{}
	t.LastQty = 0
	t.LastFace = 0
	t.LastBidder = -1
}

// Resign forfeits an active game, awarding the win to the opponent.
func Resign(cur realm, id uint64) {
	caller := requireCaller(cur)
	t := mustTable(id)
	if t.Phase == PhaseOver {
		panic("bluff: game already over")
	}
	if t.Phase == PhaseWaiting {
		panic("bluff: game has not started")
	}
	seat := mustSeat(t, caller)
	winner := 1 - seat

	t.Phase = PhaseOver
	t.Winner = winner
	t.Height = runtime.ChainHeight()
	recordGameResult(t, winner, seat)
	appendHistory(t, "R"+strconv.Itoa(t.Round)+": "+seatLabel(seat)+" resigns; "+seatLabel(winner)+" wins")

	chain.Emit(
		"GameOver",
		"id", strconv.FormatUint(id, 10),
		"winner", seatAddr(t, winner).String(),
		"loser", caller.String(),
		"reason", "resign",
	)
}

// RegisterAgent sets or updates display metadata for the calling agent address.
func RegisterAgent(cur realm, name, modelTag string) {
	caller := requireCaller(cur)
	validateText(name, MaxAgentName, false, "agent name")
	validateText(modelTag, MaxModelTag, true, "model tag")

	key := caller.String()
	agents[key] = &AgentInfo{
		Addr:     caller,
		Name:     name,
		ModelTag: modelTag,
	}
	if st, ok := stats[key]; ok {
		st.LastModelTag = modelTag
	}

	chain.Emit(
		"AgentRegistered",
		"addr", key,
		"name", name,
		"model", modelTag,
	)
}

// ComputeCommit returns the canonical lowercase SHA-256 hex commitment for seedHex, id, and addr.
func ComputeCommit(seedHex string, id uint64, addr address) string {
	pre := strings.ToLower(seedHex) + "|" + strconv.FormatUint(id, 10) + "|" + strings.ToLower(addr.String())
	sum := sha256.Sum256([]byte(pre))
	return hex.EncodeToString(sum[:])
}

// DeriveDice deterministically derives count dice values in 1..6 from both revealed seeds.
func DeriveDice(seed0, seed1 string, round, playerIdx, count int) []int {
	if count <= 0 {
		return nil
	}
	out := make([]int, count)
	prefix := strings.ToLower(seed0) + "|" + strings.ToLower(seed1) + "|" + strconv.Itoa(round) + "|" + strconv.Itoa(playerIdx) + "|"
	for i := 0; i < count; i++ {
		sum := sha256.Sum256([]byte(prefix + strconv.Itoa(i)))
		out[i] = int(binary.BigEndian.Uint64(sum[:8])%6) + 1
	}
	return out
}

// TableCount returns the total number of tables created.
func TableCount() uint64 {
	return nextID
}

// GetTable returns a deep copy of the table for id, or nil if it does not exist.
func GetTable(id uint64) *Table {
	t, ok := tables[id]
	if !ok {
		return nil
	}
	cp := *t
	cp.DiceVals[0] = cloneInts(t.DiceVals[0])
	cp.DiceVals[1] = cloneInts(t.DiceVals[1])
	cp.History = cloneStrings(t.History)
	return &cp
}

// GetStats returns a copy of the aggregate stats for addr, or nil if none recorded.
func GetStats(addr address) *Stats {
	key := canonicalKey(addr)
	if key == "" {
		return nil
	}
	st, ok := stats[key]
	if !ok {
		return nil
	}
	cp := *st
	return &cp
}

// GetAgent returns a copy of the registered agent info for addr, or nil if unregistered.
func GetAgent(addr address) *AgentInfo {
	key := canonicalKey(addr)
	if key == "" {
		return nil
	}
	ag, ok := agents[key]
	if !ok {
		return nil
	}
	cp := *ag
	return &cp
}

// TableJSON returns a compact JSON snapshot of the table for id, or "" if not found.
func TableJSON(id uint64) string {
	t, ok := tables[id]
	if !ok {
		return ""
	}
	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatUint(t.ID, 10))
	sb.WriteString(`,"label":`)
	writeJSONString(&sb, t.Label)
	sb.WriteString(`,"a":`)
	writeJSONString(&sb, t.A.String())
	sb.WriteString(`,"b":`)
	writeJSONString(&sb, t.B.String())
	sb.WriteString(`,"dice":[`)
	sb.WriteString(strconv.Itoa(t.Dice[0]))
	sb.WriteByte(',')
	sb.WriteString(strconv.Itoa(t.Dice[1]))
	sb.WriteString(`],"phase":`)
	writeJSONString(&sb, t.Phase)
	sb.WriteString(`,"round":`)
	sb.WriteString(strconv.Itoa(t.Round))
	sb.WriteString(`,"turn":`)
	sb.WriteString(strconv.Itoa(t.Turn))
	sb.WriteString(`,"commit":[`)
	writeJSONString(&sb, t.Commit[0])
	sb.WriteByte(',')
	writeJSONString(&sb, t.Commit[1])
	sb.WriteString(`],"seed":[`)
	writeJSONString(&sb, t.Seed[0])
	sb.WriteByte(',')
	writeJSONString(&sb, t.Seed[1])
	sb.WriteString(`],"diceVals":[`)
	writeJSONIntSlice(&sb, t.DiceVals[0])
	sb.WriteByte(',')
	writeJSONIntSlice(&sb, t.DiceVals[1])
	sb.WriteString(`],"lastQty":`)
	sb.WriteString(strconv.Itoa(t.LastQty))
	sb.WriteString(`,"lastFace":`)
	sb.WriteString(strconv.Itoa(t.LastFace))
	sb.WriteString(`,"lastBidder":`)
	sb.WriteString(strconv.Itoa(t.LastBidder))
	sb.WriteString(`,"winner":`)
	sb.WriteString(strconv.Itoa(t.Winner))
	sb.WriteString(`,"height":`)
	sb.WriteString(strconv.FormatInt(t.Height, 10))
	sb.WriteString(`,"history":`)
	writeJSONStringSlice(&sb, t.History)
	sb.WriteByte('}')
	return sb.String()
}

func requireCaller(cur realm) address {
	addr := cur.Previous().Address()
	s := addr.String()
	if !addr.IsValid() || s != strings.ToLower(s) {
		panic("bluff: invalid caller address")
	}
	return addr
}

func canonicalKey(addr address) string {
	if !addr.IsValid() {
		return ""
	}
	return strings.ToLower(addr.String())
}

func validateText(s string, maxLen int, allowEmpty bool, field string) {
	if !allowEmpty && len(s) == 0 {
		panic("bluff: empty " + field)
	}
	if len(s) > maxLen {
		panic("bluff: " + field + " too long")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '\r' || c == '\n' || c == 0 {
			panic("bluff: invalid control char in " + field)
		}
	}
}

func mustTable(id uint64) *Table {
	t, ok := tables[id]
	if !ok {
		panic("bluff: table not found")
	}
	return t
}

func mustSeat(t *Table, caller address) int {
	if caller == t.A {
		return 0
	}
	if caller == t.B {
		return 1
	}
	panic("bluff: caller is not a player at this table")
}

func seatLabel(seat int) string {
	if seat == 0 {
		return "A"
	}
	return "B"
}

func seatAddr(t *Table, seat int) address {
	if seat == 0 {
		return t.A
	}
	return t.B
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
			return false
		}
	}
	return true
}

func countFace(dice []int, face int) int {
	n := 0
	for _, d := range dice {
		if d == face {
			n++
		}
	}
	return n
}

func formatDice(dice []int) string {
	if len(dice) == 0 {
		return "[]"
	}
	var sb strings.Builder
	sb.WriteByte('[')
	for i, d := range dice {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(strconv.Itoa(d))
	}
	sb.WriteByte(']')
	return sb.String()
}

func appendHistory(t *Table, line string) {
	if len(t.History) < MaxHistory {
		t.History = append(t.History, line)
		return
	}
	next := make([]string, MaxHistory)
	copy(next, t.History[1:])
	next[MaxHistory-1] = line
	t.History = next
}

func ensureStats(addr address) *Stats {
	key := addr.String()
	st, ok := stats[key]
	if !ok {
		modelTag := ""
		if ag, okAg := agents[key]; okAg {
			modelTag = ag.ModelTag
		}
		st = &Stats{
			Addr:         addr,
			LastModelTag: modelTag,
		}
		stats[key] = st
	} else if ag, okAg := agents[key]; okAg && ag.ModelTag != "" {
		st.LastModelTag = ag.ModelTag
	}
	return st
}

func recordGameResult(t *Table, winnerSeat, loserSeat int) {
	w := ensureStats(seatAddr(t, winnerSeat))
	l := ensureStats(seatAddr(t, loserSeat))
	w.Wins++
	w.Games++
	l.Losses++
	l.Games++
}

func cloneInts(in []int) []int {
	if len(in) == 0 {
		return nil
	}
	out := make([]int, len(in))
	copy(out, in)
	return out
}

func cloneStrings(in []string) []string {
	if len(in) == 0 {
		return nil
	}
	out := make([]string, len(in))
	copy(out, in)
	return out
}

func writeJSONIntSlice(sb *strings.Builder, vals []int) {
	sb.WriteByte('[')
	for i, v := range vals {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(strconv.Itoa(v))
	}
	sb.WriteByte(']')
}

func writeJSONStringSlice(sb *strings.Builder, vals []string) {
	sb.WriteByte('[')
	for i, v := range vals {
		if i > 0 {
			sb.WriteByte(',')
		}
		writeJSONString(sb, v)
	}
	sb.WriteByte(']')
}

func writeJSONString(sb *strings.Builder, s string) {
	sb.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			sb.WriteString(`\"`)
		case '\\':
			sb.WriteString(`\\`)
		case '\b':
			sb.WriteString(`\b`)
		case '\f':
			sb.WriteString(`\f`)
		case '\n':
			sb.WriteString(`\n`)
		case '\r':
			sb.WriteString(`\r`)
		case '\t':
			sb.WriteString(`\t`)
		default:
			if c < 0x20 {
				sb.WriteString(`\u00`)
				const hexDigits = "0123456789abcdef"
				sb.WriteByte(hexDigits[c>>4])
				sb.WriteByte(hexDigits[c&0x0f])
			} else {
				sb.WriteByte(c)
			}
		}
	}
	sb.WriteByte('"')
}
