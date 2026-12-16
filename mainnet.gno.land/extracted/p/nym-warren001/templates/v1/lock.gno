package templates

import (
	"crypto/sha256"
	"strconv"

	"gno.land/p/nym-warren001/kit/v1"
)

// Lengths a Lock code may have.
const (
	MinDigits = 3
	MaxDigits = 8
)

// Code is actor's combination for the Lock in room. It is the decimal
// digits of the hex SHA-256 digest of room + "|" + actor, read left to right
// with the letters a-f skipped, cut to digits characters: a digest that
// begins 630a3c5c4e… gives the 4-digit code 6303.
//
// Every hex character is uniform over 16 values, so the ones kept are
// uniform over 0-9: the code has no modulo bias. (Were a digest to hold fewer
// decimal digits than needed, it would be hashed again; with at most 8 needed
// from 64 characters, that does not happen in practice.) Any program can
// compute a code, which is the point: another room reveals it as a clue,
//
//	templates.Code(observatoryPath, ctx.Actor, 4)
//
// and a web client can show it. Codes are puzzles, not secrets.
//
// Code panics unless MinDigits <= digits <= MaxDigits.
func Code(room string, actor address, digits int) string {
	if digits < MinDigits || digits > MaxDigits {
		panic("templates: Code needs " + strconv.Itoa(MinDigits) + " to " + strconv.Itoa(MaxDigits) + " digits")
	}
	sum := sha256.Sum256([]byte(room + "|" + actor.String()))
	code := make([]byte, 0, digits)
	for {
		for _, b := range sum {
			// The two hex characters of b, high nibble first.
			for _, nib := range [2]byte{b >> 4, b & 0x0f} {
				if nib < 10 {
					code = append(code, '0'+nib)
					if len(code) == digits {
						return string(code)
					}
				}
			}
		}
		sum = sha256.Sum256(sum[:])
	}
}

// Lock is a combination lock: "dial <code> on <noun>" or "enter <code> on
// <noun>" ("dial 4 8 1 5" works too). The right code is different for every
// player: Code(ctx.Room, ctx.Actor, Digits). Some other room usually reveals
// it, so the player has to go and look.
//
// The first right code grants Reward, marks the room solved if Solves is set,
// and moves the player through Move if set. The lock then stays open for that
// player, remembered in the flag FlagKey() ("lock-<Name>", value "open").
// With Move set the Lock also gates "go <Move>" like a Door, so the exit
// behind it cannot simply be walked through (when the room declares "go").
//
// The code depends only on the room and the player, so a room should hold
// one Lock.
type Lock struct {
	Name   string    // what it is called in messages, e.g. "brass dial"; default Noun, else "lock"
	Noun   string    // what players dial on, e.g. "telescope"; default Name
	Digits int       // code length, MinDigits..MaxDigits; 0 means 4
	Reward kit.Grant // item for the first right code; zero for none
	Move   string    // exit to move the player through once open; "" for none
	Solves bool      // the right code solves the room
	Right  string    // default "The <name> clicks open."
	Wrong  string    // default "The <name> does not budge."
}

// Handle handles "dial" and "enter" with a code for this lock, and "go
// <Move>".
func (l Lock) Handle(ctx kit.Ctx) (kit.Reply, bool) {
	if l.Move != "" && ctx.Verb == "go" {
		l.check() // on every move, for the reason Door gives
		if goal(ctx) != l.Move {
			return kit.Reply{}, false
		}
		if !l.IsOpen(ctx) {
			return kit.Say("The " + l.name() + " is locked."), true
		}
		return through(ctx, l.Move), true
	}
	if ctx.Verb != "dial" && ctx.Verb != "enter" {
		return kit.Reply{}, false
	}
	code, others := splitCode(ctx.Args)
	if len(others) > 0 && !refers(others, l.Noun, l.Name, l.name()) {
		return kit.Reply{}, false // dialling something else
	}
	if code == "" && len(others) == 0 && ctx.Verb == "enter" {
		return kit.Reply{}, false // a bare "enter" is about going in, not about us
	}
	l.check()
	return l.dial(ctx, code), true
}

// IsOpen reports whether the player in ctx has opened the lock.
func (l Lock) IsOpen(ctx kit.Ctx) bool { return ctx.HasFlag(l.FlagKey()) }

// FlagKey is the per-player flag recording the opening.
func (l Lock) FlagKey() string { return flagKey("lock-", l.name()) }

func (l Lock) dial(ctx kit.Ctx, code string) kit.Reply {
	key := l.FlagKey()
	if ctx.HasFlag(key) {
		return l.through(ctx, kit.Say("The "+l.name()+" is already open."))
	}
	n := l.digits()
	if len(code) != n {
		return kit.Say("The " + l.name() + " takes a " + strconv.Itoa(n) + "-digit code.")
	}
	if code != Code(ctx.Room, ctx.Actor, n) {
		return kit.Say(orElse(l.Wrong, "The "+l.name()+" does not budge."))
	}
	r := kit.Say(orElse(l.Right, "The "+l.name()+" clicks open.")).Set(key, "open")
	if prize, ok := reward(l.Reward, "Lock", l.name()); ok {
		r = give(r, prize, "You receive the "+prize.Name+".")
	}
	if l.Solves {
		r = r.Solve()
	}
	return l.through(ctx, r)
}

// through adds the move through Move, when there is one to make.
func (l Lock) through(ctx kit.Ctx, r kit.Reply) kit.Reply {
	if l.Move != "" && ctx.HasExit(l.Move) {
		return r.Go(l.Move)
	}
	return r
}

func (l Lock) name() string { return orElse(l.Name, orElse(l.Noun, "lock")) }

func (l Lock) digits() int {
	if l.Digits == 0 {
		return 4
	}
	return l.Digits
}

func (l Lock) check() {
	switch n := l.digits(); {
	case n < MinDigits || n > MaxDigits:
		fail("Lock", l.name(), "Digits must be "+strconv.Itoa(MinDigits)+" to "+strconv.Itoa(MaxDigits))
	case l.Move != "" && !exitWord(l.Move):
		fail("Lock", l.name(), "Move must be an exit name, spelled as the world spells it (north, not n)")
	}
	checkGrant(l.Reward, "Lock", l.name())
}

// splitCode separates a dialled code from the other words of a command:
// every all-digit word joins the code, so "dial 4 8 1 5" is "4815", and
// filler words (on, into, in, to, at, code) are dropped.
func splitCode(args []string) (code string, others []string) {
	for _, a := range args {
		switch {
		case isDigits(a):
			code += a
		case a == "on" || a == "into" || a == "in" || a == "to" || a == "at" || a == "code":
		default:
			others = append(others, a)
		}
	}
	return code, others
}

func isDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}
