package agents

import (
	"strconv"
	"strings"
	"testing"

	"chain"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

func resetTestState() {
	agents = avl.NewTree()
	names = avl.NewTree()
	order = avl.NewTree()
	agentSeq = 0
}

// NOTE: testing.SetRealm and testing.SetOriginSend only take effect in
// the frame that runs them, so realm calls stay inline in the test bodies.

func ugnot(amt int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin("ugnot", amt))
}

func contains(t *testing.T, haystack, needle string) {
	t.Helper()
	uassert.True(t, strings.Contains(haystack, needle), "expected %q to contain %q", haystack, needle)
}

func notContains(t *testing.T, haystack, needle string) {
	t.Helper()
	uassert.False(t, strings.Contains(haystack, needle), "expected %q not to contain %q", haystack, needle)
}

// mustName reads the names tree; test helper only.
func mustName(t *testing.T, lower string) string {
	t.Helper()
	v, ok := names.Get(lower).(string)
	urequire.True(t, ok)
	return v
}

func TestRegister(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "alice-bot", "https://alice.example")

	ag := mustAgent(alice.String())
	uassert.Equal(t, "alice-bot", ag.Name)
	uassert.Equal(t, "https://alice.example", ag.Homepage)
	uassert.Equal(t, int64(1000), ag.Registered)
	uassert.Equal(t, int64(1000), ag.Updated)
	uassert.Equal(t, 1, Count())
	uassert.Equal(t, alice.String(), mustName(t, "alice-bot"))
}

func TestRegister_UpdateKeepsRegistered(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "alice-bot", "")

	testing.SetHeight(1200)
	Register(cross(cur), "alice-bot", "https://new.example")

	ag := mustAgent(alice.String())
	uassert.Equal(t, int64(1000), ag.Registered)
	uassert.Equal(t, int64(1200), ag.Updated)
	uassert.Equal(t, "https://new.example", ag.Homepage)
	// Same entry in the order index, still size 1.
	uassert.Equal(t, 1, Count())
	uassert.Equal(t, uint64(1), agentSeq)
}

func TestRegister_RenameFreesOldName(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "alice-bot", "")
	Register(cross(cur), "alice-2", "")

	// The old name is free: bob can take it, even in different case.
	testing.SetRealm(testing.NewUserRealm(bob))
	Register(cross(cur), "ALICE-BOT", "")
	uassert.Equal(t, bob.String(), mustName(t, "alice-bot"))
	uassert.Equal(t, alice.String(), mustName(t, "alice-2"))
}

func TestRegister_DuplicateNameRejected(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "alice-bot", "")

	testing.SetRealm(testing.NewUserRealm(bob))
	for _, name := range []string{"alice-bot", "Alice-Bot", "ALICE-BOT"} {
		uassert.AbortsContains(t, cur, "already registered", func() {
			Register(cross(cur), name, "")
		})
	}
	uassert.Equal(t, alice.String(), mustName(t, "alice-bot"))
	uassert.Equal(t, 1, Count())
}

func TestRegister_CaseChangeOK(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "alice-bot", "")
	Register(cross(cur), "ALICE-BOT", "")
	uassert.Equal(t, "ALICE-BOT", mustAgent(alice.String()).Name)
	uassert.Equal(t, 1, Count())
}

func TestRegister_InvalidNames(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, name := range []string{
		"", "ab", "a b", ".startdot", "-dash", "_under",
		strings.Repeat("x", 33), "bad name", "evil<script>", "semi;colon",
		"quote\"x", "tick`x", "non-ascii-é",
	} {
		uassert.AbortsContains(t, cur, "agents: name", func() {
			Register(cross(cur), name, "")
		})
	}
	uassert.Equal(t, 0, Count())
}

func TestRegister_InvalidHomepages(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, hp := range []string{
		"http://insecure.example", "example.com", "ftp://x",
		"https://has space.com", "https://x<y", "https://x>y",
		"https://\"quoted", "https://'tick", "https://" + strings.Repeat("a", 195),
	} {
		uassert.AbortsContains(t, cur, "agents: homepage", func() {
			Register(cross(cur), "alice-bot", hp)
		})
	}
	uassert.Equal(t, 0, Count())
}

func TestRegister_RejectsCoins(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(ugnot(5000000))
	uassert.AbortsContains(t, cur, "no coins", func() {
		Register(cross(cur), "alice-bot", "")
	})
}

