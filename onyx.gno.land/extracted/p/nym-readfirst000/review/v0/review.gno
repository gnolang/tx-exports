// Package review holds the pure building blocks of Readfirst: the review
// checklist, the commit-reveal hashes, the stake-free random draw, the
// quorum tally and the conversion of a package path into an entry of
// gnoweb's -trusted-paths list.
//
// Nothing here keeps state, so any realm can reuse it for its own jury.
package review

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
)

// Verdict is what a reviewer or a juror decides.
type Verdict int

const (
	NoVerdict Verdict = iota
	// Review verdicts.
	Clear    // the package passes every applicable check
	Concerns // at least one check fails; findings are published
	Invalid  // the path is not reviewable (missing, private, not live)
	// Jury verdicts.
	Uphold  // the challenge is right: the clearance is revoked
	Dismiss // the challenge is wrong: the clearance stands
)

var verdictNames = []string{"none", "clear", "concerns", "invalid", "uphold", "dismiss"}

func (v Verdict) String() string {
	if v < 0 || int(v) >= len(verdictNames) {
		return "unknown"
	}
	return verdictNames[v]
}

// ParseVerdict reads a verdict name as typed in a gnoweb form.
func ParseVerdict(s string) (Verdict, error) {
	s = strings.ToLower(strings.TrimSpace(s))
	for i, name := range verdictNames {
		if i > 0 && name == s {
			return Verdict(i), nil
		}
	}
	return NoVerdict, errors.New("unknown verdict " + strconv.Quote(s))
}

// IsReviewVerdict reports whether v can close a review round.
func (v Verdict) IsReviewVerdict() bool { return v == Clear || v == Concerns || v == Invalid }

// IsJuryVerdict reports whether v can close a challenge round.
func (v Verdict) IsJuryVerdict() bool { return v == Uphold || v == Dismiss }

// Check is one line of the review checklist.
type Check struct {
	Key   string
	Title string
	// Source is the document the check comes from.
	Source string
}

// Checks is the checklist every reviewer answers. Items 2 to 14 are the
// review checklist of docs/resources/gno-ai-contract-review.md in the gno
// repository, in its order; 1, 15 and 16 are Readfirst's own.
var Checks = []Check{
	{"not-private", "The package is not `private`: a private package can be re-uploaded at the same path, so a review of it cannot hold", "Readfirst"},
	{"cur-identity", "Authenticated mutators take `cur realm` and read identity from it", "gno-ai-contract-review"},
	{"no-unsafe-realm", "No `unsafe.PreviousRealm`/`CurrentRealm` alongside `cur realm` parameters", "gno-ai-contract-review"},
	{"payment-guard", "Payment-guarded functions use `cur.Previous().IsUserCall()`", "gno-ai-contract-review"},
	{"no-state-pointer", "No exported function returns a pointer to internal mutable state", "gno-ai-contract-review"},
	{"no-p-mutator-pointer", "No exported function returns a `/p/`-type pointer whose type has mutation methods", "gno-ai-contract-review"},
	{"no-pointer-fields", "No exported `/p/`-struct field is itself a pointer to a type with mutation methods", "gno-ai-contract-review"},
	{"no-p-callbacks", "No method invokes a caller-supplied callback with a `/p/`-typed parameter", "gno-ai-contract-review"},
	{"canonical-interfaces", "Interface parameters from external callers are guarded with canonical-type asserts", "gno-ai-contract-review"},
	{"no-stored-realm", "No `realm`-typed value in package-level vars, struct fields, or closure captures", "gno-ai-contract-review"},
	{"private-iterators", "`/p/`-type fields with callback iterators are unexported", "gno-ai-contract-review"},
	{"state-types-in-r", "Data types holding sensitive state are declared in this realm (`/r/`), not in shared `/p/`", "gno-ai-contract-review"},
	{"render-sanitized", "`Render` sanitizes path segments, keys, and user-supplied values", "gno-ai-contract-review"},
	{"single-denom", "Single-denom balance checks use `GetCoin(addr, denom)`, not `GetCoins(addr).AmountOf(denom)`", "gno-ai-contract-review"},
	{"admin-bounded", "No address can move or freeze user funds beyond what the realm's own rules allow", "Readfirst"},
	{"storage-bounded", "No public call lets one user grow storage or loops without bound", "Readfirst"},
}

// NumChecks is the length of every checklist answer.
var NumChecks = len(Checks)

// Checklist answers, one character per check, in the order of Checks.
const (
	Pass = 'y'
	Fail = 'n'
	NA   = '-'
)

// ValidateChecklist checks an answer string against a review verdict:
// a clear verdict has no failing check, a concerns verdict has at least
// one, and an invalid verdict may leave every check unanswered.
func ValidateChecklist(v Verdict, answers string) error {
	if len(answers) != NumChecks {
		return errors.New("checklist must have " + strconv.Itoa(NumChecks) + " answers, got " + strconv.Itoa(len(answers)))
	}
	fails := 0
	for i := 0; i < len(answers); i++ {
		switch answers[i] {
		case Pass, NA:
		case Fail:
			fails++
		default:
			return errors.New("checklist answer " + strconv.Itoa(i+1) + " must be y, n or -")
		}
	}
	switch v {
	case Clear:
		if fails > 0 {
			return errors.New("a clear verdict cannot fail a check")
		}
		if answers[0] != Pass {
			return errors.New("a clear verdict must confirm the package is not private")
		}
	case Concerns:
		if fails == 0 {
			return errors.New("a concerns verdict must fail at least one check")
		}
	case Invalid:
	default:
		return errors.New("not a review verdict: " + v.String())
	}
	return nil
}

