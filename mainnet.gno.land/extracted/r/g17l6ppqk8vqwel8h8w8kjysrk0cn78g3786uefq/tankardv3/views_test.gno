package tankardv3

import (
	"strings"
	"testing"
	"time"
)

// The JSON views are the realm's public API: the web app, the trading agent and
// anyone reading with vm/qeval all parse them. They are built by hand with a
// strings.Builder, which is fast and has no dependencies but also means a stray
// comma or a renamed key ships silently and breaks every reader at once.
//
// So this file does two things. It parses every view with a small JSON reader,
// which is enough to catch a malformed document; and it pins the keys the
// readers depend on, with the value type each one must have. A field that
// disappears or changes from a number to a string fails here instead of in a
// browser.

type jsonScan struct {
	src string
	i   int
	err string
}

func (p *jsonScan) fail(why string) bool {
	if p.err == "" {
		p.err = why + " at byte " + itoa(int64(p.i))
	}
	return false
}

func (p *jsonScan) skipSpace() {
	for p.i < len(p.src) {
		c := p.src[p.i]
		if c == ' ' || c == '\n' || c == '\t' || c == '\r' {
			p.i++
			continue
		}
		return
	}
}

func (p *jsonScan) literal(word string) bool {
	if p.i+len(word) > len(p.src) || p.src[p.i:p.i+len(word)] != word {
		return p.fail("bad literal, wanted " + word)
	}
	p.i += len(word)
	return true
}

func (p *jsonScan) str() bool {
	if p.src[p.i] != '"' {
		return p.fail("expected a string")
	}
	p.i++
	for p.i < len(p.src) {
		c := p.src[p.i]
		if c == '"' {
			p.i++
			return true
		}
		if c < 0x20 {
			return p.fail("raw control character in a string")
		}
		if c == '\\' {
			p.i++
			if p.i >= len(p.src) {
				return p.fail("escape at end of input")
			}
			e := p.src[p.i]
			if e == 'u' {
				if p.i+4 >= len(p.src) {
					return p.fail("short unicode escape")
				}
				p.i += 5
				continue
			}
			if e != '"' && e != '\\' && e != '/' && e != 'b' && e != 'f' && e != 'n' && e != 'r' && e != 't' {
				return p.fail("unknown escape")
			}
			p.i++
			continue
		}
		p.i++
	}
	return p.fail("unterminated string")
}

func (p *jsonScan) number() bool {
	start := p.i
	if p.i < len(p.src) && p.src[p.i] == '-' {
		p.i++
	}
	digits := 0
	for p.i < len(p.src) && p.src[p.i] >= '0' && p.src[p.i] <= '9' {
		p.i++
		digits++
	}
	if digits == 0 {
		return p.fail("not a number, not a literal")
	}
	if p.i < len(p.src) && p.src[p.i] == '.' {
		p.i++
		frac := 0
		for p.i < len(p.src) && p.src[p.i] >= '0' && p.src[p.i] <= '9' {
			p.i++
			frac++
		}
		if frac == 0 {
			return p.fail("decimal point with no digits")
		}
	}
	if p.i < len(p.src) && (p.src[p.i] == 'e' || p.src[p.i] == 'E') {
		p.i++
		if p.i < len(p.src) && (p.src[p.i] == '+' || p.src[p.i] == '-') {
			p.i++
		}
		exp := 0
		for p.i < len(p.src) && p.src[p.i] >= '0' && p.src[p.i] <= '9' {
			p.i++
			exp++
		}
		if exp == 0 {
			return p.fail("exponent with no digits")
		}
	}
	if p.i == start {
		return p.fail("empty number")
	}
	return true
}

func (p *jsonScan) object(depth int) bool {
	p.i++ // {
	p.skipSpace()
	if p.i < len(p.src) && p.src[p.i] == '}' {
		p.i++
		return true
	}
	for {
		p.skipSpace()
		if !p.str() {
			return false
		}
		p.skipSpace()
		if p.i >= len(p.src) || p.src[p.i] != ':' {
			return p.fail("expected a colon")
		}
		p.i++
		if !p.value(depth + 1) {
			return false
		}
		p.skipSpace()
		if p.i >= len(p.src) {
			return p.fail("object ended early")
		}
		if p.src[p.i] == ',' {
			p.i++
			continue
		}
		if p.src[p.i] == '}' {
			p.i++
			return true
		}
		return p.fail("expected a comma or a closing brace")
	}
}

