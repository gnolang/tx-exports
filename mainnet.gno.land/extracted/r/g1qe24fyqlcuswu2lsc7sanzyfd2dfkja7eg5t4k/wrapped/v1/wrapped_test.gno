package wrapped

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/card/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// The same vectors as batch/claim_test.go: if the Go tree and crypto/merkle disagree, signing fails here.
const vecRoot = "038b0b347087265571035b2808730be0563e1e1ff92de56d0d67a6b1bb06918e"

const vecShares = "century=190,day-one-explorer=130,realm-hopper=445,streak=1600"

type signer struct {
	addr         address
	persona      string
	achievements string
	numbers      string
	index        int
	proof        string
}

var vec = []signer{
	{"g1v3shve2lta047h6lta047h6lta047h6lel7d9l", "day-one-explorer", "citizen,early", "1284,34,22,6", 0, "7fd8328f0e380e911293867c238c1720a90e1c5a8561451d900d8a8844448c07ea8c4c45f718f7ee04a9467ed47dbadb220826bb2cb04fad58cbc622b23f99f6713e7f87e8a35e62332c6a57ec126c51a6759d690d654a1be88530c9b4e61e49"},
	{"g1v4mx2h6lta047h6lta047h6lta047h6lslgc76", "first-steps", "", "3,1,80,0", 1, "b7e8c7dc1cdfb7c1b677c8bae461da9613c59d7d9992329d3a0488003dcda101ea8c4c45f718f7ee04a9467ed47dbadb220826bb2cb04fad58cbc622b23f99f6713e7f87e8a35e62332c6a57ec126c51a6759d690d654a1be88530c9b4e61e49"},
	{"g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh", "realm-hopper", "century,flawless,streak", "77,12,9,100", 2, "55baf9b40cee0596bca4e973e350e1447fd5ee10c951bce74f8b9effd081f4d5e6a42f4e7fd303135562b90a0519cc3f83a8ab44d585587ccf519e1c0f9f786b713e7f87e8a35e62332c6a57ec126c51a6759d690d654a1be88530c9b4e61e49"},
	{"g1vdshymmvta047h6lta047h6lta047h6l2asz94", "defi-pilot", "token-gardener", "526,20,15,1", 3, "d65771b618928856f82f9ce4b6cd59d815153db08565e97d5aaa23ed31af5313e6a42f4e7fd303135562b90a0519cc3f83a8ab44d585587ccf519e1c0f9f786b713e7f87e8a35e62332c6a57ec126c51a6759d690d654a1be88530c9b4e61e49"},
	{"g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu", "builder", "pioneer", "41,9,30,12", 4, "874cc1e562d45b0a09df112e7969a736b5029d456d9fd8f3bb1071322617d25a"},
}

// gno test runs init with no deployer, so the tests pick the admin.
func init() {
	admin = testutils.TestAddress("admin")
}

func setRoot(cur realm, id string, final bool) {
	testing.SetRealm(testing.NewUserRealm(admin))
	SetRoot(cross(cur), id, vecRoot, "2026-12-10", 2178968, vecShares, final)
}

func sign(cur realm, s signer, message string) {
	testing.SetRealm(testing.NewUserRealm(s.addr))
	Sign(cross(cur), "s1", s.persona, s.achievements, s.numbers, s.index, len(vec), s.proof, message)
}

func TestSignEveryVector(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	for _, s := range vec {
		sign(cur, s, "hello")
		uassert.Equal(t, s.persona, PersonaOf("s1", s.addr))
	}
	uassert.True(t, HasAchievement("s1", vec[2].addr, "streak"))
	uassert.False(t, HasAchievement("s1", vec[2].addr, "pioneer"))
	uassert.False(t, HasAchievement("s1", vec[1].addr, ""))
	uassert.Equal(t, 1, Signers("s1", "realm-hopper"))
	uassert.Equal(t, "", PersonaOf("s2", vec[0].addr))

	page := Render("s1")
	uassert.True(t, strings.Contains(page, "![Realm Hopper card]"))
	uassert.True(t, strings.Contains(page, "> hello"))
	uassert.True(t, strings.Contains(Render(""), "signers: 5"))
}

