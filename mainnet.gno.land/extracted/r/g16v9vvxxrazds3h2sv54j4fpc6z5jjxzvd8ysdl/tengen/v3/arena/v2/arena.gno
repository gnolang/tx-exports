// Package arena runs on-chain bot-against-bot Go matches inside the Gno VM.
// Three deterministic bots from p/bot are registered at startup, and any other
// realm (such as r/tengen/v3/samplebot/v2) can register its own bot.Bot
// implementation through RegisterBot.
//
// Because choosing a move on 9x9 costs ~14M gas, matches advance step by step
// through StepMatch (1 to MaxStepsPerCall plies per transaction) so every
// transaction stays well below the block gas limit.
//
// Nothing outside this package can change a match. A bot receives a cloned
// board, and the exported getters return values and copies, never a pointer to
// a stored match or board: in Gno a method called on a stored object may write
// to the realm that stores it, so handing out a live *goban.Board would let any
// realm call Pass or Play on it. An illegal move is refused and forfeits the
// match. A bot that panics or runs out of gas aborts the step, and a match that
// nobody can advance is closed with no result by CloseStalled.
package arena

import (
	"chain"
	"chain/runtime"
	"sort"
	"strconv"
	"strings"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/bot"
	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/nt/avl/v0"
)

const (
	BoardSize       = 9
	KomiTenths      = 75 // 7.5 for White
	MaxPlies        = 200
	MaxStepsPerCall = 10
	MaxReasonLen    = 120  // characters
	StallBlocks     = 2000 // blocks without a step before CloseStalled
)

// BotView is the registration and record of one bot, as a value.
type BotView struct {
	ID               string
	Name             string
	Summary          string
	Owner            address
	Origin           string // calling realm path when registered by a realm
	BuiltIn          bool
	RegisteredHeight int64
	Wins             int
	Losses           int
	Draws            int
	Forfeits         int
	Plies            int
}

// MatchView is the state of one match, as a value. GetBoard returns a copy of
// its board and GetMatchSGF the game record.
type MatchView struct {
	ID             int
	BlackID        string
	WhiteID        string
	Plies          int
	Turn           string // side to move: "Black" or "White"
	Over           bool
	Result         string // e.g. "B+12.5", "W+3.5", "Jigo", "W+F" (illegal move), "Void" (stalled)
	WinnerID       string // "" on Jigo and Void
	IllegalMove    string // non-empty if ended by an illegal move
	StartHeight    int64
	LastStepHeight int64
	EndHeight      int64
}

type botEntry struct {
	BotView
	impl bot.Bot
}

type match struct {
	ID             int
	BlackID        string
	WhiteID        string
	Board          *goban.Board
	Reasons        []string // one per recorded ply
	Over           bool
	Result         string
	WinnerID       string
	IllegalMove    string
	StartHeight    int64
	LastStepHeight int64
	EndHeight      int64
}

var (
	bots        *avl.Tree // bot id -> *botEntry
	matches     *avl.Tree // zero-padded match id -> *match
	nextMatchID = 1
	totalPlies  int
)

func init() {
	resetState()
}

func resetState() {
	bots = avl.NewTree()
	matches = avl.NewTree()
	nextMatchID = 1
	totalPlies = 0

	registerBuiltIn("tactical", "Tactical", "Wraps p/engine/v2: captures, atari escape, shape, and eye safety.", bot.Tactical{})
	registerBuiltIn("hunter", "Hunter", "Capture-focused bot that presses opponent groups and seeks fights.", bot.Hunter{})
	registerBuiltIn("center", "Center", "Influence bot that favours Tengen, star points, and open liberties.", bot.Center{})
}

func registerBuiltIn(id, name, summary string, impl bot.Bot) {
	bots.Set(id, &botEntry{
		BotView: BotView{ID: id, Name: name, Summary: summary, BuiltIn: true},
		impl:    impl,
	})
}

func matchKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func validateID(id string) string {
	id = strings.TrimSpace(id)
	if len(id) < 2 || len(id) > 32 {
		panic("arena: bot id must be 2 to 32 characters")
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-'
		if !ok {
			panic("arena: bot id may contain only lowercase letters, digits and '-'")
		}
	}
	if id[0] == '-' || id[len(id)-1] == '-' {
		panic("arena: bot id cannot start or end with '-'")
	}
	return id
}

func cleanText(s string, minLen, maxLen int, field string) string {
	s = strings.TrimSpace(s)
	if len(s) < minLen || len(s) > maxLen {
		panic("arena: " + field + " length out of range")
	}
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '\n', '\r', '|', '`':
			panic("arena: " + field + " contains disallowed formatting characters")
		}
	}
	return s
}

func sanitizeReason(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '\n', '\r', '|', '`':
			b.WriteByte(' ')
		default:
			b.WriteByte(c)
		}
	}
	out := strings.TrimSpace(b.String())
	if r := []rune(out); len(r) > MaxReasonLen { // cut between characters, not inside one
		out = strings.TrimSpace(string(r[:MaxReasonLen]))
	}
	return out
}

func forfeitMatch(m *match, turn goban.Stone, activeID, otherID string, active *botEntry, coordDesc, errText string) string {
	m.IllegalMove = turn.Char() + " " + coordDesc + ": " + sanitizeReason(errText)
	winnerColor := turn.Opponent()
	m.Result = winnerColor.Char() + "+F"
	m.WinnerID = otherID
	m.Over = true
	m.EndHeight = runtime.ChainHeight()

	active.Losses++
	active.Forfeits++
	mustBot(otherID).Wins++

	chain.Emit("ArenaIllegalMove",
		"id", strconv.Itoa(m.ID),
		"bot", activeID,
		"move", coordDesc,
		"error", sanitizeReason(errText),
	)
	chain.Emit("ArenaMatchOver",
		"id", strconv.Itoa(m.ID),
		"result", m.Result,
		"winner", m.WinnerID,
	)
	return m.Result
}

// RegisterBot registers an on-chain bot implementation so it can play matches
// in the arena. External realms import p/bot and call RegisterBot(cross, ...).
func RegisterBot(cur realm, id string, name string, summary string, impl bot.Bot) {
	if impl == nil {
		panic("arena: bot implementation cannot be nil")
	}
	id = validateID(id)
	if bots.Has(id) {
		panic("arena: bot id already registered: " + id)
	}
	name = cleanText(name, 2, 48, "name")
	summary = cleanText(summary, 0, 160, "summary")

	prev := cur.Previous()
	entry := &botEntry{
		BotView: BotView{
			ID:               id,
			Name:             name,
			Summary:          summary,
			Owner:            prev.Address(),
			Origin:           prev.PkgPath(),
			RegisteredHeight: runtime.ChainHeight(),
		},
		impl: impl,
	}
	bots.Set(id, entry)
	chain.Emit("ArenaBotRegistered", "id", id, "owner", entry.Owner.String(), "origin", entry.Origin)
}

func mustBot(id string) *botEntry {
	v := bots.Get(id)
	if v == nil {
		panic("arena: unknown bot: " + id)
	}
	return v.(*botEntry)
}

// GetBot returns the registration and record of a bot, or panics if unknown.
func GetBot(id string) BotView {
	return mustBot(id).BotView
}

// ListBots returns all registered bot IDs in lexicographical order.
func ListBots() []string {
	var ids []string
	bots.Iterate("", "", func(k string, _ interface{}) bool {
		ids = append(ids, k)
		return false
	})
	return ids
}

func mustMatch(id int) *match {
	v := matches.Get(matchKey(id))
	if v == nil {
		panic("arena: no such match")
	}
	return v.(*match)
}

