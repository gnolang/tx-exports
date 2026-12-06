package advent

import (
	"encoding/base64"
	"strconv"
	"strings"

	"chain/runtime"
)

// v3 launches by carrying the v1 season over, the way v1 carried v0's seals.
// v1 is a private realm, so no realm can import it: the organizer reads its
// public rows over RPC (Calendar, then Attempts) and sends them here verbatim.
// This realm checks their shape and order, and anyone can compare the result
// with v1 row for row. `gnoel migrate` builds the calls. A door comes over
// in steps so no transaction grows with the number of players:
//
//	MigrateDoor(row, publicKey)  v1's Calendar row: title, clue, review time, key
//	MigrateSeals(day, rows)      a page of v1's Attempts, until it returns 0
//	FinishMigration()            opens guesses and reviews
//
// Only the seals v1 had already reviewed come over. One still pending there
// was sealed for v1's commitment domain, so its player sends it again on v3,
// where the door shows as unplayed.

// carriedDoors counts the doors MigrateDoor brought over, for the home page.
var carriedDoors int

// seasonOne is where the v1 season lives on this chain. Copied seals keep it
// as their origin, which is how the page finds the transaction that sent each
// one and dates the first solve of a door.
func seasonOne() string {
	if runtime.ChainID() == "onyx-1" {
		return "gno.land/r/g1f4k94fjje9tpeekkrnyv2qc7stwxdqp9vcfjg8/advent/v1"
	}
	return "gno.land/r/moul/advent/v1"
}

// MigrateDoor opens a v1 door on v3 from its v1 Calendar row, as it was. An
// empty publicKey keeps v1's pinned key; another one re-keys the door for the
// guesses sent from now on, for when v1's oracle key is out of reach too. The
// copied seals are already reviewed and never need decrypting again.
func MigrateDoor(cur realm, row, publicKey string) {
	assertMigrating(cur)
	f := strings.Split(strings.TrimSuffix(row, "\n"), "\t")
	if len(f) != 8 {
		panic("expected one v1 Calendar row")
	}
	day, submitted, reviewed, solves := atoi(f[0]), atoi(f[1]), atoi(f[2]), atoi(f[3])
	reviewFrom, err := strconv.ParseInt(f[4], 10, 64)
	if err != nil || reviewed < 0 || reviewed > submitted || solves < 0 || solves > reviewed {
		panic("unreadable v1 door")
	}
	if publicKey == "" {
		publicKey = f[5]
	}
	placeDoor(day, unbase64(f[6]), unbase64(f[7]), publicKey, reviewFrom)
	d := doors(day)
	d.carry, d.carrySolves = reviewed, solves
	carriedDoors++
}

// MigrateSeals appends rows of v1's Attempts for one door, in v1's order and
// under v1's IDs, and returns how many reviewed seals are left to send. A row
// past the reviewed ones is refused, so a pending guess cannot slip in.
func MigrateSeals(cur realm, day int, rows string) int {
	assertMigrating(cur)
	d := requireDoor(day)
	lines := strings.Split(strings.TrimSuffix(rows, "\n"), "\n")
	if rows == "" || len(lines) > PageLimit || len(lines) > d.carry {
		panic("expected 1 to 32 rows, none past v1's reviewed seals")
	}
	for _, line := range lines {
		f := strings.Split(line, "\t")
		if len(f) != 6 || atoi(f[0]) != d.submitted+1 {
			panic("expected the next v1 Attempts row")
		}
		status := atoi(f[4])
		if status != solved && status != missed {
			panic("v1 seal is not reviewed")
		}
		if !strings.HasPrefix(f[1], "g1") || !address(f[1]).IsValid() {
			panic("invalid player address")
		}
		assertSeal(f[2], f[3])
		origin := f[5]
		if origin == "" {
			origin = seasonOne()
		}
		d.record(f[1], f[2], f[3], origin, status)
		d.reviewed++
		if status == solved {
			d.solves++
			board.Add(f[1], 1)
		}
	}
	d.carry -= len(lines)
	if d.carry == 0 && d.solves != d.carrySolves {
		panic("the solves do not add up to v1's count")
	}
	return d.carry
}

// FinishMigration opens guesses and reviews once every copied door holds all
// its seals. Without a v1 to copy, the organizer calls it alone.
func FinishMigration(cur realm) {
	assertMigrating(cur)
	for day := 1; day <= Days; day++ {
		if d := doors(day); d != nil && d.carry > 0 {
			panic("door " + strconv.Itoa(day) + " still has seals to carry over")
		}
	}
	migrating = false
}

// Migrating reports whether the v1 season is still being carried over.
func Migrating() bool {
	return migrating
}

// Migration is what is left to carry over, for `gnoel migrate`: "closed"
// once FinishMigration ran, else one "day<TAB>seals left" row per migrated
// door that still waits for seals.
func Migration() string {
	if !migrating {
		return "closed\n"
	}
	var out strings.Builder
	for day := 1; day <= Days; day++ {
		if d := doors(day); d != nil && d.carry > 0 {
			out.WriteString(strconv.Itoa(day) + "\t" + strconv.Itoa(d.carry) + "\n")
		}
	}
	return out.String()
}

func assertMigrating(cur realm) {
	assertOrganizer(cur)
	if !migrating {
		panic("migration is closed")
	}
}

func atoi(s string) int {
	n, err := strconv.Atoi(s)
	if err != nil {
		panic("unreadable v1 number")
	}
	return n
}

func unbase64(s string) string {
	b, err := base64.StdEncoding.DecodeString(s)
	if err != nil {
		panic("unreadable v1 text")
	}
	return string(b)
}
