// Package prooftrail is ProofTrail: a commit-reveal daily shipping ledger
// for builders, as a Gno realm.
//
// The problem: "I shipped every day for 30 days" is easy to claim after the
// fact and impossible to check. ProofTrail makes the claim verifiable:
//
//  1. Commit (morning): a builder posts HashNote(note, salt) for today:
//     sha256(len(note) + ":" + note + ":" + salt), length-prefixed so the
//     note/salt boundary can never be shifted at reveal time. The note
//     stays secret; the hash and the UTC day are fixed on-chain.
//  2. Reveal (later, within 7 days): the builder opens note + salt. The
//     realm recomputes the hash; a match proves the note existed on the
//     commit day, not written in hindsight.
//  3. Endorse: any other registered builder can vouch for a revealed entry,
//     once per entry. Self-endorsement is rejected.
//  4. Streaks: consecutive UTC days with revealed entries, computed from
//     realm state. Render() is the public leaderboard.
//
// No funds are held or moved. One commit per builder per UTC day; a commit
// can never be edited or deleted, and an unrevealed commit simply expires
// after the reveal window (it never counts toward a streak).
//
// Built for the Gnome Tavern hackathon (DoraHacks, submissions close
// 18 Dec 2026 01:00 UTC). API pattern verified against gnolang/gno v1.8.1:
// crossing functions take `cur realm`, caller is cur.Previous().Address().
package prooftrail

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"chain/runtime"
)

const (
	maxNameLen    = 32
	maxNoteLen    = 280
	minSaltLen    = 8 // short salts make the secret note brute-forceable
	revealWindow  = 7 // days after commit day, inclusive
	secondsPerDay = 86400
)

type Entry struct {
	Day          int64 // UTC day number (unix seconds / 86400)
	CommitHash   string
	Height       int64
	Revealed     bool
	Note         string
	RevealDay    int64
	Endorsements int64
	endorsers    map[address]bool
}

type Builder struct {
	Addr    address
	Name    string
	Entries map[int64]*Entry
	Days    []int64 // commit days, insertion order
}

var (
	builders = map[address]*Builder{}
	names    = map[string]address{}
	order    []address
)

// ---------- exported API (crossing) ----------

// Register claims a unique display name for the caller.
func Register(cur realm, name string) string {
	caller := cur.Previous().Address()
	return register(caller, name)
}

// Commit posts today's commitment hash (hex, from HashNote(note, salt)).
func Commit(cur realm, commitHash string) string {
	caller := cur.Previous().Address()
	return commitOn(caller, today(), commitHash, runtime.ChainHeight())
}

// Reveal opens a previous commitment. day is the commit's UTC day number.
func Reveal(cur realm, day int64, note string, salt string) string {
	caller := cur.Previous().Address()
	return revealOn(caller, day, today(), note, salt)
}

// Endorse vouches for another builder's revealed entry.
func Endorse(cur realm, builderAddr address, day int64) string {
	caller := cur.Previous().Address()
	return endorse(caller, builderAddr, day)
}

// HashNote is a read-only helper so clients can compute a commitment
// exactly the way Reveal verifies it.
func HashNote(note string, salt string) string {
	return hashNote(note, salt)
}

// Today returns the current UTC day number used by Commit/Reveal.
func Today() int64 { return today() }

// GetBuilder returns one builder's headline numbers.
func GetBuilder(addr address) (name string, commits int64, revealed int64, currentStreak int64, best int64, endorsements int64, found bool) {
	b, ok := builders[addr]
	if !ok {
		return "", 0, 0, 0, 0, 0, false
	}
	rev, end := int64(0), int64(0)
	for _, d := range b.Days {
		e := b.Entries[d]
		if e.Revealed {
			rev++
			end += e.Endorsements
		}
	}
	return b.Name, int64(len(b.Days)), rev, streakEndingAt(b, today()), bestStreak(b), end, true
}

// GetEntry returns one entry. Note is empty until revealed.
func GetEntry(addr address, day int64) (commitHash string, revealed bool, note string, endorsements int64, found bool) {
	b, ok := builders[addr]
	if !ok {
		return "", false, "", 0, false
	}
	e, ok := b.Entries[day]
	if !ok {
		return "", false, "", 0, false
	}
	return e.CommitHash, e.Revealed, e.Note, e.Endorsements, true
}

