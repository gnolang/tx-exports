// Package spec defines the Stiles scenario language and the harness contract.
//
// A scenario is one line of text, steps separated by ';':
//
//	alice checkin; wait 100; alice checkin; attacker claim 300
//
// Each step is "actor op args..." or "wait N" (advance the sandbox height by N).
// Scenarios are data, never deployed code; the harness maps each op to the
// engine's public API.
package spec

import (
	"chain"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/rules"
)

const (
	MaxSteps      = 32
	MaxArgs       = 4
	MaxInvariants = 9 // plus RULES-REPRODUCE: at most 10 regressions, which fit an empty suite
	MaxTextBytes  = 2000
	MaxOpLen      = 16
	MaxArgLen     = 64
	MaxWait       = 1_000_000
	OpWait        = "wait"
)

// Severity of a broken invariant. High and Critical findings block VERIFIED.
type Severity int

const (
	Info Severity = iota
	Low
	Medium
	High
	Critical
)

func (s Severity) String() string {
	switch s {
	case Info:
		return "Info"
	case Low:
		return "Low"
	case Medium:
		return "Medium"
	case High:
		return "High"
	case Critical:
		return "Critical"
	}
	return "Severity(" + strconv.Itoa(int(s)) + ")"
}

// Step is one parsed scenario step. For "wait N", Actor is empty and Args is [N].
type Step struct {
	Actor string
	Op    string
	Args  []string
}

// WaitBlocks returns N for a "wait N" step.
func (s Step) WaitBlocks() int64 {
	if s.Op != OpWait || len(s.Args) != 1 {
		return 0
	}
	n, _ := strconv.ParseInt(s.Args[0], 10, 64)
	return n
}

// Parse turns scenario text into steps. Every error names its step, counted from 1.
func Parse(text string) ([]Step, error) {
	if len(text) > MaxTextBytes {
		return nil, errors.New("scenario: longer than 2000 bytes")
	}
	raw := strings.Split(text, ";")
	if len(raw) > MaxSteps {
		return nil, errors.New("scenario: more than 32 steps")
	}
	steps := make([]Step, 0, len(raw))
	for i, part := range raw {
		f := strings.Fields(part)
		if len(f) == 0 {
			return nil, stepErr(i, "empty step")
		}
		if f[0] == OpWait {
			if len(f) != 2 {
				return nil, stepErr(i, "wait takes one block count")
			}
			n, err := strconv.ParseInt(f[1], 10, 64)
			if err != nil || n < 1 || n > MaxWait || strconv.FormatInt(n, 10) != f[1] {
				return nil, stepErr(i, "wait count must be 1-1000000")
			}
			steps = append(steps, Step{Op: OpWait, Args: []string{f[1]}})
			continue
		}
		if _, ok := ActorAddress(f[0]); !ok {
			return nil, stepErr(i, "unknown actor "+quote(f[0])+" (use "+strings.Join(Aliases(), ", ")+")")
		}
		if len(f) < 2 {
			return nil, stepErr(i, "missing op")
		}
		if !validOp(f[1]) {
			return nil, stepErr(i, "op must be 1-16 lowercase letters")
		}
		if f[1] == OpWait {
			return nil, stepErr(i, "wait takes no actor: write \"wait N\"")
		}
		args := f[2:]
		if len(args) > MaxArgs {
			return nil, stepErr(i, "more than 4 args")
		}
		for _, a := range args {
			if len(a) > MaxArgLen {
				return nil, stepErr(i, "arg longer than 64 bytes")
			}
			if !validArg(a) {
				return nil, stepErr(i, "args may use only letters, digits and _ . : -")
			}
		}
		steps = append(steps, Step{Actor: f[0], Op: f[1], Args: append([]string{}, args...)})
	}
	return steps, nil
}

// Encode returns the canonical text: single spaces inside a step, "; " between steps.
func Encode(steps []Step) string {
	parts := make([]string, len(steps))
	for i, s := range steps {
		fields := []string{}
		if s.Op != OpWait {
			fields = append(fields, s.Actor)
		}
		fields = append(fields, s.Op)
		fields = append(fields, s.Args...)
		parts[i] = strings.Join(fields, " ")
	}
	return strings.Join(parts, "; ")
}

// Canonical parses text and re-encodes it. Whitespace variants of one
// scenario share a canonical form, and so share a scenario hash.
func Canonical(text string) (string, []Step, error) {
	steps, err := Parse(text)
	if err != nil {
		return "", nil, err
	}
	// Encode always re-parses to the same steps: aliases, ops, wait counts
	// and args are validated to contain no whitespace and no ';', so
	// splitting the encoding gives back exactly these fields
	// (TestCanonicalRoundTrip). Re-parsing here would double the cost.
	return Encode(steps), steps, nil
}

var aliasNames = []string{"admin", "alice", "attacker", "bob", "carol"}

// Aliases lists the fixed actor names, sorted.
func Aliases() []string { return append([]string{}, aliasNames...) }

// ActorAddress maps an alias to its constant test address. The addresses
// are hash-derived (chain.PackageAddress of "stiles.actor/<alias>"), so no
// private key exists for them and they can never be funded or used to sign.
func ActorAddress(alias string) (address, bool) {
	for _, a := range aliasNames {
		if a == alias {
			return chain.PackageAddress("stiles.actor/" + alias), true
		}
	}
	return "", false
}

// Invariant is one promise a harness checks after every step.
type Invariant struct {
	ID       string // e.g. "INV-2"
	Severity Severity
	Desc     string       // plain-language promise shown in the UI
	Check    func() error // nil means the promise holds
}

// Harness drives a fresh, throwaway engine instance for Stiles.
//
// Rules for harness authors: live in a /p/ package; never import a realm;
// never hold or request a realm value; never use banker; return errors
// rather than panic; be deterministic (no map iteration order, no chain
// height except the height argument). A harness declared in a realm runs
// under that realm's authority, so any panic in it aborts the whole run.
type Harness interface {
	Reset(rs rules.RuleSet) // build a fresh engine under these rules
	Apply(actor address, op string, args []string, height int64) error
	Invariants() []Invariant
	Ledger() []rules.ActionRecord
	Scores() []rules.ActorScore // sorted by address
}

// Factory builds a fresh Harness. It must be a top-level func in a /p/ package.
type Factory func() Harness

func validOp(s string) bool {
	if len(s) == 0 || len(s) > MaxOpLen {
		return false
	}
	for _, c := range s {
		if c < 'a' || c > 'z' {
			return false
		}
	}
	return true
}

// validArg allows only characters that are safe inside a shell command, a
// Gno string literal, Markdown and the line encodings Stiles stores.
func validArg(s string) bool {
	if len(s) == 0 {
		return false
	}
	for _, c := range s {
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == '_' || c == '.' || c == ':' || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

// ValidInvariantID reports whether id is 1-16 characters of A-Z, 0-9 and '-'.
func ValidInvariantID(id string) bool {
	if len(id) == 0 || len(id) > 16 {
		return false
	}
	for _, c := range id {
		if !((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-') {
			return false
		}
	}
	return true
}

// Valid reports whether s is one of the five defined severities.
func (s Severity) Valid() bool { return s >= Info && s <= Critical }

func stepErr(i int, msg string) error {
	return errors.New("scenario: step " + strconv.Itoa(i+1) + ": " + msg)
}

func quote(s string) string { return "\"" + s + "\"" }
