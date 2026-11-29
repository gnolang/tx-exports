package sandiwara

// This file is the realm's JSON read API: the same state the pages draw, as
// data a client can render without parsing markdown.
//
// # A projection, not a migration
//
// Nothing here adds state. Every function is a read over the Game and Seat
// values that already exist, so this costs no storage and cannot change a rule.
// Render is untouched, and the two must never disagree: they read the same
// fields and, for the one fact that matters most, the same predicate.
//
// # The role gate
//
// A role may not leave this realm before the dealer's reveal is open. That is
// the integrity claim the whole product rests on, and it governs the JSON
// exactly as it governs the SVG: roleOf returns "" while the phase is not DONE.
// It is defined once here so the log, the seats, and the verify payload cannot
// each grow their own copy of the condition. view_test.gno asserts the JSON and
// the SVG agree in every phase, which is what catches the two drifting apart.
//
// # Escaping is the feature
//
// encoding/json does not exist in Gno, so the writer below is hand-written and
// a title is attacker-controlled text: NewGame does not validate it. A title
// containing a quote or a newline must not be able to close the string and
// append fields. jsonString is therefore not boilerplate, it is the guard, and
// view_test.gno feeds it a hostile title and parses the result back.
//
// # Heights: what this realm knows, and what it does not
//
// A log entry used to carry an "at" height, hard-coded to 0 because the realm
// stores no per-action height. A field that is always 0 is not documentation,
// it is a claim the realm cannot back, so it is gone. What is reported instead
// is what is actually recorded:
//
//   - "phaseAt", once, at the top: the height the current phase was entered.
//   - "joinedAt", per seat: the height that seat took its place.
//
// A reader who needs the exact height of a night or vote action reads it from
// the block that carried the NightRevealed or VoteRevealed event. The action
// itself — which is what the log is for — is recorded exactly.

import (
	"strconv"
	"strings"
)

// hexDigits is the alphabet for the \u escapes and the byte-to-hex fields.
const hexDigits = "0123456789abcdef"

// --- the JSON writer -------------------------------------------------------