func TestSignRejectsAnotherAddressesProof(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	alice := vec[2]
	testing.SetRealm(testing.NewUserRealm(vec[4].addr)) // bob, with alice's leaf and proof
	uassert.AbortsContains(t, cur, "proof does not match", func() {
		Sign(cross(cur), "s1", alice.persona, alice.achievements, alice.numbers, alice.index, len(vec), alice.proof, "")
	})
}

func TestSignRejectsAnotherPersona(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	alice := vec[2]
	testing.SetRealm(testing.NewUserRealm(alice.addr))
	uassert.AbortsContains(t, cur, "proof does not match", func() {
		Sign(cross(cur), "s1", "builder", alice.achievements, alice.numbers, alice.index, len(vec), alice.proof, "")
	})
	uassert.AbortsContains(t, cur, "proof does not match", func() {
		Sign(cross(cur), "s1", alice.persona, "century,flawless,pioneer,streak", alice.numbers, alice.index, len(vec), alice.proof, "")
	})
}

func TestSignChecks(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	s := vec[0]
	testing.SetRealm(testing.NewUserRealm(s.addr))
	uassert.AbortsContains(t, cur, "unknown season", func() {
		Sign(cross(cur), "s9", s.persona, s.achievements, s.numbers, s.index, len(vec), s.proof, "")
	})
	uassert.AbortsContains(t, cur, "longer than 140", func() {
		Sign(cross(cur), "s1", s.persona, s.achievements, s.numbers, s.index, len(vec), s.proof, strings.Repeat("가", 141))
	})
	uassert.AbortsContains(t, cur, "proof must be hex", func() {
		Sign(cross(cur), "s1", s.persona, s.achievements, s.numbers, s.index, len(vec), "zz", "")
	})
}

func TestSignAgainReplacesMessage(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	sign(cur, vec[3], "first")
	sign(cur, vec[3], "second")
	uassert.Equal(t, "second", getEntry("s1", vec[3].addr).message)
	uassert.Equal(t, 1, Signers("s1", "defi-pilot"))
}

func TestHide(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	sign(cur, vec[1], "something rude")
	testing.SetRealm(testing.NewUserRealm(vec[1].addr))
	uassert.AbortsContains(t, cur, "admin only", func() { Hide(cross(cur), "s1", vec[1].addr, true) })

	testing.SetRealm(testing.NewUserRealm(admin))
	Hide(cross(cur), "s1", vec[1].addr, true)
	uassert.False(t, strings.Contains(Render("s1"), "something rude"))
	uassert.False(t, strings.Contains(Render("s1/"+vec[1].addr.String()), "something rude"))
	uassert.Equal(t, "first-steps", PersonaOf("s1", vec[1].addr))
}

func TestSetRootAdminOnlyAndFinal(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(vec[0].addr))
	uassert.AbortsContains(t, cur, "admin only", func() { SetRoot(cross(cur), "s0", vecRoot, "2026-12-10", 2178968, vecShares, false) })

	setRoot(cur, "s0", true)
	uassert.AbortsContains(t, cur, "is final", func() { SetRoot(cross(cur), "s0", vecRoot, "2026-12-31", 2178968, vecShares, true) })
	uassert.AbortsContains(t, cur, "season id", func() { SetRoot(cross(cur), "S/1", vecRoot, "", 1, vecShares, false) })
	uassert.AbortsContains(t, cur, "32 bytes", func() { SetRoot(cross(cur), "s3", "abcd", "", 1, vecShares, false) })
}