// Render is the public leaderboard page (gnoweb).
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# ProofTrail — verifiable daily shipping\n\n")
	sb.WriteString("Commit a hash in the morning, reveal the note later. ")
	sb.WriteString("Streaks below are computed from revealed on-chain entries only; ")
	sb.WriteString("an unrevealed commit never counts.\n\n")
	sb.WriteString("UTC day now: **" + strconv.FormatInt(today(), 10) + "** · builders: **" +
		strconv.Itoa(len(order)) + "**\n\n")
	if len(order) == 0 {
		sb.WriteString("_No builders yet. Register, then commit today's hash._\n")
		return sb.String()
	}
	// Rank: current streak desc, then revealed desc, then name asc.
	// Stats are computed once per builder, not once per comparison.
	type row struct {
		b                            *Builder
		rev, streak, best, endorsements int64
	}
	ranked := make([]row, 0, len(order))
	for _, a := range order {
		_, _, rev, streak, best, end, _ := GetBuilder(a)
		ranked = append(ranked, row{builders[a], rev, streak, best, end})
	}
	lessRow := func(x, y row) bool {
		if x.streak != y.streak {
			return x.streak > y.streak
		}
		if x.rev != y.rev {
			return x.rev > y.rev
		}
		return x.b.Name < y.b.Name
	}
	for i := 1; i < len(ranked); i++ {
		for j := i; j > 0 && lessRow(ranked[j], ranked[j-1]); j-- {
			ranked[j], ranked[j-1] = ranked[j-1], ranked[j]
		}
	}
	sb.WriteString("| # | Builder | Streak | Best | Revealed | Endorsements | Latest revealed note |\n")
	sb.WriteString("|---|---------|--------|------|----------|--------------|----------------------|\n")
	for i, r := range ranked {
		sb.WriteString("| " + strconv.Itoa(i+1) + " | " + escape(r.b.Name) +
			" | " + strconv.FormatInt(r.streak, 10) +
			" | " + strconv.FormatInt(r.best, 10) +
			" | " + strconv.FormatInt(r.rev, 10) +
			" | " + strconv.FormatInt(r.endorsements, 10) +
			" | " + escape(latestNote(r.b)) + " |\n")
	}
	sb.WriteString("\nHow to join: `Register(name)`, then each day `Commit(HashNote(note, salt))` ")
	sb.WriteString("and later `Reveal(day, note, salt)`. Salt must be at least 8 characters; keep it secret until reveal.\n")
	return sb.String()
}

// ---------- logic (unit-tested directly) ----------

func today() int64 {
	return time.Now().Unix() / secondsPerDay
}

// hashNote is the one commitment scheme. The length prefix makes the
// encoding unambiguous: ("a:b", salt) and ("a", "b:"+salt) hashed the same
// under a plain note+":"+salt scheme, letting a revealer shift text
// between note and salt. Validation lives here so HashNote can never
// produce a commitment Reveal would refuse (empty/oversize note, short
// salt that makes the secret note guessable).
func hashNote(note string, salt string) string {
	if len(strings.TrimSpace(note)) == 0 || len(note) > maxNoteLen {
		panic("note must be 1-280 characters")
	}
	if len(salt) < minSaltLen {
		panic("salt must be at least 8 characters")
	}
	sum := sha256.Sum256([]byte(strconv.Itoa(len(note)) + ":" + note + ":" + salt))
	return hex.EncodeToString(sum[:])
}

func register(caller address, name string) string {
	name = strings.TrimSpace(name)
	if len(name) == 0 || len(name) > maxNameLen {
		panic("name must be 1-32 characters")
	}
	for i := 0; i < len(name); i++ {
		if name[i] < 0x20 || name[i] == 0x7f {
			panic("name must not contain control characters")
		}
	}
	if _, ok := builders[caller]; ok {
		panic("already registered")
	}
	// Uniqueness is case-insensitive: "Alice" must not impersonate
	// "alice" on the leaderboard. Display keeps the registered case.
	key := strings.ToLower(name)
	if _, taken := names[key]; taken {
		panic("name taken")
	}
	builders[caller] = &Builder{Addr: caller, Name: name, Entries: map[int64]*Entry{}}
	names[key] = caller
	order = append(order, caller)
	return name
}

