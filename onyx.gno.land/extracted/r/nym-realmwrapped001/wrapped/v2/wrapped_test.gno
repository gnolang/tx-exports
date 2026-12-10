package wrapped

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// The same vectors as batch/claim_test.go: if the Go tree and crypto/merkle disagree, signing fails here.
const vecRoot = "87865ae975d4e37168c100e7605e67772ccabc3385e835b0c483a9e8b1bcbbf6"

type signer struct {
	addr         address
	persona      string
	achievements string
	index        int
	proof        string
}

var vec = []signer{
	{"g1v3shve2lta047h6lta047h6lta047h6lel7d9l", "day-one-explorer", "citizen,early", 0, "e42cb7937a990cb67d7103c3fa1bd04babfc2df2cf0a48376a66754628ac5affbbc5d4aa6c4a857a13f2aba7a229da5595f327e1c297ec678ce97776ab58ec1837881e605d459714b38b00e5fd1a9fed1b22fbbd38933a7979b92844681e9d56"},
	{"g1v4mx2h6lta047h6lta047h6lta047h6lslgc76", "first-steps", "", 1, "4ce9c661beefbe1e9777b78154fbf6cf0b683eb32684de737a596ff91d5d9bccbbc5d4aa6c4a857a13f2aba7a229da5595f327e1c297ec678ce97776ab58ec1837881e605d459714b38b00e5fd1a9fed1b22fbbd38933a7979b92844681e9d56"},
	{"g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh", "realm-hopper", "century,flawless,streak", 2, "5437eb4ccc88963d40a042526c9ed7b85140303fa79e52338f5052d6661b6ae35fb5840b00a7112624fc3cf5cc23378dd73feb427565b12aaa39299c2c140b9b37881e605d459714b38b00e5fd1a9fed1b22fbbd38933a7979b92844681e9d56"},
	{"g1vdshymmvta047h6lta047h6lta047h6l2asz94", "defi-pilot", "token-gardener", 3, "67111d921ce87c56874f5fa93987bc19cb5c728974c6ed280a930029f314d4f85fb5840b00a7112624fc3cf5cc23378dd73feb427565b12aaa39299c2c140b9b37881e605d459714b38b00e5fd1a9fed1b22fbbd38933a7979b92844681e9d56"},
	{"g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu", "builder", "pioneer", 4, "490c56a8e2b5a14d7e404304454f2b76a481552531f0af6545810c733fae1981"},
}

// gno test runs init with no deployer, so the tests pick the admin.
func init() {
	admin = testutils.TestAddress("admin")
}

func setRoot(cur realm, id string, final bool) {
	testing.SetRealm(testing.NewUserRealm(admin))
	SetRoot(cross(cur), id, vecRoot, "2026-12-10", final)
}

func sign(cur realm, s signer, message string) {
	testing.SetRealm(testing.NewUserRealm(s.addr))
	Sign(cross(cur), "s1", s.persona, s.achievements, s.index, len(vec), s.proof, message)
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

	page := Render("s1/realm-hopper")
	uassert.True(t, strings.Contains(page, "| century, flawless, streak | hello |"), page)
	uassert.True(t, strings.Contains(Render(""), "signers: 5"), Render(""))
}

func TestSignRejectsAnotherAddressesProof(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	alice := vec[2]
	testing.SetRealm(testing.NewUserRealm(vec[4].addr)) // bob, with alice's leaf and proof
	uassert.AbortsContains(t, cur, "proof does not match", func() {
		Sign(cross(cur), "s1", alice.persona, alice.achievements, alice.index, len(vec), alice.proof, "")
	})
}

func TestSignRejectsAnotherPersona(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	alice := vec[2]
	testing.SetRealm(testing.NewUserRealm(alice.addr))
	uassert.AbortsContains(t, cur, "proof does not match", func() {
		Sign(cross(cur), "s1", "builder", alice.achievements, alice.index, len(vec), alice.proof, "")
	})
	uassert.AbortsContains(t, cur, "proof does not match", func() {
		Sign(cross(cur), "s1", alice.persona, "century,flawless,pioneer,streak", alice.index, len(vec), alice.proof, "")
	})
}