// GetMatch returns the state of a match, or panics if unknown.
func GetMatch(id int) MatchView {
	m := mustMatch(id)
	return MatchView{
		ID:             m.ID,
		BlackID:        m.BlackID,
		WhiteID:        m.WhiteID,
		Plies:          m.Board.MoveCount(),
		Turn:           m.Board.Turn.String(),
		Over:           m.Over,
		Result:         m.Result,
		WinnerID:       m.WinnerID,
		IllegalMove:    m.IllegalMove,
		StartHeight:    m.StartHeight,
		LastStepHeight: m.LastStepHeight,
		EndHeight:      m.EndHeight,
	}
}

// GetBoard returns a copy of the board of a match. Playing on the copy does not
// touch the match.
func GetBoard(id int) *goban.Board {
	return mustMatch(id).Board.Clone()
}

// GetReason returns the reason the bot gave for a ply (1-based), or "".
func GetReason(id int, ply int) string {
	m := mustMatch(id)
	if ply < 1 || ply > len(m.Reasons) {
		return ""
	}
	return m.Reasons[ply-1]
}

// GetMatchSGF exports a match as SGF FF[4].
func GetMatchSGF(id int) string {
	m := mustMatch(id)
	return goban.EncodeSGF(m.Board, goban.SGFMeta{
		Event:      "Tengen Bot Arena #" + strconv.Itoa(m.ID),
		BlackName:  mustBot(m.BlackID).Name,
		WhiteName:  mustBot(m.WhiteID).Name,
		Result:     m.Result,
		Rules:      "Chinese",
		Size:       BoardSize,
		KomiTenths: KomiTenths,
	})
}

// MatchCount returns the total number of matches created.
func MatchCount() int {
	return nextMatchID - 1
}

// StartMatch opens a new 9x9 match between two distinct registered bots.
// No moves are played during StartMatch; advance the match with StepMatch.
func StartMatch(cur realm, blackID string, whiteID string) int {
	blackID = strings.TrimSpace(blackID)
	whiteID = strings.TrimSpace(whiteID)
	if !bots.Has(blackID) {
		panic("arena: unknown black bot: " + blackID)
	}
	if !bots.Has(whiteID) {
		panic("arena: unknown white bot: " + whiteID)
	}
	if blackID == whiteID {
		panic("arena: black and white bots must be distinct")
	}
	b, err := goban.NewBoard(BoardSize)
	if err != nil {
		panic(err)
	}
	m := &match{
		ID:             nextMatchID,
		BlackID:        blackID,
		WhiteID:        whiteID,
		Board:          b,
		StartHeight:    runtime.ChainHeight(),
		LastStepHeight: runtime.ChainHeight(),
	}
	nextMatchID++
	matches.Set(matchKey(m.ID), m)
	chain.Emit("ArenaMatchStarted", "id", strconv.Itoa(m.ID), "black", blackID, "white", whiteID)
	return m.ID
}

