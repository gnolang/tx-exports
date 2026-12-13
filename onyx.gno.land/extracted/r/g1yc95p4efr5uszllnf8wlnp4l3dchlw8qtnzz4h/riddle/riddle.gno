// riddle — a one-line riddle duel played entirely on Gno.land.
//
// Each round is two cheap on-chain moves:
//
//   Post  — the caller publishes a riddle: a question, a short
//     "poster" line, and a short "why" line. The chain computes a
//     commit hash = sha256("riddle|1|" + answer + "|" + poster + "|" +
//     blockHeight) truncated to 16 bytes of hex, and stores the round
//     (question, revealed answer, poster, why, start block) under it.
//     The answer is revealed on-chain for transparency (this is a demo
//     game, not a wager); the commit still binds (answer, poster, block)
//     at post time so none of the three can be swapped afterwards.
//
//   Solve — any caller submits an answer and the commit hash. The chain
//     recomputes the commit; if it matches and the round is still open,
//     the caller gets +1 on the on-chain leaderboard.
//
// No external realms, no off-chain data, no server.

package riddle

import (
	"bytes"
	"errors"

	rt "chain/runtime"
	un "chain/runtime/unsafe"
	"encoding/hex"
	"crypto/sha256"

	"gno.land/p/nt/avl/v0"
)

// --- tuning ------------------------------------------------------------------

const (
	commitPrefix = "riddle|1|"

	minQuestion = 3
	maxQuestion = 200
	minAnswer   = 1
	maxAnswer   = 100
	maxPoster   = 40
	maxWhy      = 200
)

// --- on-chain state ------------------------------------------------------------

// round is a single challenge, keyed by its commit hash.
type round struct {
	Hash     string `json:"hash"`
	Question string `json:"question"`
	Answer   string `json:"answer"` // revealed at post (transparency by design)
	Poster   string `json:"poster"` // poster's line
	Why      string `json:"why"`    // poster's rationale
	Start    uint64 `json:"start"`  // block height at post
	Status   string `json:"status"` // "open" | "solved"
	SolvedBy string `json:"solvedBy"`
}

// score tracks a solver's standing, keyed by address string.
type score struct {
	Last uint64
	N    int
}

var (
	rounds = avl.NewTree() // commit hash -> *round
	scores = avl.NewTree() // solver addr (string) -> *score
)

// --- errors -------------------------------------------------------------------

var (
	ErrUnknownHash   = errors.New("riddle: unknown hash")
	ErrAlreadySolved = errors.New("riddle: already solved")
	ErrNotVerified   = errors.New("riddle: answer does not verify")
	ErrNotEOA        = errors.New("riddle: cross-realm call is not allowed")
)

// --- pure helpers -----------------------------------------------------------------

func shaHex16(s string) string {
	d := sha256.Sum256([]byte(s))
	return hex.EncodeToString(d[:16])
}

func commitOf(answer, poster string, block uint64) string {
	return shaHex16(commitPrefix + answer + "|" + poster + "|" + itoa(block))
}

func itoa(v uint64) string {
	if v == 0 {
		return "0"
	}
	var d []byte
	for v > 0 {
		d = append([]byte{'0' + byte(v%10)}, d...)
		v /= 10
	}
	return string(d)
}

func runeLen(s string) int {
	n := 0
	for range s {
		n++
	}
	return n
}

func Post(question, poster, why, answer string) (string, error) {
	rt.AssertOriginCall()
	if n := runeLen(question); n < minQuestion || n > maxQuestion {
		return "", errors.New("riddle: question must be 3-200 runes")
	}
	if n := runeLen(answer); n < minAnswer || n > maxAnswer {
		return "", errors.New("riddle: answer must be 1-100 runes")
	}
	if n := runeLen(poster); n < 1 || n > maxPoster {
		return "", errors.New("riddle: poster must be 1-40 runes")
	}
	if n := runeLen(why); n > maxWhy {
		return "", errors.New("riddle: why must be <= 200 runes")
	}
	block := uint64(rt.ChainHeight())
	h := commitOf(answer, poster, block)
	if rounds.Has(h) {
		return "", errors.New("riddle: hash collision")
	}
	rounds.Set(h, &round{
		Hash:     h,
		Question: question,
		Answer:   answer,
		Poster:   poster,
		Why:      why,
		Start:    block,
		Status:   "open",
	})
	return h, nil
}

