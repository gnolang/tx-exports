// Package lanternriddles is "Lantern Riddles": a permissionless riddle game
// realm. Anyone can hang a riddle on the lantern board by posting a question
// plus the SHA-256 hash of its answer (the answer itself never touches the
// chain). Anyone else can guess; the first correct guess lights the lantern,
// closes the riddle, and earns points for both solver and poster.
//
// Built for the Gnome Tavern Hackathon (DoraHacks). This is an independent
// community project, not an official Gno.land product.
package lanternriddles

import (
	"chain"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

const (
	MaxQuestionLen = 280
	MinQuestionLen = 10
	MaxHintLen     = 140
	MaxNameLen     = 24
	MaxSaltLen     = 64

	SolverPoints    = 10 // points for solving a riddle
	QuickBonus      = 5  // extra points when solved within QuickAttempts guesses
	QuickAttempts   = 3
	PosterPoints    = 3 // points for the poster when their riddle is solved
	MaxOpenPerUser  = 1 // one open riddle per address keeps the board fresh
	LeaderboardSize = 10
)

// Riddle is one question hanging on the board.
type Riddle struct {
	ID         int
	Poster     address
	Question   string
	Hint       string
	AnswerHash string // hex sha256 of normalize(answer) + ":" + salt
	Salt       string
	Open       bool
	Attempts   int
	Solver     address
	Revealed   string // answer text, filled in when solved or revealed on close
}

// Player is the score card of one address.
type Player struct {
	Addr    address
	Name    string
	Points  int
	Posted  int
	Solved  int
	Guesses int
}

var (
	riddles   []*Riddle
	players   = map[address]*Player{}
	openCount = map[address]int{}
)

// HashAnswer returns the commitment a poster submits with PostRiddle.
// It is a pure helper: call it with qeval (free) to compute the hash for an
// answer + salt pair. Answers are normalized (lowercase, trimmed, inner
// whitespace collapsed), so "  The   Moon " and "the moon" match.
func HashAnswer(answer, salt string) string {
	sum := sha256.Sum256([]byte(normalize(answer) + ":" + salt))
	return hex.EncodeToString(sum[:])
}

func normalize(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	fields := strings.Fields(s)
	return strings.Join(fields, " ")
}

// SetName sets the display name shown on the leaderboard.
func SetName(cur realm, name string) string {
	caller := cur.Previous().Address()
	name = cleanText(name, MaxNameLen)
	if name == "" {
		panic("name must not be empty")
	}
	p := player(caller)
	p.Name = name
	chain.Emit("NameSet", "player", string(caller), "name", name)
	return name
}

// PostRiddle hangs a new riddle on the board and returns its id.
// answerHash must come from HashAnswer(answer, salt); keep the answer secret.
func PostRiddle(cur realm, question, hint, answerHash, salt string) int {
	caller := cur.Previous().Address()
	question = cleanText(question, MaxQuestionLen)
	hint = cleanText(hint, MaxHintLen)
	if len(question) < MinQuestionLen {
		panic("question too short")
	}
	if !isHex64(answerHash) {
		panic("answerHash must be 64 lowercase hex chars (see HashAnswer)")
	}
	if len(salt) > MaxSaltLen {
		panic("salt too long")
	}
	if openCount[caller] >= MaxOpenPerUser {
		panic("you already have an open riddle; wait for it to be solved or close it")
	}
	id := len(riddles) + 1
	riddles = append(riddles, &Riddle{
		ID:         id,
		Poster:     caller,
		Question:   question,
		Hint:       hint,
		AnswerHash: answerHash,
		Salt:       salt,
		Open:       true,
	})
	openCount[caller]++
	player(caller).Posted++
	chain.Emit("RiddlePosted", "id", strconv.Itoa(id), "poster", string(caller))
	return id
}

// Guess tries an answer for an open riddle. It returns "correct" (and awards
// points) or "wrong". The poster cannot guess their own riddle.
func Guess(cur realm, id int, answer string) string {
	caller := cur.Previous().Address()
	r := riddle(id)
	if !r.Open {
		panic("riddle is already closed")
	}
	if caller == r.Poster {
		panic("the poster cannot guess their own riddle")
	}
	r.Attempts++
	p := player(caller)
	p.Guesses++
	if HashAnswer(answer, r.Salt) != r.AnswerHash {
		chain.Emit("GuessWrong", "id", strconv.Itoa(id), "guesser", string(caller))
		return "wrong"
	}
	r.Open = false
	r.Solver = caller
	r.Revealed = normalize(answer)
	openCount[r.Poster]--
	points := SolverPoints
	if r.Attempts <= QuickAttempts {
		points += QuickBonus
	}
	p.Points += points
	p.Solved++
	player(r.Poster).Points += PosterPoints
	chain.Emit("RiddleSolved", "id", strconv.Itoa(id),
		"solver", string(caller), "points", strconv.Itoa(points))
	return "correct"
}

// CloseRiddle lets the poster take down their own open riddle. Passing the
// real answer reveals it on the board (verified against the hash); passing
// an empty string closes it without a reveal.
func CloseRiddle(cur realm, id int, revealAnswer string) string {
	caller := cur.Previous().Address()
	r := riddle(id)
	if caller != r.Poster {
		panic("only the poster can close this riddle")
	}
	if !r.Open {
		panic("riddle is already closed")
	}
	if revealAnswer != "" {
		if HashAnswer(revealAnswer, r.Salt) != r.AnswerHash {
			panic("reveal does not match the committed answer hash")
		}
		r.Revealed = normalize(revealAnswer)
	}
	r.Open = false
	openCount[caller]--
	chain.Emit("RiddleClosed", "id", strconv.Itoa(id), "poster", string(caller))
	return "closed"
}

func riddle(id int) *Riddle {
	if id < 1 || id > len(riddles) {
		panic("no such riddle")
	}
	return riddles[id-1]
}

func player(addr address) *Player {
	p, ok := players[addr]
	if !ok {
		p = &Player{Addr: addr}
		players[addr] = p
	}
	return p
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// cleanText trims, collapses whitespace, strips markdown metacharacters so
// user text cannot break the Render page, and bounds the length.
func cleanText(s string, max int) string {
	s = strings.Join(strings.Fields(s), " ")
	replacer := strings.NewReplacer(
		"#", "", "*", "", "_", "", "`", "", "[", "", "]", "",
		"(", "", ")", "", "<", "", ">", "", "|", "", "\\", "",
	)
	s = replacer.Replace(s)
	if len(s) > max {
		s = s[:max]
	}
	return strings.TrimSpace(s)
}

// Stats returns a one-line summary, handy for qeval checks.
func Stats() string {
	open := 0
	for _, r := range riddles {
		if r.Open {
			open++
		}
	}
	return "riddles=" + strconv.Itoa(len(riddles)) +
		" open=" + strconv.Itoa(open) +
		" players=" + strconv.Itoa(len(players))
}

// GetRiddle returns a human-readable summary of one riddle.
func GetRiddle(id int) string {
	if id < 1 || id > len(riddles) {
		return "no such riddle"
	}
	r := riddles[id-1]
	status := "open"
	if !r.Open {
		status = "closed"
	}
	out := "#" + strconv.Itoa(r.ID) + " [" + status + "] " + r.Question
	if r.Hint != "" {
		out += " (hint: " + r.Hint + ")"
	}
	out += " attempts=" + strconv.Itoa(r.Attempts)
	if r.Revealed != "" {
		out += " answer=" + r.Revealed
	}
	return out
}

func displayName(p *Player) string {
	if p.Name != "" {
		return p.Name
	}
	s := string(p.Addr)
	if len(s) > 14 {
		return s[:8] + "..." + s[len(s)-4:]
	}
	return s
}

func sortedPlayers() []*Player {
	list := make([]*Player, 0, len(players))
	for _, p := range players {
		list = append(list, p)
	}
	// insertion sort: points desc, then solved desc, then name asc
	for i := 1; i < len(list); i++ {
		for j := i; j > 0 && less(list[j], list[j-1]); j-- {
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
	return list
}

func less(a, b *Player) bool {
	if a.Points != b.Points {
		return a.Points > b.Points
	}
	if a.Solved != b.Solved {
		return a.Solved > b.Solved
	}
	return displayName(a) < displayName(b)
}

// Leaderboard returns the top players as plain text.
func Leaderboard() string {
	list := sortedPlayers()
	if len(list) == 0 {
		return "no players yet"
	}
	var b strings.Builder
	n := len(list)
	if n > LeaderboardSize {
		n = LeaderboardSize
	}
	for i := 0; i < n; i++ {
		p := list[i]
		b.WriteString(strconv.Itoa(i+1) + ". " + displayName(p) +
			" - " + strconv.Itoa(p.Points) + " pts" +
			" (solved " + strconv.Itoa(p.Solved) +
			", posted " + strconv.Itoa(p.Posted) + ")\n")
	}
	return strings.TrimSpace(b.String())
}

// Render builds the public board page for gnoweb.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# 🏮 Lantern Riddles\n\n")
	b.WriteString("A permissionless riddle game. Anyone can hang a riddle on the board; " +
		"the answer itself never touches the chain, only its SHA-256 hash. " +
		"The first correct guess lights the lantern and earns points for solver and poster alike.\n\n")
	b.WriteString("**" + Stats() + "**\n\n")

	b.WriteString("## Open riddles\n\n")
	open := 0
	for _, r := range riddles {
		if !r.Open {
			continue
		}
		open++
		b.WriteString("- **#" + strconv.Itoa(r.ID) + "** " + r.Question)
		if r.Hint != "" {
			b.WriteString(" _(hint: " + r.Hint + ")_")
		}
		b.WriteString(" — " + strconv.Itoa(r.Attempts) + " guess(es) so far, posted by " +
			displayName(player(r.Poster)) + "\n")
	}
	if open == 0 {
		b.WriteString("_No open riddles right now. Hang the next one!_\n")
	}

	b.WriteString("\n## Recently solved\n\n")
	shown := 0
	for i := len(riddles) - 1; i >= 0 && shown < 5; i-- {
		r := riddles[i]
		if r.Open || r.Revealed == "" {
			continue
		}
		shown++
		b.WriteString("- **#" + strconv.Itoa(r.ID) + "** " + r.Question +
			" → **" + r.Revealed + "**")
		if r.Solver != address("") {
			b.WriteString(" (solved by " + displayName(player(r.Solver)) +
				" in " + strconv.Itoa(r.Attempts) + " guess(es))")
		}
		b.WriteString("\n")
	}
	if shown == 0 {
		b.WriteString("_Nothing solved yet._\n")
	}

	b.WriteString("\n## Leaderboard\n\n")
	b.WriteString(Leaderboard() + "\n")

	b.WriteString("\n## How to play\n\n")
	b.WriteString("1. Compute your answer commitment (free query): `HashAnswer(\"your answer\", \"a salt\")`\n")
	b.WriteString("2. Post: `PostRiddle(question, hint, answerHash, salt)` — one open riddle per address.\n")
	b.WriteString("3. Guess someone else's riddle: `Guess(id, \"your guess\")`. " +
		"Solving earns " + strconv.Itoa(SolverPoints) + " points (+" +
		strconv.Itoa(QuickBonus) + " if within the first " +
		strconv.Itoa(QuickAttempts) + " guesses); the poster earns " +
		strconv.Itoa(PosterPoints) + ".\n")
	b.WriteString("4. Optional: `SetName(\"your name\")` for the leaderboard.\n")
	b.WriteString("\nAnswers are case-insensitive and whitespace-tolerant. " +
		"Built for the Gnome Tavern Hackathon; an independent community project.\n")
	return b.String()
}
