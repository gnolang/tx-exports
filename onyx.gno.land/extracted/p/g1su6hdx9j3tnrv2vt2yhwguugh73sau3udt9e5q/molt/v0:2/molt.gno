// Package molt moves a realm's state and coins to its next version.
//
// A realm cannot change once it is deployed: a new version is a new package
// path that starts empty. With molt, the old version holds a Source and the
// new version holds a Sink:
//
//   - The old version announces its successor, and the successor checks in
//     from its own code, which proves that code is on chain. Users then get a
//     notice period to read it and leave.
//   - The new version pulls the old version's records in order and stores
//     them. Then it takes the old version's coins.
//   - Before the new version opens, the chain checks that it kept exactly
//     what the old version held: the same records, the same digest and the
//     same coins.
//
// Methods that act for a realm take that realm's cur as a token parameter
// (_ int, rlm realm), and only work in the realm that created the object.
package molt

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
)

const (
	// MaxBatch is the most records one Export hands over.
	MaxBatch = 100
	// MaxNote is the longest announcement note, in bytes.
	MaxNote = 280
	// MaxWait is the longest notice period or deadline, in blocks.
	MaxWait = 100_000_000
	// Denom is the coin that moves with the records.
	Denom = "ugnot"

	domain = "molt/v0"
)

var (
	ErrSpoofedRealm   = errors.New("molt: realm token is not the live caller")
	ErrNotHome        = errors.New("molt: called from a realm that does not hold this object")
	ErrBadConfig      = errors.New("molt: bad configuration")
	ErrState          = errors.New("molt: not allowed in this state")
	ErrBadSuccessor   = errors.New("molt: bad successor path")
	ErrBurned         = errors.New("molt: successor was thawed and cannot be announced again")
	ErrNoteTooLong    = errors.New("molt: note too long")
	ErrNotSuccessor   = errors.New("molt: caller is not the announced successor")
	ErrNotCheckedIn   = errors.New("molt: successor has not checked in")
	ErrNoticeRunning  = errors.New("molt: notice period has not ended")
	ErrExpired        = errors.New("molt: migration deadline has passed")
	ErrNotExpired     = errors.New("molt: migration deadline has not passed")
	ErrBadBatchSize   = errors.New("molt: batch size out of range")
	ErrNotExported    = errors.New("molt: records left to export")
	ErrFrozen         = errors.New("molt: frozen while moving to the successor")
	ErrMoved          = errors.New("molt: moved to the successor")
	ErrBadBatch       = errors.New("molt: malformed batch")
	ErrDuplicateKey   = errors.New("molt: duplicate key")
	ErrCountMismatch  = errors.New("molt: record count mismatch")
	ErrDigestMismatch = errors.New("molt: digest mismatch")
	ErrCoinsMismatch  = errors.New("molt: coins received do not match coins sent")
	ErrEscrowMismatch = errors.New("molt: coins received do not match the realm's escrow")
	ErrNotLive        = errors.New("molt: not open until the migration finishes")
)

// seed is the digest before any record: it binds a migration to its two
// realms, so a digest from one migration does not validate another.
func seed(from, to string) string {
	sum := sha256.Sum256([]byte(domain + "\x00" + from + "\x00" + to))
	return string(sum[:])
}

// fold adds one record to a running digest. Lengths are prefixed, so
// ("ab", "c") and ("a", "bc") give different digests.
func fold(digest, key, value string) string {
	sum := sha256.Sum256([]byte(digest + be32(len(key)) + key + be32(len(value)) + value))
	return string(sum[:])
}

func be32(n int) string {
	return string([]byte{byte(n >> 24), byte(n >> 16), byte(n >> 8), byte(n)})
}

func hexOf(digest string) string {
	return hex.EncodeToString([]byte(digest))
}

// A batch is a sequence of records, each written as two length-prefixed
// fields: "<len>:<key><len>:<value>".
func writeRecord(b *strings.Builder, key, value string) {
	b.WriteString(strconv.Itoa(len(key)))
	b.WriteByte(':')
	b.WriteString(key)
	b.WriteString(strconv.Itoa(len(value)))
	b.WriteByte(':')
	b.WriteString(value)
}

type record struct {
	key, value string
}

func decode(batch string) []record {
	var out []record
	for i := 0; i < len(batch); {
		var r record
		r.key, i = readField(batch, i)
		r.value, i = readField(batch, i)
		out = append(out, r)
		if len(out) > MaxBatch {
			panic(ErrBadBatch)
		}
	}
	return out
}

func readField(s string, i int) (string, int) {
	j := i
	for j < len(s) && s[j] >= '0' && s[j] <= '9' {
		j++
	}
	if j == i || j-i > 9 || j >= len(s) || s[j] != ':' {
		panic(ErrBadBatch)
	}
	n, err := strconv.Atoi(s[i:j])
	if err != nil {
		panic(ErrBadBatch)
	}
	start := j + 1
	if n > len(s)-start {
		panic(ErrBadBatch)
	}
	return s[start : start+n], start + n
}

// mismatch is a failed Finish check: which one, and the two values.
type mismatch struct {
	err    error
	detail string
}

func (m mismatch) Error() string { return m.err.Error() + ": " + m.detail }
func (m mismatch) Unwrap() error { return m.err }

// validPath accepts realm paths made of the characters gno.land allows, so a
// successor path is safe to put in a link.
func validPath(p string) bool {
	if !strings.HasPrefix(p, "gno.land/r/") || len(p) > 256 {
		return false
	}
	for i := 0; i < len(p); i++ {
		c := p[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '/' || c == '.') {
			return false
		}
	}
	return true
}

// mustHome checks that rlm is the live cur of the realm that holds the object.
func mustHome(home string, rlm realm) {
	if !rlm.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	if rlm.PkgPath() != home {
		panic(ErrNotHome)
	}
}
