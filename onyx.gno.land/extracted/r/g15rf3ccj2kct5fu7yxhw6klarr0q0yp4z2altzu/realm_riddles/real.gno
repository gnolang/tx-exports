package realm_riddles

import "chain/runtime/unsafe"

// Passport is a player's durable progress record for the three Realm Riddles.
type Passport struct {
	MemoryGrove  bool
	PathLibrary  bool
	CallingBridge bool
}

// passports is realm state. Gno persists it after successful transactions.
var passports = map[address]Passport{}

// Solve validates one short answer and records the mark for the transaction's
// original signer. Later lessons unlock only after the earlier lesson is solved.
func Solve(_ realm, puzzleID string, answer string) int {
	owner := unsafe.OriginCaller()
	if !owner.IsValid() {
		panic("missing transaction signer")
	}

	passport := passports[owner]
	switch puzzleID {
	case "memory":
		if answer != "realm_scope" {
			panic("incorrect Memory Grove answer")
		}
		passport.MemoryGrove = true
	case "paths":
		if !passport.MemoryGrove {
			panic("solve the Memory Grove first")
		}
		if answer != "realm_path" {
			panic("incorrect Path Library answer")
		}
		passport.PathLibrary = true
	case "calling":
		if !passport.PathLibrary {
			panic("solve the Path Library first")
		}
		if answer != "realm_call" {
			panic("incorrect Calling Bridge answer")
		}
		passport.CallingBridge = true
	default:
		panic("unknown puzzle")
	}

	passports[owner] = passport
	return CountMarks(passport)
}

// GetPassport returns the public progress associated with an address.
func GetPassport(owner address) Passport {
	return passports[owner]
}

// CountMarks returns the number of lessons in a passport.
func CountMarks(passport Passport) int {
	marks := 0
	if passport.MemoryGrove {
		marks++
	}
	if passport.PathLibrary {
		marks++
	}
	if passport.CallingBridge {
		marks++
	}
	return marks
}

// Render is the realm's readable Gnoweb overview.
func Render(path string) string {
	return "# Realm Riddles\n\nSolve three short Gno lessons to earn an on-chain field-notebook mark.\n\nProgress is recorded by the wallet that signs each successful Solve call."
}