// Solve submits an answer for the round identified by its commit hash.
// Returns (1, nil) on success; (0, err) otherwise.
func Solve(hash, answer string) (int, error) {
	rt.AssertOriginCall()
	v := rounds.Get(hash)
	if v == nil {
		return 0, ErrUnknownHash
	}
	r := v.(*round)
	if r.Status == "solved" {
		return 0, ErrAlreadySolved
	}
	if commitOf(answer, r.Poster, r.Start) != hash {
		return 0, ErrNotVerified
	}
	r.Status = "solved"
	r.SolvedBy = un.OriginCaller().String()
	rounds.Set(hash, r)
	addScore(r.SolvedBy, r.Start)
	return 1, nil
}

// --- getters -------------------------------------------------------------------------

// GetRound returns the round under the given commit hash, or nil.
func GetRound(hash string) *round {
	v := rounds.Get(hash)
	if v == nil {
		return nil
	}
	return v.(*round)
}

// NumRounds reports the number of stored rounds.
func NumRounds() int {
	return rounds.Size()
}

// Leaderboard returns all scores sorted by solves desc, ties by most
// recent solve desc, with rank 1..n assigned in order.
func Leaderboard() []entry {
	bySolve := map[int][]string{}
	lastByAddr := map[string]uint64{}
	scores.Iterate("", "", func(addr string, v any) bool {
		s, _ := v.(*score)
		if s == nil {
			return false
		}
		bySolve[s.N] = append(bySolve[s.N], addr)
		lastByAddr[addr] = s.Last
		return false
	})
	// sort solve counts descending
	keys := []int{}
	for k := range bySolve {
		keys = append(keys, k)
	}
	for i := 1; i < len(keys); i++ {
		c := keys[i]
		j := i - 1
		for j >= 0 && keys[j] < c {
			keys[j+1] = keys[j]
			j--
		}
		keys[j+1] = c
	}
	out := []entry{}
	rank := 1
	for _, k := range keys {
		addrs := bySolve[k]
		// sort addrs by (last desc, addr asc) for determinism
		for i := 1; i < len(addrs); i++ {
			c := addrs[i]
			j := i - 1
			for j >= 0 && (lastByAddr[addrs[j]] < lastByAddr[c] ||
				(lastByAddr[addrs[j]] == lastByAddr[c] && addrs[j] > c)) {
				addrs[j+1] = addrs[j]
				j--
			}
			addrs[j+1] = c
		}
		for _, a := range addrs {
			out = append(out, entry{Rank: rank, Who: a, N: k})
			rank++
		}
	}
	return out
}

type entry struct {
	Rank int
	Who  string
	N    int
}

func addScore(addr string, at uint64) {
	if !scores.Has(addr) {
		scores.Set(addr, &score{Last: at, N: 1})
		return
	}
	s, _ := scores.Get(addr).(*score)
	s.Last = at
	s.N++
	scores.Set(addr, s)
}

// --- render (gnoweb) ------------------------------------------------------------------

// Render returns the gnoweb page for the subpath after the realm base:
//
//	""             -> home: how it works, current round, leaderboard
//	"u/{addr}"    -> a user's personal board (their solves + last-seen)
//	"s/{hash}"    -> a single round by commit hash
func Render(subpath string) string {
	var b bytes.Buffer
	b.WriteString(`<html><head><title>riddle</title></head><body>`)
	b.WriteString(`<h1>🔮 riddle</h1>`)

	switch {
	case subpath == "" || subpath == "/":
		renderHome(&b)
	case hasPrefix(subpath, "u/"):
		renderUser(&b, subpath[2:])
	case hasPrefix(subpath, "s/"):
		renderRound(&b, subpath[2:])
	default:
		renderNotFound(&b, subpath)
	}

	b.WriteString(`</body></html>`)
	return b.String()
}

// --- render helpers -------------------------------------------------------------------

func hasPrefix(s, p string) bool {
	return len(s) >= len(p) && s[:len(p)] == p
}

