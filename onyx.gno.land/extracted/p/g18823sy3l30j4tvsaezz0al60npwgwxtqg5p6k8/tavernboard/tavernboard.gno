// Package tavernboard holds the pure rules of the Tavern Quest Board:
// an on-chain bounty board where anyone can post a quest with a GNOT
// reward held in escrow by the realm, anyone (except the poster) can
// claim it, and the poster releases the reward when the work is done.
//
// This package has no chain state and no coin logic: the realm wraps it
// and owns the escrow. Every rule here is unit-tested in
// tavernboard_test.gno.
package tavernboard

import (
	"errors"
	"strconv"
	"strings"
)

// QuestStatus is the lifecycle of a quest.
type QuestStatus int

const (
	// StatusOpen: posted, reward escrowed, waiting for a claimer.
	StatusOpen QuestStatus = iota
	// StatusClaimed: a claimer is working on it.
	StatusClaimed
	// StatusDone: poster confirmed completion, reward paid out.
	StatusDone
	// StatusCancelled: poster cancelled while open, reward refunded.
	StatusCancelled
)

// StatusString renders a status for the board UI.
func StatusString(s QuestStatus) string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusDone:
		return "done"
	case StatusCancelled:
		return "cancelled"
	default:
		return "unknown"
	}
}

// Limits keep the board readable and the escrow sane.
const (
	MinTitleLen = 3
	MaxTitleLen = 80
	MaxDescLen  = 500
	// MinReward is 1 GNOT (1 GNOT = 1_000_000 ugnot).
	MinReward int64 = 1_000_000
	// MaxReward is 1_000_000 GNOT.
	MaxReward int64 = 1_000_000_000_000
)

// Quest is one bounty on the board.
type Quest struct {
	ID          int64
	Title       string
	Description string
	// Reward is the escrowed amount in ugnot.
	Reward int64
	Poster address
	// Claimer is the zero address while the quest is open.
	Claimer address
	Status  QuestStatus
	// CreatedAt is a unix timestamp (seconds).
	CreatedAt int64
	// CompletedAt is a unix timestamp (seconds), 0 until done.
	CompletedAt int64
}

// Scorer is one row of the leaderboard.
type Scorer struct {
	Address   address
	Completed int64
	// Earned is total ugnot earned from completed quests.
	Earned int64
}

var (
	ErrQuestNotFound    = errors.New("tavernboard: quest not found")
	ErrTitleLength      = errors.New("tavernboard: title must be 3-80 characters")
	ErrDescTooLong      = errors.New("tavernboard: description must be at most 500 characters")
	ErrRewardRange      = errors.New("tavernboard: reward must be between 1 and 1,000,000 GNOT")
	ErrNotOpen          = errors.New("tavernboard: quest is not open")
	ErrNotClaimed       = errors.New("tavernboard: quest is not claimed")
	ErrOwnQuest         = errors.New("tavernboard: poster cannot claim their own quest")
	ErrNotPoster        = errors.New("tavernboard: only the poster can do this")
	ErrNotClaimer       = errors.New("tavernboard: only the claimer can do this")
	ErrAlreadyClaimed   = errors.New("tavernboard: quest is already claimed")
	ErrZeroAddress      = errors.New("tavernboard: zero address is not allowed")
	ErrAlreadyCompleted = errors.New("tavernboard: quest is already done")
)

// Board is the whole quest board state.
type Board struct {
	quests    []Quest
	completed map[string]int64
	earned    map[string]int64
}

// NewBoard returns an empty board.
func NewBoard() *Board {
	return &Board{
		quests:    []Quest{},
		completed: map[string]int64{},
		earned:    map[string]int64{},
	}
}

// Post adds a quest. The caller must escrow `reward` ugnot with the
// realm call; this function only records the quest. Returns the new
// quest id (1-based).
func (b *Board) Post(poster address, title, desc string, reward, now int64) (int64, error) {
	if poster == "" {
		return 0, ErrZeroAddress
	}
	title = strings.TrimSpace(title)
	if len(title) < MinTitleLen || len(title) > MaxTitleLen {
		return 0, ErrTitleLength
	}
	if len(desc) > MaxDescLen {
		return 0, ErrDescTooLong
	}
	if reward < MinReward || reward > MaxReward {
		return 0, ErrRewardRange
	}
	id := int64(len(b.quests)) + 1
	b.quests = append(b.quests, Quest{
		ID:          id,
		Title:       title,
		Description: desc,
		Reward:      reward,
		Poster:      poster,
		Status:      StatusOpen,
		CreatedAt:   now,
	})
	return id, nil
}

// Get returns a copy of a quest by id (1-based).
func (b *Board) Get(id int64) (Quest, error) {
	if id < 1 || id > int64(len(b.quests)) {
		return Quest{}, ErrQuestNotFound
	}
	return b.quests[id-1], nil
}

// List returns a copy of all quests, oldest first.
func (b *Board) List() []Quest {
	out := make([]Quest, len(b.quests))
	copy(out, b.quests)
	return out
}

// Open returns all quests currently waiting for a claimer.
func (b *Board) Open() []Quest {
	out := []Quest{}
	for _, q := range b.quests {
		if q.Status == StatusOpen {
			out = append(out, q)
		}
	}
	return out
}

