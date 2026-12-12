// Package callproof is a commit-reveal track record for trading calls.
//
// Signal providers (humans or AI agents) commit the SHA-256 hash of a trade
// call on-chain BEFORE price moves, reveal the call later, then resolve it
// with an exit price. The realm scores every resolved call in R-multiples
// (profit divided by initial risk) and renders a public leaderboard.
//
// Nobody can backdate a call, quietly delete a loser, or edit entry/SL/TP
// after the fact: the commitment, the reveal and the score are all realm
// state. There is no custody and no escrow — CallProof only keeps score.
//
// Prices are int64 micro-units (price * 1_000_000) so scoring is exact
// integer math, identical on every node. The commitment preimage format is:
//
//	callproof:v1|<pair>|<long|short>|<entry>|<sl>|<tp>|<salt>
//
// with prices in micro-units. The Python CLI/MCP in this repo builds it.
package callproof

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

// Call is one committed trading call and its lifecycle state.
type Call struct {
	ID           int
	Author       string // bech32 address of the caller who committed
	Commitment   string // hex sha256 of the canonical preimage
	CommitHeight int64
	ExpiryHeight int64 // reveal must happen at or before this height

	Revealed bool
	Pair     string
	Dir      string // "long" or "short"
	Entry    int64  // micro-units
	SL       int64
	TP       int64

	Resolved  bool
	ExitPrice int64
	Outcome   string // "tp", "sl" or "partial"
	R100      int64  // R-multiple * 100 (150 = +1.50R, -100 = -1.00R)
}

var (
	calls  []*Call
	nextID int
)

func caller(cur realm) string {
	if !cur.IsCurrent() {
		panic("callproof: spoofed realm")
	}
	return cur.Previous().Address().String()
}