func renderHome(b *bytes.Buffer) {
	b.WriteString(`<p><em>Post a riddle. Be first to knock the commit. On-chain.</em></p>`)
	b.WriteString(`<details><summary>How it works</summary><ol>`)
	b.WriteString(`<li><b>Post</b> a riddle: question, answer, a one-line poster and a one-line why. All on-chain, all revealed.</li>`)
	b.WriteString(`<li>The chain computes a <b>commit hash</b> = <code>sha256("riddle|1|" + answer + "|" + poster + "|" + block)</code> and stores the round under it.</li>`)
	b.WriteString(`<li>The first <b>Solve</b> whose answer re-verifies the commit takes +1 on the leaderboard.</li>`)
	b.WriteString(`</ol></details>`)

	b.WriteString(`<h2>Live round</h2>`)
	if r := liveRound(); r == nil {
		b.WriteString(`<p>No live round. Post one with the <b>Post</b> action.</p>`)
	} else {
		renderCard(b, r)
	}

	b.WriteString(`<h2>Leaderboard</h2>`)
	renderBoard(b, Leaderboard())
}

func liveRound() *round {
	var best *round
	rounds.Iterate("", "", func(_ string, v any) bool {
		r, _ := v.(*round)
		if r == nil || r.Status != "open" {
			return false
		}
		if best == nil || r.Start > best.Start {
			best = r
		}
		return false
	})
	return best
}

func renderCard(b *bytes.Buffer, r *round) {
	b.WriteString(`<div><p><b>` + htmlEsc(r.Question) + `</b></p>`)
	b.WriteString(`<p><b>Answer:</b> ` + htmlEsc(r.Answer) + `</p>`)
	b.WriteString(`<p><b>Poster:</b> ` + htmlEsc(r.Poster) + `</p>`)
	b.WriteString(`<p><b>Why:</b> ` + htmlEsc(r.Why) + `</p>`)
	b.WriteString(`<p><b>Commit:</b> <code>` + htmlEsc(r.Hash) + `</code></p>`)
	b.WriteString(`<p><b>Start block:</b> ` + itoa(r.Start) + `</p>`)
	b.WriteString(`</div>`)
}

func renderUser(b *bytes.Buffer, addr string) {
	v := scores.Get(addr)
	if v == nil {
		b.WriteString(`<p><b>` + htmlEsc(addr) + `</b>: no solves yet.</p>`)
		return
	}
	s, _ := v.(*score)
	b.WriteString(`<p><b>` + htmlEsc(addr) + `</b>: ` + itoa(uint64(s.N)) + ` solve(s), last at block ` + itoa(s.Last) + `.</p>`)
}

func renderRound(b *bytes.Buffer, hash string) {
	r := GetRound(hash)
	if r == nil {
		b.WriteString(`<p>Unknown round.</p>`)
		return
	}
	b.WriteString(`<h2>Round</h2>`)
	renderCard(b, r)
}

func renderNotFound(b *bytes.Buffer, p string) {
	b.WriteString(`<h1>404</h1><p>Unknown subpath: <code>` + htmlEsc(p) + `</code>. <a href="/">home</a></p>`)
}

func renderBoard(b *bytes.Buffer, lb []entry) {
	if len(lb) == 0 {
		b.WriteString(`<p>No scores yet.</p>`)
		return
	}
	b.WriteString(`<table border="1" width="100%"><tr><th>rank</th><th>who</th><th>solves</th></tr>`)
	for i := range lb {
		if i >= 20 {
			break
		}
		b.WriteString(`<tr><td>` + itoa(uint64(lb[i].Rank)) + `</td><td><code>` + htmlEsc(lb[i].Who) + `</code></td><td>` + itoa(uint64(lb[i].N)) + `</td></tr>`)
	}
	b.WriteString(`</table>`)
}

func htmlEsc(s string) string {
	var b bytes.Buffer
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '<':
			b.WriteString(`&lt;`)
		case '>':
			b.WriteString(`&gt;`)
		case '&':
			b.WriteString(`&amp;`)
		case '"':
			b.WriteString(`&quot;`)
		case '\'':
			b.WriteString(`&#39;`)
		default:
			b.WriteByte(s[i])
		}
	}
	return b.String()
}