// jsonString renders s as a quoted JSON string.
//
// It escapes the two characters that can end a string early ('"' and '\'), the
// five that JSON requires be escaped as a pair (\b \f \n \r \t), and every
// remaining control byte as \u00XX. DEL is escaped too: it is legal unescaped,
// but escaping it costs nothing and keeps every control byte in one form.
//
// It walks bytes, not runes, so multi-byte UTF-8 passes through untouched. A
// rune walk would replace invalid bytes with U+FFFD and silently rewrite text
// this realm is supposed to be reporting faithfully.
func jsonString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\b':
			b.WriteString(`\b`)
		case '\f':
			b.WriteString(`\f`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 || c == 0x7f {
				b.WriteString(`\u00`)
				b.WriteByte(hexDigits[c>>4])
				b.WriteByte(hexDigits[c&0x0f])
				continue
			}
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

// jsonBool renders a boolean. JSON's literals are lowercase, which is the only
// reason this is a function and not strconv.FormatBool.
func jsonBool(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

// jsonInt renders an integer in base 10. JSON has one number type, so the width
// of the Go value is not part of the output.
func jsonInt(n int64) string {
	return strconv.FormatInt(n, 10)
}

// jsonHex renders a byte slice as a quoted lowercase hex string.
//
// Hex, not base64: a commitment is a hash, a third party recomputes it from
// sha256, and hex is what every other surface in this realm prints.
func jsonHex(b []byte) string {
	return jsonString(fullHex(b))
}

// --- the role gate ---------------------------------------------------------

// rolePublic reports whether the dealer's reveal is open, which is the single
// condition under which a role may leave this realm.
//
// It is deliberately a phase check and nothing else: a role is public when the
// game is DONE, whether or not the dealer was honest. A disputed game still
// shows its envelopes — that is the evidence.
func rolePublic(g *Game) bool {
	return g.Phase == PhaseDone
}

// roleOf returns the role the dealer revealed for seat i, or "" when the reveal
// is not public or the envelope was never opened.
//
// A seat whose envelope is missing reads as "" rather than as an error: a
// partially revealed table is a real state, and the JSON reports what is on
// record instead of refusing to render.
func roleOf(g *Game, i int) string {
	if !rolePublic(g) {
		return ""
	}
	if i < 0 || i >= len(g.Revealed) {
		return ""
	}
	if len(g.Revealed[i].Leaf) == 0 {
		return ""
	}
	return g.Revealed[i].Role
}

// --- the payloads ----------------------------------------------------------

// Snapshot is the table as data. A client renders from this instead of parsing
// markdown, and a third party can check a finished game without trusting this
// realm's prose.
//
// An unknown id is not an error: it returns {"found":false}, because a client
// following a stale link should draw "no such table", not a stack trace.
func Snapshot(gameID int64) string {
	if gameID < 0 || gameID >= int64(len(games)) {
		return `{"found":false}`
	}
	g := games[gameID]

	var b strings.Builder
	b.WriteString(`{"found":true`)
	b.WriteString(`,"id":` + jsonInt(g.ID))
	b.WriteString(`,"title":` + jsonString(g.Title))
	b.WriteString(`,"phase":` + jsonString(g.Phase.String()))
	b.WriteString(`,"disputed":` + jsonBool(g.Disputed))
	b.WriteString(`,"verdict":` + jsonString(g.Verdict))
	b.WriteString(`,"dealer":` + jsonString(g.Dealer.String()))
	b.WriteString(`,"minPlayers":` + jsonInt(int64(g.MinPlyrs)))
	b.WriteString(`,"maxPlayers":` + jsonInt(int64(g.MaxPlyrs)))
	// The height this phase was entered. It is the one action height the realm
	// really records, so it is the one it reports.
	b.WriteString(`,"phaseAt":` + jsonInt(g.PhaseAt))

	// The sealed commitment, so the verify page can print it and a third
	// party can compare it against the tree it rebuilds.
	b.WriteString(`,"roleRoot":` + jsonHex(g.RoleRoot))

	b.WriteString(`,"seats":[`)
	for i := range g.Seats {
		if i > 0 {
			b.WriteString(",")
		}
		writeSeatJSON(&b, g, i)
	}
	b.WriteString(`]`)

	// The opened envelopes: what the dealer claimed, and whether it held. It is
	// empty until the reveal is public, for the same reason roleOf is.
	b.WriteString(`,"revealed":[`)
	if rolePublic(g) {
		for i := range g.Revealed {
			if i > 0 {
				b.WriteString(",")
			}
			e := &g.Revealed[i]
			b.WriteString(`{"index":` + jsonInt(int64(e.Index)))
			b.WriteString(`,"role":` + jsonString(e.Role))
			b.WriteString(`,"salt":` + jsonHex(e.Salt))
			b.WriteString(`,"leaf":` + jsonHex(e.Leaf))
			b.WriteString(`,"verified":` + jsonBool(e.Verified))
			b.WriteString(`}`)
		}
	}
	b.WriteString(`]`)

	b.WriteString(`,"log":[`)
	writeLogJSON(&b, g)
	b.WriteString(`]`)

	b.WriteString(`}`)
	return b.String()
}

// writeSeatJSON writes one seat.
//
// The four action facts come from the Seat methods and are not recomputed here.
// That is the whole point of the projection: a client that trusts "owesAction"
// cannot be told by this realm that a dead seat is waiting, because the same
// function that answers the chip answers this.
func writeSeatJSON(b *strings.Builder, g *Game, i int) {
	s := &g.Seats[i]
	c := cosmeticOf(s.Addr)

	b.WriteString(`{"index":` + jsonInt(int64(i)))
	b.WriteString(`,"addr":` + jsonString(s.Addr.String()))
	b.WriteString(`,"alive":` + jsonBool(s.Alive))
	b.WriteString(`,"absent":` + jsonBool(s.IsAbsent()))
	b.WriteString(`,"hasActed":` + jsonBool(s.HasActed(g.Phase)))
	b.WriteString(`,"owesAction":` + jsonBool(s.OwesAction(g.Phase)))
	b.WriteString(`,"hasRevealed":` + jsonBool(s.HasRevealed(g.Phase)))
	b.WriteString(`,"role":` + jsonString(roleOf(g, i)))
	b.WriteString(`,"stake":` + jsonInt(s.Stake))
	b.WriteString(`,"stakeSettled":` + jsonBool(s.StakeSettled))
	b.WriteString(`,"stakeForfeited":` + jsonBool(s.StakeForfeited))
	b.WriteString(`,"expEarned":` + jsonInt(int64(s.EXPEarned)))
	b.WriteString(`,"title":` + jsonString(c.Title))
	b.WriteString(`,"cardBack":` + jsonString(c.CardBack))
	b.WriteString(`}`)
}

// writeLogJSON writes the revealed actions, phase by phase.
//
// Only revealed actions appear. An action string is not known to this realm
// until its author opens the commitment, and printing a placeholder would make
// the log claim to know something it does not.
//
// Entries carry no height. This realm does not record when an individual action
// landed, and a constant 0 would read as a real height to anyone who did not
// already know better. The height of the enclosing phase is reported once at the
// top of Snapshot, and the per-action heights are on chain as the NightRevealed
// and VoteRevealed events.
func writeLogJSON(b *strings.Builder, g *Game) {
	first := true

	for i := range g.Seats {
		s := &g.Seats[i]
		if !s.HasRevealed(PhaseNight) {
			continue
		}
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(`{"phase":"NIGHT","seat":` + jsonInt(int64(i)))
		b.WriteString(`,"action":` + jsonString(s.NightAction))
		b.WriteString(`}`)
	}

	for i := range g.Seats {
		s := &g.Seats[i]
		if !s.HasRevealed(PhaseVote) {
			continue
		}
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(`{"phase":"VOTE","seat":` + jsonInt(int64(i)))
		b.WriteString(`,"action":` + jsonString(s.VoteTarget))
		b.WriteString(`}`)
	}
}

// Games is the lobby: the newest tables, newest first.
//
// Newest first because that is the order a visitor wants: the table they just
// opened is the one at the top. The ids are stable, so a client can page by id
// without this order mattering.
//
// It is a page, not the whole ledger. `games` is append-only, so a realm with a
// few thousand tables would otherwise serialise every one of them on every poll
// of every visitor's browser — a cost that grows forever and that no single
// reader asked for. GamesPage takes the cursor; this is the "first page" case
// with the default size.
func Games() string {
	return GamesPage(DefaultPageSize, -1)
}

// GamesPage is one page of the lobby, newest first.
//
// limit is how many tables to return; a value <= 0 means DefaultPageSize, and a
// value above MaxPageSize is clamped rather than rejected, so a client cannot
// ask for an unbounded response by accident or on purpose.
//
// before is an exclusive upper bound on the id: pass the id of the oldest table
// you already have to get the next page, or a negative value to start at the
// newest. Ids are append-only and contiguous from 0, so `before` is a stable
// cursor even while new tables are being opened — a new table gets a higher id
// and cannot shift a page that is already being read.
//
// The response carries "more" so a client knows whether to offer a next page
// without guessing from the count.
func GamesPage(limit int, before int64) string {
	if limit <= 0 {
		limit = DefaultPageSize
	}
	if limit > MaxPageSize {
		limit = MaxPageSize
	}

	n := len(games)
	// Clamp the cursor into the ledger so a stale or hostile value cannot index
	// out of range. A cursor past the end simply starts at the newest table.
	start := n - 1
	if before >= 0 {
		start = int(before) - 1
		if before >= int64(n) {
			start = n - 1
		}
	}

	var b strings.Builder
	b.WriteString(`{"count":` + jsonInt(int64(n)))
	b.WriteString(`,"limit":` + jsonInt(int64(limit)))
	b.WriteString(`,"games":[`)
	written := 0
	for i := start; i >= 0 && written < limit; i-- {
		g := games[i]
		if written > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"id":` + jsonInt(g.ID))
		b.WriteString(`,"title":` + jsonString(g.Title))
		b.WriteString(`,"phase":` + jsonString(g.Phase.String()))
		b.WriteString(`,"dealer":` + jsonString(g.Dealer.String()))
		b.WriteString(`,"seats":` + jsonInt(int64(len(g.Seats))))
		b.WriteString(`,"minPlayers":` + jsonInt(int64(g.MinPlyrs)))
		b.WriteString(`,"maxPlayers":` + jsonInt(int64(g.MaxPlyrs)))
		b.WriteString(`,"disputed":` + jsonBool(g.Disputed))
		b.WriteString(`}`)
		written++
	}
	// There is a next page when the row after the last one written exists. When
	// nothing was written the cursor was already at the oldest table, so there
	// is nothing further to offer.
	b.WriteString(`],"more":` + jsonBool(written > 0 && start-written >= 0))
	b.WriteString(`}`)
	return b.String()
}

// Leaderboard is the top of the EXP table, highest EXP first.
//
// Like Games, it is a page: the ledger has one row per address that ever
// finished a game, and the page shows a leaderboard, not a census. The totals
// ride along so a client can say "showing 50 of 1200" without a second query.
func Leaderboard() string {
	return LeaderboardPage(DefaultPageSize)
}

// LeaderboardPage is one page of the EXP table, highest EXP first.
//
// The thresholds ride along so a client does not have to hard-code the numbers
// the realm enforces: if EXPNeededTitle changes, the client follows.
func LeaderboardPage(limit int) string {
	if limit <= 0 {
		limit = DefaultPageSize
	}
	if limit > MaxPageSize {
		limit = MaxPageSize
	}

	rows, total := expTop(limit)

	var b strings.Builder
	b.WriteString(`{"count":` + jsonInt(int64(total)))
	b.WriteString(`,"limit":` + jsonInt(int64(limit)))
	b.WriteString(`,"titleNeeded":` + jsonInt(int64(EXPNeededTitle)))
	b.WriteString(`,"cardBackNeeded":` + jsonInt(int64(EXPNeededCardBack)))
	b.WriteString(`,"capNeeded":` + jsonInt(int64(EXPNeededCap)))
	b.WriteString(`,"capCeil":` + jsonInt(int64(MaxPlayersCeilEXP)))
	b.WriteString(`,"rows":[`)
	for i, r := range rows {
		if i > 0 {
			b.WriteString(",")
		}
		c := cosmeticOfKey(r.Addr)
		b.WriteString(`{"addr":` + jsonString(r.Addr))
		b.WriteString(`,"exp":` + jsonInt(int64(r.EXP)))
		b.WriteString(`,"cardBack":` + jsonString(c.CardBack))
		b.WriteString(`,"title":` + jsonString(c.Title))
		b.WriteString(`}`)
	}
	b.WriteString(`],"more":` + jsonBool(total > len(rows)))
	b.WriteString(`}`)
	return b.String()
}

// GameCount is how many tables exist, so a client knows when to stop.
func GameCount() int64 {
	return int64(len(games))
}