func getCall(id int) *Call {
	if id < 1 || id > len(calls) {
		panic("callproof: unknown call id")
	}
	return calls[id-1]
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

// Preimage builds the canonical commitment string. Exported so any client
// (or auditor) can reproduce exactly what gets hashed.
func Preimage(pair, dir string, entry, sl, tp int64, salt string) string {
	return "callproof:v1|" + pair + "|" + dir + "|" +
		strconv.FormatInt(entry, 10) + "|" +
		strconv.FormatInt(sl, 10) + "|" +
		strconv.FormatInt(tp, 10) + "|" + salt
}

// HashCall returns the hex commitment for a call.
func HashCall(pair, dir string, entry, sl, tp int64, salt string) string {
	sum := sha256.Sum256([]byte(Preimage(pair, dir, entry, sl, tp, salt)))
	return hex.EncodeToString(sum[:])
}

// Commit seals a call hash on-chain. expiryHeight is the last block height
// at which Reveal is accepted. Returns the new call id.
func Commit(cur realm, commitment string, expiryHeight int64) int {
	author := caller(cur)
	if !isHex64(commitment) {
		panic("callproof: commitment must be 64 lowercase hex chars")
	}
	height := runtime.ChainHeight()
	if expiryHeight <= height {
		panic("callproof: expiryHeight must be in the future")
	}
	nextID++
	calls = append(calls, &Call{
		ID:           nextID,
		Author:       author,
		Commitment:   commitment,
		CommitHeight: height,
		ExpiryHeight: expiryHeight,
	})
	return nextID
}

// Reveal opens a committed call. Only the author, only before expiry, and
// only if the fields hash to the stored commitment.
func Reveal(cur realm, id int, pair, dir string, entry, sl, tp int64, salt string) {
	author := caller(cur)
	c := getCall(id)
	if c.Author != author {
		panic("callproof: only the author can reveal")
	}
	if c.Revealed {
		panic("callproof: already revealed")
	}
	if runtime.ChainHeight() > c.ExpiryHeight {
		panic("callproof: reveal window expired")
	}
	if pair == "" || len(pair) > 24 {
		panic("callproof: bad pair")
	}
	if entry <= 0 || sl <= 0 || tp <= 0 {
		panic("callproof: prices must be positive")
	}
	if dir == "long" {
		if !(sl < entry && entry < tp) {
			panic("callproof: long needs sl < entry < tp")
		}
	} else if dir == "short" {
		if !(tp < entry && entry < sl) {
			panic("callproof: short needs tp < entry < sl")
		}
	} else {
		panic("callproof: dir must be long or short")
	}
	if HashCall(pair, dir, entry, sl, tp, salt) != c.Commitment {
		panic("callproof: preimage does not match commitment")
	}
	c.Revealed = true
	c.Pair = pair
	c.Dir = dir
	c.Entry = entry
	c.SL = sl
	c.TP = tp
}

// ScoreR100 computes the R-multiple (x100) for a revealed call closed at
// exitPrice. Pure function, exported for auditors and tests.
func ScoreR100(dir string, entry, sl, tp, exitPrice int64) (int64, string) {
	var risk, reward, move int64
	if dir == "long" {
		risk = entry - sl
		reward = tp - entry
		move = exitPrice - entry
		if exitPrice >= tp {
			return reward * 100 / risk, "tp"
		}
		if exitPrice <= sl {
			return -100, "sl"
		}
	} else {
		risk = sl - entry
		reward = entry - tp
		move = entry - exitPrice
		if exitPrice <= tp {
			return reward * 100 / risk, "tp"
		}
		if exitPrice >= sl {
			return -100, "sl"
		}
	}
	return move * 100 / risk, "partial"
}

// Resolve closes a revealed call at exitPrice and records its score.
// The exit price is attested by the author and stored publicly, so anyone
// can audit it against market data; a future version can plug in a price
// feed realm instead. Only the author can resolve, exactly once.
func Resolve(cur realm, id int, exitPrice int64) int64 {
	author := caller(cur)
	c := getCall(id)
	if c.Author != author {
		panic("callproof: only the author can resolve")
	}
	if !c.Revealed {
		panic("callproof: reveal before resolving")
	}
	if c.Resolved {
		panic("callproof: already resolved")
	}
	if exitPrice <= 0 {
		panic("callproof: exit price must be positive")
	}
	r100, outcome := ScoreR100(c.Dir, c.Entry, c.SL, c.TP, exitPrice)
	c.Resolved = true
	c.ExitPrice = exitPrice
	c.Outcome = outcome
	c.R100 = r100
	return r100
}

// Count returns the number of committed calls.
func Count() int { return len(calls) }

// GetCall returns one call as a pipe-separated record for CLI/MCP clients:
// id|author|commitHeight|expiryHeight|revealed|pair|dir|entry|sl|tp|resolved|exit|outcome|r100
func GetCall(id int) string {
	c := getCall(id)
	parts := []string{
		strconv.Itoa(c.ID), c.Author,
		strconv.FormatInt(c.CommitHeight, 10),
		strconv.FormatInt(c.ExpiryHeight, 10),
		strconv.FormatBool(c.Revealed), c.Pair, c.Dir,
		strconv.FormatInt(c.Entry, 10),
		strconv.FormatInt(c.SL, 10),
		strconv.FormatInt(c.TP, 10),
		strconv.FormatBool(c.Resolved),
		strconv.FormatInt(c.ExitPrice, 10), c.Outcome,
		strconv.FormatInt(c.R100, 10),
	}
	return strings.Join(parts, "|")
}

func fmtPrice(micro int64) string {
	whole := micro / 1000000
	frac := micro % 1000000
	s := strconv.FormatInt(frac, 10)
	for len(s) < 6 {
		s = "0" + s
	}
	s = strings.TrimRight(s, "0")
	if s == "" {
		return strconv.FormatInt(whole, 10)
	}
	return strconv.FormatInt(whole, 10) + "." + s
}

func fmtR(r100 int64) string {
	sign := "+"
	v := r100
	if v < 0 {
		sign = "-"
		v = -v
	}
	frac := strconv.FormatInt(v%100, 10)
	if len(frac) < 2 {
		frac = "0" + frac
	}
	return sign + strconv.FormatInt(v/100, 10) + "." + frac + "R"
}

func shortAddr(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "…" + a[len(a)-4:]
}

type stats struct {
	author   string
	resolved int
	wins     int
	totalR   int64
}

// Render draws the leaderboard (path "") or one author's calls
// (path = bech32 address).
func Render(path string) string {
	path = strings.Trim(strings.TrimSpace(path), "/")
	var b strings.Builder
	b.WriteString("# CallProof\n\n")
	b.WriteString("Commit-reveal track record for trading calls. ")
	b.WriteString("Calls are hashed on-chain before price moves, revealed later, ")
	b.WriteString("and scored in R-multiples. No backdating, no deleted losers.\n\n")
	b.WriteString("**" + strconv.Itoa(len(calls)) + " calls committed.**\n\n")

	if path != "" {
		b.WriteString("## Calls by `" + path + "`\n\n")
		b.WriteString("| # | Pair | Dir | Entry | SL | TP | Exit | Outcome | Score |\n")
		b.WriteString("|---|------|-----|-------|----|----|------|---------|-------|\n")
		for i := len(calls) - 1; i >= 0; i-- {
			c := calls[i]
			if c.Author != path {
				continue
			}
			b.WriteString(callRow(c))
		}
		return b.String()
	}

	// Leaderboard: aggregate resolved calls per author, best total R first.
	var board []*stats
	for _, c := range calls {
		if !c.Resolved {
			continue
		}
		var s *stats
		for _, x := range board {
			if x.author == c.Author {
				s = x
				break
			}
		}
		if s == nil {
			s = &stats{author: c.Author}
			board = append(board, s)
		}
		s.resolved++
		if c.R100 > 0 {
			s.wins++
		}
		s.totalR += c.R100
	}
	for i := 0; i < len(board); i++ {
		for j := i + 1; j < len(board); j++ {
			if board[j].totalR > board[i].totalR {
				board[i], board[j] = board[j], board[i]
			}
		}
	}
	b.WriteString("## Leaderboard (resolved calls)\n\n")
	if len(board) == 0 {
		b.WriteString("_No resolved calls yet. Commit one with the CLI/MCP client._\n\n")
	} else {
		b.WriteString("| Provider | Resolved | Wins | Win rate | Total score |\n")
		b.WriteString("|----------|----------|------|----------|-------------|\n")
		for _, s := range board {
			rate := s.wins * 100 / s.resolved
			b.WriteString("| `" + shortAddr(s.author) + "` | " +
				strconv.Itoa(s.resolved) + " | " + strconv.Itoa(s.wins) +
				" | " + strconv.Itoa(rate) + "% | " + fmtR(s.totalR) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Latest calls\n\n")
	b.WriteString("| # | Provider | Pair | Dir | Entry | SL | TP | Exit | Outcome | Score |\n")
	b.WriteString("|---|----------|------|-----|-------|----|----|------|---------|-------|\n")
	shown := 0
	for i := len(calls) - 1; i >= 0 && shown < 20; i-- {
		b.WriteString(callRow(calls[i]))
		shown++
	}
	if len(calls) == 0 {
		b.WriteString("| - | - | - | - | - | - | - | - | - | - |\n")
	}
	b.WriteString("\n_View one provider: append `:<address>` to this realm path._\n")
	return b.String()
}

func callRow(c *Call) string {
	if !c.Revealed {
		return "| " + strconv.Itoa(c.ID) + " | `" + shortAddr(c.Author) +
			"` | _sealed_ | | | | | | | |\n"
	}
	exit, outcome, score := "-", "-", "-"
	if c.Resolved {
		exit = fmtPrice(c.ExitPrice)
		outcome = c.Outcome
		score = fmtR(c.R100)
	}
	return "| " + strconv.Itoa(c.ID) + " | `" + shortAddr(c.Author) + "` | " +
		c.Pair + " | " + c.Dir + " | " + fmtPrice(c.Entry) + " | " +
		fmtPrice(c.SL) + " | " + fmtPrice(c.TP) + " | " + exit + " | " +
		outcome + " | " + score + " |\n"
}