func (p *jsonScan) array(depth int) bool {
	p.i++ // [
	p.skipSpace()
	if p.i < len(p.src) && p.src[p.i] == ']' {
		p.i++
		return true
	}
	for {
		if !p.value(depth + 1) {
			return false
		}
		p.skipSpace()
		if p.i >= len(p.src) {
			return p.fail("array ended early")
		}
		if p.src[p.i] == ',' {
			p.i++
			continue
		}
		if p.src[p.i] == ']' {
			p.i++
			return true
		}
		return p.fail("expected a comma or a closing bracket")
	}
}

func (p *jsonScan) value(depth int) bool {
	if depth > 40 {
		return p.fail("nested deeper than 40 levels")
	}
	p.skipSpace()
	if p.i >= len(p.src) {
		return p.fail("input ended where a value was expected")
	}
	switch p.src[p.i] {
	case '{':
		return p.object(depth)
	case '[':
		return p.array(depth)
	case '"':
		return p.str()
	case 't':
		return p.literal("true")
	case 'f':
		return p.literal("false")
	case 'n':
		return p.literal("null")
	}
	return p.number()
}

func validJSON(src string) (bool, string) {
	p := &jsonScan{src: src}
	if !p.value(0) {
		return false, p.err
	}
	p.skipSpace()
	if p.i != len(p.src) {
		return false, "trailing content at byte " + itoa(int64(p.i))
	}
	return true, ""
}

// firstValueByte returns the first non-space byte after `"key":`, or 0 when the
// key is not in the document at all.
func firstValueByte(src, key string) byte {
	needle := `"` + key + `":`
	at := strings.Index(src, needle)
	if at < 0 {
		return 0
	}
	i := at + len(needle)
	for i < len(src) && (src[i] == ' ' || src[i] == '\n' || src[i] == '\t' || src[i] == '\r') {
		i++
	}
	if i >= len(src) {
		return 0
	}
	return src[i]
}

func wantType(t *testing.T, doc, key string, want byte) {
	t.Helper()
	got := firstValueByte(doc, key)
	if got == 0 {
		t.Fatalf("%q is missing from the view", key)
	}
	ok := false
	switch want {
	case 'n': // a number
		ok = got == '-' || (got >= '0' && got <= '9')
	case 's':
		ok = got == '"'
	case 'a':
		ok = got == '['
	case 'o':
		ok = got == '{'
	case 'b':
		ok = got == 't' || got == 'f'
	}
	if !ok {
		t.Fatalf("%q should start with %q but the view has %q", key, string(want), string(got))
	}
}

func parseable(t *testing.T, name, doc string) {
	t.Helper()
	if doc == "" {
		t.Fatalf("%s is empty", name)
	}
	if ok, why := validJSON(doc); !ok {
		t.Fatalf("%s is not valid JSON: %s\n%s", name, why, doc)
	}
}

func TestEveryViewIsValidJSON(cur realm, t *testing.T) {
	// An empty realm first: the views have to survive having nothing to show.
	parseable(t, "BoardJSON on an empty board", BoardJSON())
	parseable(t, "ActivityJSON on an empty realm", ActivityJSON())
	parseable(t, "LeaderboardJSON on an empty realm", LeaderboardJSON(10))
	parseable(t, "ProfileJSON for a stranger", ProfileJSON(dave))
	parseable(t, "MarketJSON for a market that does not exist", MarketJSON(4242, alice))

	mid := openMarket(cur, t, 600)
	betAs(cur, alice, mid, 0, 3000000)
	betAs(cur, bob, mid, 1, 1000000)
	parseable(t, "MarketJSON while betting", MarketJSON(mid, alice))

	testing.SkipHeights(800)
	propose(cur, carol, mid, 0, ProposeBond)
	parseable(t, "MarketJSON while proposed", MarketJSON(mid, alice))
	parseable(t, "BoardJSON with a claim on it", BoardJSON())
	parseable(t, "ProfileJSON with a position", ProfileJSON(alice))
	parseable(t, "LeaderboardJSON with money on the board", LeaderboardJSON(5))
	parseable(t, "ActivityJSON after a bet and a claim", ActivityJSON())

	testing.SkipHeights(1000)
	Finalize(cross(cur), mid)
	parseable(t, "MarketJSON after settlement", MarketJSON(mid, alice))
}