func commitOn(caller address, day int64, commitHash string, height int64) string {
	b, ok := builders[caller]
	if !ok {
		panic("register first")
	}
	if !isHash(commitHash) {
		panic("commit hash must be 64 lowercase hex chars (sha256)")
	}
	if _, exists := b.Entries[day]; exists {
		panic("already committed today")
	}
	b.Entries[day] = &Entry{Day: day, CommitHash: commitHash, Height: height, endorsers: map[address]bool{}}
	b.Days = append(b.Days, day)
	return "committed day " + strconv.FormatInt(day, 10)
}

func revealOn(caller address, day int64, revealDay int64, note string, salt string) string {
	b, ok := builders[caller]
	if !ok {
		panic("register first")
	}
	e, ok := b.Entries[day]
	if !ok {
		panic("no commit on that day")
	}
	if e.Revealed {
		panic("already revealed")
	}
	if revealDay < day || revealDay > day+revealWindow {
		panic("reveal window closed (7 days after commit)")
	}
	// hashNote validates note (non-blank, <=280) and salt (>=8 chars).
	if hashNote(note, salt) != e.CommitHash {
		panic("hash mismatch: note+salt do not match the commitment")
	}
	e.Revealed = true
	e.Note = note
	e.RevealDay = revealDay
	return "revealed day " + strconv.FormatInt(day, 10)
}

func endorse(caller address, builderAddr address, day int64) string {
	if _, ok := builders[caller]; !ok {
		panic("register first")
	}
	if caller == builderAddr {
		panic("cannot endorse yourself")
	}
	b, ok := builders[builderAddr]
	if !ok {
		panic("unknown builder")
	}
	e, ok := b.Entries[day]
	if !ok || !e.Revealed {
		panic("entry not revealed")
	}
	if e.endorsers[caller] {
		panic("already endorsed")
	}
	e.endorsers[caller] = true
	e.Endorsements++
	return "endorsed"
}

// streakEndingAt counts consecutive revealed days ending today or yesterday
// (yesterday keeps the streak alive until today's reveal lands).
func streakEndingAt(b *Builder, day int64) int64 {
	end := day
	if !revealedOn(b, end) {
		end = day - 1
	}
	n := int64(0)
	for revealedOn(b, end) {
		n++
		end--
	}
	return n
}

func bestStreak(b *Builder) int64 {
	best, run, prev := int64(0), int64(0), int64(-2)
	// Days are insertion order = chronological for honest use; scan a
	// sorted copy so backfilled test data cannot inflate the result.
	days := make([]int64, 0, len(b.Days))
	for _, d := range b.Days {
		if revealedOn(b, d) {
			days = append(days, d)
		}
	}
	for i := 1; i < len(days); i++ {
		for j := i; j > 0 && days[j] < days[j-1]; j-- {
			days[j], days[j-1] = days[j-1], days[j]
		}
	}
	for _, d := range days {
		if d == prev+1 {
			run++
		} else {
			run = 1
		}
		prev = d
		if run > best {
			best = run
		}
	}
	return best
}

func revealedOn(b *Builder, day int64) bool {
	e, ok := b.Entries[day]
	return ok && e.Revealed
}

func latestNote(b *Builder) string {
	latest := int64(-1)
	note := ""
	for _, d := range b.Days {
		e := b.Entries[d]
		if e.Revealed && d > latest {
			latest = d
			note = e.Note
		}
	}
	return note
}

func isHash(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// escape neutralises markdown/table/HTML injection from user-supplied
// text: table pipes, links/images, emphasis, code, headings, entities,
// backslash escapes, and raw control characters all become spaces.
func escape(s string) string {
	var sb strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '|', '<', '>', '`', '[', ']', '(', ')', '#', '*', '_',
			'\\', '!', '~', '&', '{', '}':
			sb.WriteByte(' ')
		default:
			if c < 0x20 || c == 0x7f {
				sb.WriteByte(' ')
			} else {
				sb.WriteByte(c)
			}
		}
	}
	return sb.String()
}