const sep = "\x1f" // ASCII unit separator: cannot appear in any field below

// ReviewCommit is the hash a reviewer commits before revealing. The
// reviewer's address is inside, so a commit cannot be copied by another
// seat. Off-chain tools must build the same string.
func ReviewCommit(requestID uint64, reviewer address, v Verdict, codeHash, checklist, salt string) string {
	return hashParts("readfirst/review/v0", strconv.FormatUint(requestID, 10), reviewer.String(), v.String(), codeHash, checklist, salt)
}

// JuryCommit is the hash a juror commits before revealing.
func JuryCommit(challengeID uint64, juror address, v Verdict, salt string) string {
	return hashParts("readfirst/jury/v0", strconv.FormatUint(challengeID, 10), juror.String(), v.String(), salt)
}

func hashParts(parts ...string) string {
	sum := sha256.Sum256([]byte(strings.Join(parts, sep)))
	return hex.EncodeToString(sum[:])
}

// ValidateSalt keeps salts long enough to resist guessing and free of the
// separator.
func ValidateSalt(salt string) error {
	if len(salt) < 16 || len(salt) > 128 {
		return errors.New("salt must be 16 to 128 characters")
	}
	if strings.Contains(salt, sep) {
		return errors.New("salt must not contain the unit separator")
	}
	return nil
}

// ValidateCodeHash accepts a lowercase hex sha256.
func ValidateCodeHash(h string) error {
	if len(h) != 64 {
		return errors.New("code hash must be 64 hex characters")
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return errors.New("code hash must be lowercase hex")
		}
	}
	return nil
}

// Draw picks seats distinct candidates, uniformly, from a seed. The
// candidates slice is not modified. It returns nil when there are not
// enough candidates.
func Draw(candidates []address, seats int, seed []byte) []address {
	if seats <= 0 || len(candidates) < seats {
		return nil
	}
	pool := make([]address, len(candidates))
	copy(pool, candidates)
	r := &stream{seed: seed}
	for i := 0; i < seats; i++ {
		j := i + int(r.uniform(uint64(len(pool)-i)))
		pool[i], pool[j] = pool[j], pool[i]
	}
	return pool[:seats]
}

// stream turns a seed into an endless sequence of sha256 blocks.
type stream struct {
	seed    []byte
	counter uint64
}

func (s *stream) next() uint64 {
	msg := append([]byte{}, s.seed...)
	msg = append(msg, []byte(sep+strconv.FormatUint(s.counter, 10))...)
	s.counter++
	sum := sha256.Sum256(msg)
	var v uint64
	for i := 0; i < 8; i++ {
		v = v<<8 | uint64(sum[i])
	}
	return v
}

// uniform returns a value in [0, n) without modulo bias.
func (s *stream) uniform(n uint64) uint64 {
	const max = ^uint64(0)
	limit := max - max%n
	for {
		v := s.next()
		if v < limit {
			return v % n
		}
	}
}

// Vote is one revealed decision.
type Vote struct {
	Verdict  Verdict
	CodeHash string // empty for jury votes
}

// Tally returns the decision shared by at least quorum votes. With a
// quorum above half the seats at most one decision can reach it.
func Tally(votes []Vote, quorum int) (Vote, bool) {
	for i, a := range votes {
		n := 0
		for _, b := range votes[i:] {
			if a == b {
				n++
			}
		}
		if n >= quorum {
			return a, true
		}
	}
	return Vote{}, false
}

const domainPrefix = "gno.land/"

// ValidatePkgPath accepts a realm or pure package path of this chain:
// gno.land/r/... or gno.land/p/..., lowercase segments of letters,
// digits, '_', '-' and '.'.
func ValidatePkgPath(path string) error {
	if len(path) > 256 {
		return errors.New("path too long")
	}
	rest := strings.TrimPrefix(path, domainPrefix)
	if rest == path || !(strings.HasPrefix(rest, "r/") || strings.HasPrefix(rest, "p/")) {
		return errors.New("path must start with gno.land/r/ or gno.land/p/")
	}
	segs := strings.Split(rest[2:], "/")
	if len(segs) < 2 {
		return errors.New("path must name a package under a namespace")
	}
	for _, s := range segs {
		if s == "" {
			return errors.New("empty path segment")
		}
		// Same alphabet as the chain's package paths; a dot would also
		// stop the entry from matching in gnoweb's -trusted-paths.
		for i := 0; i < len(s); i++ {
			c := s[i]
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '-') {
				return errors.New("invalid character in path: " + strconv.Quote(string(c)))
			}
		}
	}
	return nil
}

// TrustedEntry turns a package path into an entry of gnoweb's
// -trusted-paths flag: no domain, no r/ or p/ prefix
// (gno.land/r/alice/app -> alice/app).
func TrustedEntry(path string) (string, error) {
	if err := ValidatePkgPath(path); err != nil {
		return "", err
	}
	return strings.TrimPrefix(path, domainPrefix)[2:], nil
}

// Namespace returns the first segment after r/ or p/: a g1 address or a
// registered name.
func Namespace(path string) string {
	rest := strings.TrimPrefix(path, domainPrefix)
	if len(rest) < 3 {
		return ""
	}
	ns, _, _ := strings.Cut(rest[2:], "/")
	return ns
}

// BPS applies a basis-point share to an amount, rounding down.
func BPS(amount, bps int64) int64 {
	return amount/10000*bps + amount%10000*bps/10000
}