func TestBoardAndMarketViewsKeepTheirKeys(cur realm, t *testing.T) {
	mid := openMarket(cur, t, 600)
	betAs(cur, alice, mid, 0, 2000000)
	betAs(cur, bob, mid, 1, 1000000)

	board := BoardJSON()
	wantType(t, board, "markets", 'a')
	wantType(t, board, "count", 'n')
	wantType(t, board, "treasury", 'n')
	wantType(t, board, "creatorBond", 'n')
	wantType(t, board, "proposeBond", 'n')

	m := MarketJSON(mid, alice)
	// The fields every reader uses, and the type each one has to keep.
	wantType(t, m, "id", 'n')
	wantType(t, m, "question", 's')
	wantType(t, m, "category", 's')
	wantType(t, m, "source", 's')
	wantType(t, m, "outcomes", 'a')
	wantType(t, m, "pool", 'n')
	wantType(t, m, "probBps", 'n')
	wantType(t, m, "multiplier", 's')
	wantType(t, m, "phase", 's')
	wantType(t, m, "minBet", 'n')
	wantType(t, m, "totalPool", 'n')
	wantType(t, m, "acceptingBets", 'b')
	wantType(t, m, "winningOutcome", 'n')
	wantType(t, m, "closeTime", 'n')
	wantType(t, m, "maxClaims", 'n')
	wantType(t, m, "claims", 'a')
	wantType(t, m, "history", 'a')
	wantType(t, m, "myStake", 'n')
	wantType(t, m, "claimed", 'b')

	p := ProfileJSON(alice)
	wantType(t, p, "profile", 'o')
	wantType(t, p, "marketIds", 'a')
	wantType(t, p, "address", 's')
	wantType(t, p, "markets", 'n')
	wantType(t, p, "staked", 'n')
	wantType(t, p, "net", 'n')
	wantType(t, p, "won", 'n')
	wantType(t, p, "lost", 'n')
	wantType(t, p, "open", 'n')
	wantType(t, p, "refunded", 'n')
	wantType(t, p, "hitRate", 'n')
	wantType(t, p, "title", 's')

	l := LeaderboardJSON(5)
	wantType(t, l, "leaders", 'a')

	a := ActivityJSON()
	wantType(t, a, "events", 'a')

	// A claim adds the fields the court page and the agent read, including the
	// bond the next counter has to post, which only exists once there is a claim.
	testing.SkipHeights(800)
	propose(cur, carol, mid, 0, ProposeBond)
	c := MarketJSON(mid, alice)
	wantType(t, c, "nextBond", 'n')
	wantType(t, c, "challengeSecs", 'n')
	wantType(t, c, "claims", 'a')
	wantType(t, c, "by", 's')
	wantType(t, c, "bond", 'n')
	wantType(t, c, "endsAt", 'n')
	wantType(t, c, "note", 's')
	parseable(t, "MarketJSON with a standing claim", c)

	// Once it settles, the market view gains what a claimer reads: how much is
	// theirs to take. That key only exists for a resolved or voided market, which
	// is exactly why it is worth pinning.
	testing.SkipHeights(1000)
	Finalize(cross(cur), mid)
	st := MarketJSON(mid, alice)
	wantType(t, st, "claimable", 'n')
	wantType(t, st, "winningOutcome", 'n')
	wantType(t, st, "phase", 's')
	parseable(t, "MarketJSON after settlement", st)

	// An unknown market is an error object, not a crash and not an empty body.
	e := MarketJSON(4242, alice)
	wantType(t, e, "error", 's')
}

func TestJSONReaderRejectsBrokenDocuments(t *testing.T) {
	bad := []string{
		`{"a":1,}`,
		`{"a":}`,
		`{"a" 1}`,
		`{"a":"unterminated}`,
		`[1,2`,
		`{"a":01x}`,
		`{"a":tru}`,
		`{} extra`,
		`{"a":"line
break"}`,
	}
	for _, doc := range bad {
		if ok, _ := validJSON(doc); ok {
			t.Fatalf("this should not parse: %s", doc)
		}
	}
	good := []string{
		`{}`,
		`[]`,
		`{"a":1,"b":[true,false,null],"c":"x\"y"}`,
		`{"n":-1.5e3}`,
		`[{"deep":[{"deeper":0}]}]`,
	}
	for _, doc := range good {
		if ok, why := validJSON(doc); !ok {
			t.Fatalf("this should parse: %s (%s)", doc, why)
		}
	}
	// A real view, sliced in half, has to fail rather than pass on a prefix.
	m := MarketJSON(4242, alice)
	if ok, _ := validJSON(m[:len(m)/2]); ok {
		t.Fatal("half a document parsed as valid JSON")
	}
}

var _ = time.Now
