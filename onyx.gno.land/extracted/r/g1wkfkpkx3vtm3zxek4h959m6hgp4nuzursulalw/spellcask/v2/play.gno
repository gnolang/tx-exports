package spellcask

import (
	"strings"

	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/hive/v1"
)

// Play submits one or more words separated by spaces or commas for today's puzzle.
// Valid new words are scored and kept. Invalid or repeated words are listed in the
// returned message and do not abort the call. It panics only when no word scored,
// so a wasted transaction is rolled back.
func Play(cur realm, words string) string {
	who := cur.Previous().Address()
	day := today()
	b := boardFor(day)

	e := b.entryOf(who)
	firstToday := e == nil
	if firstToday {
		e = &entry{}
	}

	gained, scored := 0, 0
	var rejected []string
	for _, w := range strings.FieldsFunc(strings.ToLower(words), isSeparator) {
		if e.found(w) {
			rejected = append(rejected, w+" was already found")
			continue
		}
		points, pangram, err := hive.Check(b.Puzzle, w)
		if err != nil {
			rejected = append(rejected, w+" "+err.Error())
			continue
		}
		e.add(w, points, pangram)
		gained += points
		scored++
	}
	if scored == 0 {
		panic("nothing scored: " + joinOr(rejected, "no words given"))
	}

	b.save(who, e)
	playedOn(who, day, gained, firstToday)

	msg := ufmt.Sprintf("+%d point%s for %d word%s. Today: %d/%d, %s.",
		gained, plural(gained), scored, plural(scored), e.Score, b.Puzzle.MaxScore, hive.RankOf(e.Score, b.Puzzle.MaxScore).Name)
	if len(rejected) > 0 {
		msg += " Not scored: " + strings.Join(rejected, "; ") + "."
	}
	return msg
}

func isSeparator(r rune) bool { return r == ' ' || r == ',' }

func joinOr(parts []string, empty string) string {
	if len(parts) == 0 {
		return empty
	}
	return strings.Join(parts, "; ")
}