func TestSignDemo(cur realm, t *testing.T) {
	visitor := testutils.TestAddress("visitor")
	testing.SetRealm(testing.NewUserRealm(visitor))
	SignDemo(cross(cur), "just looking")
	uassert.Equal(t, "visitor", PersonaOf("demo", visitor))
	uassert.Equal(t, "", PersonaOf("s1", visitor))
	uassert.True(t, strings.Contains(Render("demo"), "just looking"))
	uassert.True(t, strings.Contains(Render("demo"), "open to every address"))

	uassert.AbortsContains(t, cur, "SignDemo", func() {
		Sign(cross(cur), "demo", "builder", "", "", 0, 1, "", "")
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.AbortsContains(t, cur, "takes no root", func() { SetRoot(cross(cur), "demo", vecRoot, "", 1, vecShares, false) })
}

func TestRenderEscapesMessages(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	sign(cur, vec[4], "| x | [link](https://evil) <script>")
	page := Render("s1")
	uassert.False(t, strings.Contains(page, "<script>"))
	uassert.False(t, strings.Contains(page, "[link]("))
}

func TestRefusesCoins(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	s := vec[2]
	testing.SetRealm(testing.NewUserRealm(s.addr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	defer testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "takes no coins", func() { SignDemo(cross(cur), "hi") })
	uassert.AbortsContains(t, cur, "takes no coins", func() {
		Sign(cross(cur), "s1", s.persona, s.achievements, s.numbers, s.index, len(vec), s.proof, "")
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.AbortsContains(t, cur, "takes no coins", func() { SetRoot(cross(cur), "s5", vecRoot, "", 1, vecShares, false) })
	uassert.AbortsContains(t, cur, "takes no coins", func() { SetAdmin(cross(cur), s.addr) })
}

func TestCountsFollowPersonaChanges(cur realm, t *testing.T) {
	visitor := testutils.TestAddress("counted")
	before := Signers("demo", "")
	testing.SetRealm(testing.NewUserRealm(visitor))
	SignDemo(cross(cur), "one")
	SignDemo(cross(cur), "two")
	uassert.Equal(t, before+1, Signers("demo", ""))
	uassert.Equal(t, Signers("demo", ""), Signers("demo", "visitor"))
	uassert.Equal(t, 0, Signers("demo", "builder"))
	uassert.Equal(t, 0, Signers("nope", ""))
}

func TestPages(cur realm, t *testing.T) {
	for i := 0; i < 2*pageSize+3; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("p" + strconv.Itoa(i))))
		SignDemo(cross(cur), "")
	}
	total := Signers("demo", "")
	newest := testutils.TestAddress("p" + strconv.Itoa(2*pageSize+2)).String()
	uassert.True(t, strings.Contains(Render(""), newest), "the front page shows the newest signature")
	uassert.True(t, strings.Contains(strings.Split(Render("demo"), "<gno-columns-sep />")[0], newest), "newest first")

	// follow the links to the end: every signature once
	seen, path := map[string]bool{}, "demo"
	for path != "" {
		page := Render(path)
		uassert.True(t, strings.Count(page, "![Visitor card]") <= pageSize)
		uassert.Equal(t, path != "demo", strings.Contains(page, "← newest"))
		for _, part := range strings.Split(page, "]("+self+":demo/")[1:] {
			addr := part[:strings.Index(part, ")")]
			uassert.False(t, seen[addr], addr)
			seen[addr] = true
		}
		_, next, _ := strings.Cut(page, "[older →]("+self+":")
		path, _, _ = strings.Cut(next, ")")
	}
	uassert.Equal(t, total, len(seen))
	uassert.Equal(t, "# Not found\n", Render("demo?after="+testutils.TestAddress("nobody").String()))
	uassert.Equal(t, Render("demo"), Render("demo?after=x"))
}

// Taking signatures back from the middle and both ends keeps the album whole.
func TestUnsign(cur realm, t *testing.T) {
	s := getSeason("demo")
	album := func() string {
		out, prev := "", address("")
		for e := s.entry(s.newest); e != nil; e = s.entry(e.prev) {
			uassert.Equal(t, prev, e.next)
			prev, out = e.addr, out+e.message
		}
		return out
	}
	// an album of its own
	before := s
	defer func() { seasons.Set("demo", before) }()
	s = newSeason()
	s.open = true
	seasons.Set("demo", s)

	who := map[string]address{}
	for _, name := range []string{"a", "b", "c", "d"} {
		who[name] = testutils.TestAddress("unsign " + name)
		testing.SetRealm(testing.NewUserRealm(who[name]))
		SignDemo(cross(cur), name)
	}
	uassert.Equal(t, "dcba", album())
	for _, step := range [][2]string{{"b", "dca"}, {"d", "ca"}, {"a", "c"}, {"c", ""}} {
		testing.SetRealm(testing.NewUserRealm(who[step[0]]))
		Unsign(cross(cur), "demo")
		uassert.Equal(t, step[1], album())
		uassert.Equal(t, len(step[1]), Signers("demo", "visitor"))
		uassert.Equal(t, "", PersonaOf("demo", who[step[0]]))
	}
	uassert.Equal(t, "", CardOf("demo", who["a"], 230))
	uassert.True(t, strings.Contains(Render("demo"), "No signatures yet"))

	testing.SetRealm(testing.NewUserRealm(who["a"]))
	SignDemo(cross(cur), "a")
	uassert.Equal(t, "a", album())
}

func TestUnsignIsTheSignersOwn(cur realm, t *testing.T) {
	who := testutils.TestAddress("keeper")
	testing.SetRealm(testing.NewUserRealm(who))
	SignDemo(cross(cur), "mine")
	for _, other := range []address{testutils.TestAddress("grabber"), admin} {
		testing.SetRealm(testing.NewUserRealm(other))
		uassert.AbortsContains(t, cur, "no signature to take back", func() { Unsign(cross(cur), "demo") })
	}
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/bot"))
	uassert.AbortsContains(t, cur, "from a wallet", func() { Unsign(cross(cur), "demo") })
	testing.SetRealm(testing.NewUserRealm(who))
	uassert.AbortsContains(t, cur, "no signature", func() { Unsign(cross(cur), "s1") })
	uassert.AbortsContains(t, cur, "no signature", func() { Unsign(cross(cur), "s99") })
	uassert.Equal(t, "visitor", PersonaOf("demo", who))
}

func TestOnlyWalletsSign(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	s := vec[0]
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/bot"))
	uassert.AbortsContains(t, cur, "from a wallet", func() { SignDemo(cross(cur), "beep") })
	uassert.AbortsContains(t, cur, "from a wallet", func() {
		Sign(cross(cur), "s1", s.persona, s.achievements, s.numbers, s.index, len(vec), s.proof, "")
	})
}

func TestHiddenStaysHidden(cur realm, t *testing.T) {
	who := testutils.TestAddress("rude")
	testing.SetRealm(testing.NewUserRealm(who))
	SignDemo(cross(cur), "something rude")
	testing.SetRealm(testing.NewUserRealm(admin))
	Hide(cross(cur), "demo", who, true)
	uassert.False(t, strings.Contains(Render("demo"), "rude"))

	testing.SetRealm(testing.NewUserRealm(who))
	SignDemo(cross(cur), "ruder still")
	uassert.False(t, strings.Contains(Render("demo"), "ruder"), "signing again doesn't bring it back")
	Unsign(cross(cur), "demo")
	SignDemo(cross(cur), "ruder still")
	uassert.False(t, strings.Contains(Render("demo"), "ruder"), "nor does starting over")

	testing.SetRealm(testing.NewUserRealm(admin))
	Hide(cross(cur), "demo", who, false)
	uassert.True(t, strings.Contains(Render("demo"), "ruder"))
}

func TestRoot(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	root, block := Root("s1")
	uassert.Equal(t, vecRoot, root)
	uassert.Equal(t, 2178968, block)
	root, block = Root("s99")
	uassert.Equal(t, "", root)
	uassert.Equal(t, 0, block)
	sign(cur, vec[0], "")
	uassert.True(t, strings.Contains(Render("s1"), vecRoot))
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.AbortsContains(t, cur, "mainnet block", func() {
		SetRoot(cross(cur), "s1", vecRoot, "2026-12-10", 0, vecShares, false)
	})
}

func TestSigningAgainKeepsItsPlace(cur realm, t *testing.T) {
	first, second := testutils.TestAddress("early bird"), testutils.TestAddress("late bird")
	before := Signers("demo", "")
	for _, who := range []address{first, second, first} {
		testing.SetRealm(testing.NewUserRealm(who))
		SignDemo(cross(cur), "line of "+who.String())
	}
	page := Render("demo")
	uassert.True(t, strings.Index(page, second.String()) < strings.Index(page, first.String()))
	uassert.Equal(t, before+2, Signers("demo", ""))
	n := 0
	s := getSeason("demo")
	for e := s.entry(s.newest); e != nil; e = s.entry(e.prev) {
		n++
	}
	uassert.Equal(t, before+2, n)
}

func TestSignRejectsOtherNumbers(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	s := vec[0]
	testing.SetRealm(testing.NewUserRealm(s.addr))
	uassert.AbortsContains(t, cur, "does not match", func() {
		Sign(cross(cur), "s1", s.persona, s.achievements, "9999,34,22,1", s.index, len(vec), s.proof, "")
	})
	// the same bytes split between the arguments some other way
	uassert.AbortsContains(t, cur, "does not match", func() {
		Sign(cross(cur), "s1", s.persona+"|"+s.achievements, s.numbers, "", s.index, len(vec), s.proof, "")
	})
}

func TestCard(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	sign(cur, vec[0], "hello")
	c := getSeason("s1").card("s1", getEntry("s1", vec[0].addr))
	uassert.Equal(t, "day-one-explorer", c.Persona)
	uassert.Equal(t, "epic", string(c.Rarity)) // 1.3% of the season
	uassert.Equal(t, 1284, c.Txs)
	uassert.Equal(t, 34, c.Days)
	uassert.Equal(t, 22, c.Arrived)
	uassert.Equal(t, 6, c.Top)
	uassert.Equal(t, 2, len(c.Earned))
	uassert.Equal(t, "2026-12-10", c.AsOf)

	uassert.True(t, strings.HasPrefix(CardOf("s1", vec[0].addr, 230), "![Day-One Explorer card](data:image/svg+xml;charset=utf-8,"))
	uassert.Equal(t, "", CardOf("s1", testutils.TestAddress("nobody"), 230))
	uassert.Equal(t, "", CardOf("s99", vec[0].addr, 230))
	uassert.True(t, strings.Contains(Render("s1/"+vec[0].addr.String()), CardOf("s1", vec[0].addr, cardWidth)))
}

func TestShares(cur realm, t *testing.T) {
	got := parseShares("realm-hopper=445,century=0")
	uassert.Equal(t, 2, len(got))
	uassert.Equal(t, 445, got["realm-hopper"])
	uassert.Equal(t, 0, len(parseShares("")))
	for _, bad := range []string{"x", "x=", "x=-1", "x=10001", "X=1", "=1", "a=1,,b=2", strings.Repeat("a=1,", maxShares) + "a=1"} {
		uassert.PanicsContains(t, cur, "shares", func() { parseShares(bad) })
	}
}

func TestSignAgainMovesPersona(cur realm, t *testing.T) {
	// the same address signing again with another persona (under a later root) leaves the old list
	setRoot(cur, "s1", false)
	s := vec[0]
	sign(cur, s, "")
	was, builders, all := Signers("s1", s.persona), Signers("s1", "builder"), Signers("s1", "")
	getSeason("s1").record("s1", s.addr, &entry{persona: "builder"})
	uassert.Equal(t, was-1, Signers("s1", s.persona))
	uassert.Equal(t, builders+1, Signers("s1", "builder"))
	uassert.Equal(t, all, Signers("s1", ""))
	if was == 1 {
		uassert.False(t, strings.Contains(Render("s1"), "| "+card.Title(s.persona)+" |"))
	}
}
