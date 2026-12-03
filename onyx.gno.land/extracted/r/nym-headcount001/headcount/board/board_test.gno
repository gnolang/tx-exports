package board

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestCleanRealmPath(t *testing.T) {
	good := map[string]string{
		"r/alice/dice":          "gno.land/r/alice/dice",
		"gno.land/r/alice/dice": "gno.land/r/alice/dice",
		"r/nym-abc001/game/v2":  "gno.land/r/nym-abc001/game/v2",
	}
	for in, want := range good {
		got, ok := cleanRealmPath(in)
		uassert.True(t, ok, in)
		uassert.Equal(t, want, got)
	}
	bad := []string{
		"p/alice/lib", "alice", "r/alice/<script>", "r/alice/dice)", "r/alice/[x](y)",
		"r/Alice/dice", "r/alice/di ce", "r/alice/dice|x", "r/alice/`x`", "r/" + strings.Repeat("a", 300),
	}
	for _, in := range bad {
		_, ok := cleanRealmPath(in)
		uassert.False(t, ok, in)
	}
}

func TestParseQuery(t *testing.T) {
	q := parseQuery("users=50&people&calls=x&active=-3&page=007&big=9999999999999")
	uassert.Equal(t, int64(50), q.int("users", 0))
	_, people := q["people"]
	uassert.True(t, people)
	uassert.Equal(t, int64(0), q.int("calls", 0), "not a number")
	uassert.Equal(t, int64(0), q.int("active", 0), "negative")
	uassert.Equal(t, int64(7), q.int("page", 1))
	uassert.Equal(t, int64(1), q.int("big", 1), "too long")
	uassert.Equal(t, int64(4), q.int("missing", 4))
	uassert.Equal(t, 0, len(parseQuery("")))
}

func TestNum(t *testing.T) {
	cases := map[int64]string{0: "0", 7: "7", 999: "999", 1000: "1,000", 12345: "12,345", 1234567: "1,234,567", -1234: "-1,234"}
	for n, want := range cases {
		uassert.Equal(t, want, num(n))
	}
}

func TestPeopleWording(t *testing.T) {
	uassert.Equal(t, "1 person", people(1))
	uassert.Equal(t, "0 people", people(0))
	uassert.Equal(t, "1,200 people", people(1200))
	uassert.Equal(t, "has", hasHave(1))
	uassert.Equal(t, "have", hasHave(2))
}

func TestDisplayShortensAddressNamespaces(t *testing.T) {
	uassert.Equal(t, "r/g1unc2…7nlyu/well", display("gno.land/r/g1unc25ej2kxl7c26yqgvnxzwuwjctcjqll7nlyu/well"))
	uassert.Equal(t, "r/alice/dice", display("gno.land/r/alice/dice"))
}

func TestDates(t *testing.T) {
	uassert.Equal(t, "1 January 1970", date(0))
	uassert.Equal(t, "2 December 2026", date(20789))
	uassert.Equal(t, "2 Dec", dayMonth(20789))
}

// Pages for things that do not exist must not echo what was typed.
func TestUnknownRoutes(t *testing.T) {
	out := Render("r/alice/<img src=x>")
	uassert.True(t, strings.HasPrefix(out, "# Not a realm path"))
	uassert.False(t, strings.Contains(out, "<img"))

	out = Render("r/nobody/nothing")
	uassert.True(t, strings.Contains(out, "has not been counted yet"))
}

func TestFrontPageWhenEmpty(t *testing.T) {
	out := Render("")
	uassert.True(t, strings.Contains(out, "# Headcount"))
	uassert.True(t, strings.Contains(out, "No realm has been counted yet"))
}