func TestSignChecks(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	s := vec[0]
	testing.SetRealm(testing.NewUserRealm(s.addr))
	uassert.AbortsContains(t, cur, "unknown season", func() {
		Sign(cross(cur), "s9", s.persona, s.achievements, s.index, len(vec), s.proof, "")
	})
	uassert.AbortsContains(t, cur, "longer than 140", func() {
		Sign(cross(cur), "s1", s.persona, s.achievements, s.index, len(vec), s.proof, strings.Repeat("가", 141))
	})
	uassert.AbortsContains(t, cur, "proof must be hex", func() {
		Sign(cross(cur), "s1", s.persona, s.achievements, s.index, len(vec), "zz", "")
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
	uassert.AbortsContains(t, cur, "admin only", func() { Hide(cross(cur), "s1", vec[1].addr) })

	testing.SetRealm(testing.NewUserRealm(admin))
	Hide(cross(cur), "s1", vec[1].addr)
	uassert.False(t, strings.Contains(Render("s1/first-steps"), "something rude"))
	uassert.False(t, strings.Contains(Render("s1/"+vec[1].addr.String()), "something rude"))
	uassert.Equal(t, "first-steps", PersonaOf("s1", vec[1].addr))
}

func TestSetRootAdminOnlyAndFinal(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(vec[0].addr))
	uassert.AbortsContains(t, cur, "admin only", func() { SetRoot(cross(cur), "s0", vecRoot, "2026-12-10", false) })

	setRoot(cur, "s0", true)
	uassert.AbortsContains(t, cur, "is final", func() { SetRoot(cross(cur), "s0", vecRoot, "2026-12-31", true) })
	uassert.AbortsContains(t, cur, "season id", func() { SetRoot(cross(cur), "S/1", vecRoot, "", false) })
	uassert.AbortsContains(t, cur, "32 bytes", func() { SetRoot(cross(cur), "s3", "abcd", "", false) })
}

func TestSignDemo(cur realm, t *testing.T) {
	visitor := testutils.TestAddress("visitor")
	testing.SetRealm(testing.NewUserRealm(visitor))
	SignDemo(cross(cur), "just looking")
	uassert.Equal(t, "visitor", PersonaOf("demo", visitor))
	uassert.Equal(t, "", PersonaOf("s1", visitor))
	uassert.True(t, strings.Contains(Render("demo/visitor"), "just looking"))
	uassert.True(t, strings.Contains(Render("demo"), "open to every address"))

	uassert.AbortsContains(t, cur, "SignDemo", func() {
		Sign(cross(cur), "demo", "builder", "", 0, 1, "", "")
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.AbortsContains(t, cur, "takes no root", func() { SetRoot(cross(cur), "demo", vecRoot, "", false) })
}

func TestRenderEscapesMessages(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	sign(cur, vec[4], "| x | [link](https://evil) <script>")
	page := Render("s1/builder")
	uassert.False(t, strings.Contains(page, "<script>"), page)
	uassert.False(t, strings.Contains(page, "| x |"), page)
}

func TestRefusesCoins(cur realm, t *testing.T) {
	setRoot(cur, "s1", false)
	s := vec[2]
	testing.SetRealm(testing.NewUserRealm(s.addr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	defer testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "takes no coins", func() { SignDemo(cross(cur), "hi") })
	uassert.AbortsContains(t, cur, "takes no coins", func() {
		Sign(cross(cur), "s1", s.persona, s.achievements, s.index, len(vec), s.proof, "")
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.AbortsContains(t, cur, "takes no coins", func() { SetRoot(cross(cur), "s5", vecRoot, "", false) })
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

func TestPersonaPages(cur realm, t *testing.T) {
	for i := 0; i < 2*pageSize+3; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("p" + strconv.Itoa(i))))
		SignDemo(cross(cur), "")
	}
	n := Signers("demo", "visitor")
	pages := (n + pageSize - 1) / pageSize
	first := Render("demo/visitor")
	uassert.Equal(t, pageSize, strings.Count(first, "| [g1"), first)
	uassert.True(t, strings.Contains(first, "next →"), first)
	uassert.False(t, strings.Contains(first, "← previous"), first)
	last := Render("demo/visitor?page=" + strconv.Itoa(pages))
	uassert.Equal(t, n-(pages-1)*pageSize, strings.Count(last, "| [g1"), last)
	uassert.True(t, strings.Contains(last, "← previous"), last)
	uassert.True(t, strings.Contains(Render("demo/visitor?page=99"), "No page 99"))
	uassert.Equal(t, first, Render("demo/visitor?page=x"))
}

func TestSignAgainMovesPersona(cur realm, t *testing.T) {
	// the same address signing again with another persona (under a later root) leaves the old list
	setRoot(cur, "s1", false)
	s := vec[0]
	sign(cur, s, "")
	was, builders, all := Signers("s1", s.persona), Signers("s1", "builder"), Signers("s1", "")
	getSeason("s1").record(s.addr, "builder", nil, "")
	uassert.Equal(t, was-1, Signers("s1", s.persona))
	uassert.Equal(t, builders+1, Signers("s1", "builder"))
	uassert.Equal(t, all, Signers("s1", ""))
	if was == 1 {
		uassert.False(t, strings.Contains(Render("s1"), s.persona+"]"))
	}
}