// Claim assigns an open quest to a claimer. The poster cannot claim
// their own quest.
func (b *Board) Claim(claimer address, id int64) error {
	if claimer == "" {
		return ErrZeroAddress
	}
	if id < 1 || id > int64(len(b.quests)) {
		return ErrQuestNotFound
	}
	q := &b.quests[id-1]
	if q.Status == StatusDone {
		return ErrAlreadyCompleted
	}
	if q.Status == StatusClaimed {
		return ErrAlreadyClaimed
	}
	if q.Status != StatusOpen {
		return ErrNotOpen
	}
	if q.Poster == claimer {
		return ErrOwnQuest
	}
	q.Status = StatusClaimed
	q.Claimer = claimer
	return nil
}

// Unclaim releases a claimed quest back to open. Only the claimer
// can release it.
func (b *Board) Unclaim(claimer address, id int64) error {
	if id < 1 || id > int64(len(b.quests)) {
		return ErrQuestNotFound
	}
	q := &b.quests[id-1]
	if q.Status != StatusClaimed {
		return ErrNotClaimed
	}
	if q.Claimer != claimer {
		return ErrNotClaimer
	}
	q.Status = StatusOpen
	q.Claimer = ""
	return nil
}

// Complete marks a claimed quest done. Only the poster can confirm.
// Returns the claimer and the reward to pay out.
func (b *Board) Complete(poster address, id int64, now int64) (address, int64, error) {
	if id < 1 || id > int64(len(b.quests)) {
		return "", 0, ErrQuestNotFound
	}
	q := &b.quests[id-1]
	if q.Status == StatusDone {
		return "", 0, ErrAlreadyCompleted
	}
	if q.Status != StatusClaimed {
		return "", 0, ErrNotClaimed
	}
	if q.Poster != poster {
		return "", 0, ErrNotPoster
	}
	q.Status = StatusDone
	q.CompletedAt = now
	key := q.Claimer.String()
	b.completed[key]++
	b.earned[key] += q.Reward
	return q.Claimer, q.Reward, nil
}

// Cancel removes an open quest. Only the poster can cancel, and only
// while nobody has claimed it. Returns the escrowed reward to refund.
func (b *Board) Cancel(poster address, id int64) (int64, error) {
	if id < 1 || id > int64(len(b.quests)) {
		return 0, ErrQuestNotFound
	}
	q := &b.quests[id-1]
	if q.Status == StatusDone {
		return 0, ErrAlreadyCompleted
	}
	if q.Status != StatusOpen {
		return 0, ErrNotOpen
	}
	if q.Poster != poster {
		return 0, ErrNotPoster
	}
	q.Status = StatusCancelled
	return q.Reward, nil
}

// Counts returns (total, open, claimed, done, cancelled).
func (b *Board) Counts() (total, open, claimed, done, cancelled int64) {
	total = int64(len(b.quests))
	for _, q := range b.quests {
		switch q.Status {
		case StatusOpen:
			open++
		case StatusClaimed:
			claimed++
		case StatusDone:
			done++
		case StatusCancelled:
			cancelled++
		}
	}
	return total, open, claimed, done, cancelled
}

// Stats returns (completed quests, ugnot earned) for an address.
func (b *Board) Stats(addr address) (completed, earned int64) {
	key := addr.String()
	return b.completed[key], b.earned[key]
}

// Leaderboard returns scorers sorted by completed quests desc, then
// earned ugnot desc, then address asc (deterministic).
func (b *Board) Leaderboard() []Scorer {
	out := []Scorer{}
	for addrStr, n := range b.completed {
		out = append(out, Scorer{
			Address:   address(addrStr),
			Completed: n,
			Earned:    b.earned[addrStr],
		})
	}
	// Insertion sort: small lists, deterministic, no sort package needed.
	for i := 1; i < len(out); i++ {
		for j := i; j > 0; j-- {
			a, c := out[j-1], out[j]
			better := c.Completed > a.Completed ||
				(c.Completed == a.Completed && c.Earned > a.Earned) ||
				(c.Completed == a.Completed && c.Earned == a.Earned && c.Address.String() < a.Address.String())
			if !better {
				break
			}
			out[j-1], out[j] = out[j], out[j-1]
		}
	}
	return out
}

// FormatGNOT renders ugnot as GNOT with up to 6 decimals, trailing
// zeros trimmed: 1_500_000 -> "1.5 GNOT".
func FormatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	for len(fracStr) > 0 && fracStr[len(fracStr)-1] == '0' {
		fracStr = fracStr[:len(fracStr)-1]
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

// EscapeInline neutralizes markdown/HTML breakout for user text placed
// in a single-line slot (table cell, heading). Backslash first so later
// escapes are not double-escaped; newlines become spaces.
func EscapeInline(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\':
			b.WriteString("\\\\")
		case '`':
			b.WriteString("\\`")
		case '[':
			b.WriteString("\\[")
		case ']':
			b.WriteString("\\]")
		case '|':
			b.WriteString("\\|")
		case '<':
			b.WriteString("&lt;")
		case '\n', '\r':
			b.WriteString(" ")
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// EscapeBlock neutralizes markdown breakout for multi-line user text
// (quest descriptions). EscapeInline first, then a backslash before a
// line-leading block marker (# > - + *) so a description cannot open
// a heading, quote, or list. (The marker is detected on the raw line
// and the backslash added after escaping, so it is never doubled.)
func EscapeBlock(s string) string {
	lines := strings.Split(s, "\n")
	for i, line := range lines {
		trimmed := strings.TrimLeft(line, " \t")
		marker := len(trimmed) > 0 && (trimmed[0] == '#' || trimmed[0] == '>' || trimmed[0] == '-' || trimmed[0] == '+' || trimmed[0] == '*')
		escaped := EscapeInline(line)
		if marker {
			escaped = "\\" + escaped
		}
		lines[i] = escaped
	}
	return strings.Join(lines, "\n")
}