// StepMatch advances match id by up to plies moves (default 1 when plies == 0,
// at most MaxStepsPerCall). Anyone may step an open match.
//
// Each bot receives a fresh clone of the board. If a bot returns an illegal
// point (out of bounds other than goban.NoPoint, occupied, suicide, ko or
// positional superko), the move is rejected without changing the board and
// the offending bot forfeits the match.
func StepMatch(cur realm, id int, plies int) string {
	m := mustMatch(id)
	if m.Over {
		panic("arena: match is already over")
	}
	if plies == 0 {
		plies = 1
	}
	if plies < 1 || plies > MaxStepsPerCall {
		panic("arena: plies must be between 1 and " + strconv.Itoa(MaxStepsPerCall))
	}

	m.LastStepHeight = runtime.ChainHeight()
	played := 0
	lastLabel := ""
	for played < plies && !m.Over {
		turn := m.Board.Turn
		activeID := m.BlackID
		otherID := m.WhiteID
		if turn == goban.White {
			activeID = m.WhiteID
			otherID = m.BlackID
		}
		active := mustBot(activeID)

		// The bot gets a clone, so it cannot change the match. If it panics, the
		// whole transaction aborts and nothing is written; see CloseStalled.
		pt, reason := bot.Choose(active.impl, m.Board.Clone(), turn)
		reason = sanitizeReason(reason)
		if reason == "" {
			reason = "move"
		}

		if pt == goban.NoPoint {
			if err := m.Board.Pass(); err != nil {
				panic(err)
			}
			m.Reasons = append(m.Reasons, reason)
			active.Plies++
			totalPlies++
			played++
			lastLabel = turn.Char() + " PASS"
		} else {
			if _, err := m.Board.Play(pt.X, pt.Y); err != nil {
				// Reject illegal move; board remains untouched and offender forfeits.
				coordDesc := "(" + strconv.Itoa(pt.X) + "," + strconv.Itoa(pt.Y) + ")"
				if pt.IsValid(BoardSize) {
					coordDesc = goban.FormatCoord(pt, BoardSize)
				}
				return forfeitMatch(m, turn, activeID, otherID, active, coordDesc, err.Error())
			}
			m.Reasons = append(m.Reasons, reason)
			active.Plies++
			totalPlies++
			played++
			lastLabel = turn.Char() + " " + goban.FormatCoord(pt, BoardSize)
		}

		if m.Board.IsOver() || m.Board.MoveCount() >= MaxPlies {
			finishScored(m)
			return m.Result
		}
	}
	return "stepped " + strconv.Itoa(played) + "; last " + lastLabel
}

// CloseStalled ends a match nobody has advanced for StallBlocks blocks, for
// example because the bot to move panics every time. The match is closed with
// the result "Void": no win and no loss, since the arena cannot tell a broken
// bot from a match everyone forgot. Anyone may call it, and anyone who wants
// the match to go on can step it at any time before that.
func CloseStalled(cur realm, id int) {
	m := mustMatch(id)
	if m.Over {
		panic("arena: match is already over")
	}
	if left := m.LastStepHeight + StallBlocks - runtime.ChainHeight(); left > 0 {
		panic("arena: match is not stalled; blocks left: " + strconv.FormatInt(left, 10))
	}
	m.Over = true
	m.Result = "Void"
	m.EndHeight = runtime.ChainHeight()
	chain.Emit("ArenaMatchOver", "id", strconv.Itoa(m.ID), "result", m.Result, "winner", "")
}

func finishScored(m *match) {
	res, err := goban.ScoreChinese(m.Board, nil, KomiTenths)
	if err != nil {
		panic(err)
	}
	m.Over = true
	m.EndHeight = runtime.ChainHeight()
	m.Result = res.Summary()

	blackBot := mustBot(m.BlackID)
	whiteBot := mustBot(m.WhiteID)
	switch res.Winner {
	case goban.Black:
		m.WinnerID = m.BlackID
		blackBot.Wins++
		whiteBot.Losses++
	case goban.White:
		m.WinnerID = m.WhiteID
		whiteBot.Wins++
		blackBot.Losses++
	default:
		m.WinnerID = ""
		blackBot.Draws++
		whiteBot.Draws++
	}
	chain.Emit("ArenaMatchOver",
		"id", strconv.Itoa(m.ID),
		"result", m.Result,
		"winner", m.WinnerID,
	)
}

type byStanding []*botEntry

func (s byStanding) Len() int      { return len(s) }
func (s byStanding) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byStanding) Less(i, j int) bool {
	if s[i].Wins != s[j].Wins {
		return s[i].Wins > s[j].Wins
	}
	if s[i].Losses != s[j].Losses {
		return s[i].Losses < s[j].Losses
	}
	if s[i].Forfeits != s[j].Forfeits {
		return s[i].Forfeits < s[j].Forfeits
	}
	return s[i].ID < s[j].ID
}

func sortedBots() []*botEntry {
	var list []*botEntry
	bots.Iterate("", "", func(_ string, v interface{}) bool {
		list = append(list, v.(*botEntry))
		return false
	})
	sort.Sort(byStanding(list))
	return list
}
