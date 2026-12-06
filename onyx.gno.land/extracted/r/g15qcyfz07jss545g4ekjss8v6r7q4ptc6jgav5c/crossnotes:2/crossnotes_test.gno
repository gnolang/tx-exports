package crossnotes

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/bridging"
)

// extremes returns the seeded notes with the most positive and most negative lean,
// and one with the smallest lean.
func extremes() (pos, neg, flat *Note) {
	for _, id := range strings.Fields(seedOrder) {
		n := mustNote(id)
		if pos == nil || n.Factor > pos.Factor {
			pos = n
		}
		if neg == nil || n.Factor < neg.Factor {
			neg = n
		}
	}
	for _, id := range strings.Fields(seedOrder) {
		n := mustNote(id)
		if n.ID != pos.ID && n.ID != neg.ID && (flat == nil || abs(n.Factor) < abs(flat.Factor)) {
			flat = n
		}
	}
	return
}

func abs(x float64) float64 {
	if x < 0 {
		return -x
	}
	return x
}

// place makes a test account and rates three seeded notes so it lands on one side.
func place(cur realm, t *testing.T, name string, right bool) address {
	a := testutils.TestAddress(name)
	testing.SetRealm(testing.NewUserRealm(a))
	pos, neg, flat := extremes()
	if right {
		Rate(cross(cur), pos.ID, "helpful")
		Rate(cross(cur), neg.ID, "not")
	} else {
		Rate(cross(cur), pos.ID, "not")
		Rate(cross(cur), neg.ID, "helpful")
	}
	Rate(cross(cur), flat.ID, "somewhat")
	r := GetRater(a)
	urequire.True(t, r.Placed, "rater placed after 3 ratings")
	return a
}

func TestSeedLoaded(t *testing.T) {
	ids := strings.Fields(seedOrder)
	urequire.True(t, len(ids) > 0 && len(ids) == seedCount(), "seed notes loaded")
	urequire.Equal(t, 80*seedCount(), len(seedTotals), "seed totals match seed lines")
	urequire.Equal(t, len(seedData), seedOff[seedCount()], "seed offsets cover seedData")
	for i := 0; i < seedCount(); i++ {
		urequire.Equal(t, byte('\n'), seedData[seedOff[i+1]-1], "seed offset ends a line")
	}
	agree := 0
	for _, id := range ids {
		n := mustNote(id)
		urequire.True(t, n.Seeded && n.ID == id, "lookup "+id)
		if bridging.ParseStatus(n.XStatus) == n.Status {
			agree++
		}
	}
	t.Logf("seeded notes: %d, same status as X: %d", len(ids), agree)
}

func TestBridgingLive(cur realm, t *testing.T) {
	author := testutils.TestAddress("author")
	testing.SetRealm(testing.NewUserRealm(author))
	id := AddNote(cross(cur), "https://example.org/post/1", "The photo is from 2019, not from this week (source: the photographer's own archive).")

	var rights, lefts []address
	for i := 0; i < 6; i++ {
		rights = append(rights, place(cur, t, "right"+strconv.Itoa(i), true))
		lefts = append(lefts, place(cur, t, "left"+strconv.Itoa(i), false))
	}
	uassert.True(t, GetRater(rights[0]).Factor*GetRater(lefts[0]).Factor < 0, "the two groups sit on opposite sides")

	for _, a := range rights {
		testing.SetRealm(testing.NewUserRealm(a))
		Rate(cross(cur), id, "helpful")
	}
	one := GetNote(id)
	uassert.True(t, one.Status != bridging.CurrentlyHelpful, "one side alone must not get a note shown: "+bridging.Fmt(one.Intercept))

	for _, a := range lefts {
		testing.SetRealm(testing.NewUserRealm(a))
		Rate(cross(cur), id, "helpful")
	}
	both := GetNote(id)
	uassert.True(t, both.Status == bridging.CurrentlyHelpful, "both sides together get it shown: "+bridging.Fmt(both.Intercept))
	uassert.True(t, both.Intercept > one.Intercept, "agreement rose")
	uassert.Equal(t, 12, both.Live.N)

	// the page shows it
	page := Render("note/" + id)
	uassert.True(t, strings.Contains(page, "Shown"), "note page shows status")
}

func TestRateRules(cur realm, t *testing.T) {
	author := testutils.TestAddress("author2")
	testing.SetRealm(testing.NewUserRealm(author))
	id := AddNote(cross(cur), "https://example.org/post/2", "A second note.")
	uassert.AbortsWithMessage(t, cur, "crossnotes: authors cannot rate their own note", func() {
		Rate(cross(cur), id, "helpful")
	})
	other := testutils.TestAddress("other")
	testing.SetRealm(testing.NewUserRealm(other))
	uassert.AbortsWithMessage(t, cur, "crossnotes: level must be helpful, somewhat or not", func() {
		Rate(cross(cur), id, "great")
	})
	uassert.AbortsWithMessage(t, cur, "crossnotes: no note \"nope\"", func() {
		Rate(cross(cur), "nope", "helpful")
	})
	Rate(cross(cur), id, "helpful")
	Rate(cross(cur), id, "not") // changing your mind replaces the rating
	r := GetRater(other)
	uassert.Equal(t, 1, len(r.Notes))
	uassert.Equal(t, 0.0, RatingOf(id, other))
}

func TestAddNoteRules(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("x")))
	uassert.AbortsWithMessage(t, cur, "crossnotes: post must be an https URL without spaces or brackets", func() {
		AddNote(cross(cur), "http://example.org", "text")
	})
	uassert.AbortsWithMessage(t, cur, "crossnotes: note must be 1-280 characters", func() {
		AddNote(cross(cur), "https://example.org", strings.Repeat("a", 281))
	})
}

func TestAPI(t *testing.T) {
	uassert.True(t, strings.HasPrefix(Render("api/stats"), "{\"shown\":"), "stats json")
	first := Render("api/notes")
	uassert.True(t, strings.HasPrefix(first, "{\"notes\":[{\"id\":"), "notes json")
	uassert.Equal(t, first, Render("api/notes/0"))
	last := (len(allIDs()) - 1) / 80
	uassert.True(t, strings.HasSuffix(Render("api/notes/"+strconv.Itoa(last)), "}],\"next\":false}"), "last page")
	uassert.Equal(t, "{\"notes\":[],\"next\":false}", Render("api/notes/999"))
	uassert.Equal(t, "null", Render("api/note/nope"))
	uassert.Equal(t, `"a\"b\\c\u003c\u000a"`, jstr("a\"b\\c<\n"))
	uassert.True(t, strings.HasPrefix(Render("api/rater/g1abc"), "{\"placed\":false"), "rater json")
	// the kept counters match a full recount (they run after the rating tests above)
	s, ns, nm := 0, 0, 0
	for _, id := range allIDs() {
		switch mustNote(id).Status {
		case bridging.CurrentlyHelpful:
			s++
		case bridging.CurrentlyNotHelpful:
			ns++
		default:
			nm++
		}
	}
	uassert.Equal(t, s, shownCount)
	uassert.Equal(t, ns, notShownCount)
	uassert.Equal(t, nm, needsMoreCount)
}

func TestRenderPages(t *testing.T) {
	for _, p := range []string{"", "all", "all/1", "all/999", "how", "note/nope", "rater/g1abc"} {
		out := Render(p)
		uassert.True(t, len(out) > 0, "page "+p)
	}
	_, _, flat := extremes()
	uassert.True(t, strings.Contains(Render("note/"+flat.ID), "Rate it"), "note page has rate links")
}