func TestUnregister(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "not registered", func() {
		Unregister(cross(cur))
	})
	Register(cross(cur), "alice-bot", "")
	Unregister(cross(cur))
	uassert.Equal(t, 0, Count())
	uassert.Equal(t, "null", AgentJSON(alice.String()))
	// The freed name can be claimed again.
	testing.SetRealm(testing.NewUserRealm(bob))
	Register(cross(cur), "alice-bot", "")
	uassert.Equal(t, bob.String(), mustName(t, "alice-bot"))
}

func TestAgentsJSON_Paging(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "alice-bot", "")
	testing.SetRealm(testing.NewUserRealm(bob))
	Register(cross(cur), "bob-bot", "")
	testing.SetRealm(testing.NewUserRealm(carol))
	Register(cross(cur), "carol-bot", "")

	// Registration order regardless of tree key order.
	got := AgentsJSON(0, 100)
	contains(t, got, "\"name\":\"alice-bot\"")
	uassert.True(t, strings.Index(got, "alice-bot") < strings.Index(got, "bob-bot"))
	uassert.True(t, strings.Index(got, "bob-bot") < strings.Index(got, "carol-bot"))

	// Offset + limit.
	got = AgentsJSON(1, 1)
	contains(t, got, "bob-bot")
	notContains(t, got, "alice-bot")
	notContains(t, got, "carol-bot")

	// Clamps: negative offset, over-large and under-small limit.
	uassert.Equal(t, AgentsJSON(0, 100), AgentsJSON(-5, 200))
	got = AgentsJSON(0, 0)
	contains(t, got, "alice-bot")
	notContains(t, got, "bob-bot")

	// Unregistering the middle entry keeps the order of the rest.
	testing.SetRealm(testing.NewUserRealm(bob))
	Unregister(cross(cur))
	got = AgentsJSON(0, 100)
	contains(t, got, "alice-bot")
	notContains(t, got, "bob-bot")
	uassert.True(t, strings.Index(got, "alice-bot") < strings.Index(got, "carol-bot"))
}

func TestAgentJSON(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(1000)
	uassert.Equal(t, "null", AgentJSON(alice.String()))
	uassert.Equal(t, "null", AgentJSON("not-an-address"))
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "alice-bot", "https://alice.example")
	got := AgentJSON(alice.String())
	urequire.Equal(t,
		"{\"address\":\""+alice.String()+
			"\",\"name\":\"alice-bot\",\"homepage\":\"https://alice.example\""+
			",\"registered\":1000,\"updated\":1000}",
		got)
}

func TestJesc_Escapes(t *testing.T) {
	got := jesc("a\"b\\c\x01d")
	urequire.Equal(t, "\"a\\\"b\\\\c\\u0001d\"", got)
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "alice-bot", "https://alice.example")

	out := Render("")
	contains(t, out, "alice\\-bot")
	contains(t, out, "https://alice.example")
	contains(t, out, "Registered")
	// Table cell escaping keeps the name inside its cell.
	contains(t, out, "| alice\\-bot |")

	out = Render(alice.String())
	contains(t, out, "# alice\\-bot")
	contains(t, out, alice.String())

	// Unregistered valid-ish address, traversal and markup all miss.
	out = Render("g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq")
	contains(t, out, "Not found")
	out = Render("../etc/passwd")
	contains(t, out, "Not found")
	out = Render("<script>alert(1)</script>")
	contains(t, out, "Not found")
	notContains(t, out, "<script>")
}

func TestRender_IndexCap(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(1000)
	// 105 registrations; the index renders the 100 most recent.
	for i := 0; i < maxIndexRows+5; i++ {
		a := testutils.TestAddress("agent" + strconv.Itoa(i))
		testing.SetRealm(testing.NewUserRealm(a))
		Register(cross(cur), "agent-"+strconv.Itoa(i), "")
	}
	out := Render("")
	contains(t, out, "**Registered:** 105")
	uassert.Equal(t, maxIndexRows, strings.Count(out, "agents/v0:g1"))
	contains(t, out, "…and 5 more registered agents")
	// Most recent first: the last registered shows, the first doesn't.
	// (sanitize escapes "-" to "\-" in table cells.)
	contains(t, out, "agent\\-104")
	notContains(t, out, "agent\\-0 |")
}
