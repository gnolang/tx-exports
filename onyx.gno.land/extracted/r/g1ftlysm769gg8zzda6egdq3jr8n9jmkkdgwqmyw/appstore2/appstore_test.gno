package appstore2

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = address("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec")
	bob   = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
)

const sample = `{"version":1,"name":"Demo","nodes":[],"edges":[]}`

func reset() {
	apps = avl.Tree{}
	byOwner = avl.Tree{}
	lastID = 0
}

func TestPublishAndRead(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Publish(cross(cur), "Tip Jar", "Collect tips", "gno.land/r/demo/tipjar", sample)
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, AppCount())

	list := LatestJSON()
	uassert.True(t, strings.Contains(list, `"name":"Tip Jar"`))
	uassert.True(t, strings.Contains(list, `"owner":"`+string(alice)+`"`))
	uassert.True(t, strings.Contains(list, `"size":`+"49"), "the list shows the size, not the app")
	uassert.False(t, strings.Contains(list, `"blueprint"`), "the list leaves the app out")

	one := AppJSON(1)
	uassert.True(t, strings.Contains(one, `"blueprint":"{\"version\":1,`), "the app comes as an escaped string")
	uassert.Equal(t, "null", AppJSON(2))
}

func TestGalleryAndAppPages(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "Nothing here yet"))
	testing.SetRealm(testing.NewUserRealm(alice))
	Publish(cross(cur), "First", "one", "", sample)
	Publish(cross(cur), "Second *bold*", "", "gno.land/r/demo/poll", sample)

	home := Render("")
	uassert.True(t, strings.Contains(home, "2 published"))
	uassert.True(t, strings.Contains(home, "[Second \\*bold\\*](:app/2)"), "titles are escaped and linked")
	uassert.True(t, strings.Index(home, "Second") < strings.Index(home, "First"), "newest first")

	page := Render("app/2")
	uassert.True(t, strings.Contains(page, "# Second \\*bold\\*"))
	uassert.True(t, strings.Contains(page, "Published by `"+string(alice)+"`"))
	uassert.True(t, strings.Contains(page, "(/r/demo/poll)"), "the realm link stays on the same site")
	uassert.True(t, strings.Contains(page, "(https://pilotstudio.vercel.app/?app=2)"), "each app links to the Studio")
	uassert.True(t, strings.Contains(Render("2"), "# Second"), "the short path works too")
	uassert.True(t, strings.Contains(Render("99"), "App not found"))
	uassert.True(t, strings.Contains(Render("zebra"), "Not found"))
}

func TestBadInputIsRejected(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, errName, func() { Publish(cross(cur), "  ", "t", "", sample) })
	uassert.AbortsWithMessage(t, cur, errName, func() { Publish(cross(cur), strings.Repeat("a", 61), "t", "", sample) })
	uassert.AbortsWithMessage(t, cur, errName, func() { Publish(cross(cur), "A\nB", "t", "", sample) })
	uassert.AbortsWithMessage(t, cur, errTagline, func() { Publish(cross(cur), "A", strings.Repeat("a", 141), "", sample) })
	uassert.AbortsWithMessage(t, cur, errRealmPath, func() { Publish(cross(cur), "A", "", "https://evil.example", sample) })
	uassert.AbortsWithMessage(t, cur, errRealmPath, func() { Publish(cross(cur), "A", "", "gno.land/r/demo/x)[y](z", sample) })
	uassert.AbortsWithMessage(t, cur, errBlueprint, func() { Publish(cross(cur), "A", "", "", "") })
	uassert.AbortsWithMessage(t, cur, errBlueprint, func() { Publish(cross(cur), "A", "", "", "[1,2]") })
	uassert.AbortsWithMessage(t, cur, errBlueprint, func() { Publish(cross(cur), "A", "", "", "{\n}") })
	uassert.AbortsWithMessage(t, cur, errBlueprint, func() { Publish(cross(cur), "A", "", "", "{"+strings.Repeat("a", 16000)+"}") })
	uassert.Equal(t, 0, AppCount())
}

func TestOnlyThePublisherCanUpdateOrRemove(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Publish(cross(cur), "Mine", "v1", "", sample)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, errOwner, func() { Update(cross(cur), 1, "Stolen", "", sample) })
	uassert.AbortsWithMessage(t, cur, errOwner, func() { Unpublish(cross(cur), 1) })
	uassert.AbortsWithMessage(t, cur, errUnknown, func() { Update(cross(cur), 9, "x", "", sample) })

	testing.SetRealm(testing.NewUserRealm(alice))
	Update(cross(cur), 1, "Mine, better", "v2", `{"version":1,"name":"Better"}`)
	one := AppJSON(1)
	uassert.True(t, strings.Contains(one, `"name":"Mine, better"`))
	uassert.True(t, strings.Contains(one, `"version":2`), "an update raises the version")
	uassert.AbortsWithMessage(t, cur, errBlueprint, func() { Update(cross(cur), 1, "Mine", "", "nope") })
	uassert.True(t, strings.Contains(AppJSON(1), `"version":2`), "a rejected update changes nothing")

	Unpublish(cross(cur), 1)
	uassert.Equal(t, 0, AppCount())
	uassert.Equal(t, "null", AppJSON(1))
	uassert.Equal(t, "[]", OwnerJSON(string(alice)))
}

func TestForkKeepsALinkToTheParent(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Publish(cross(cur), "Original", "", "gno.land/r/demo/rsvp", sample)

	testing.SetRealm(testing.NewUserRealm(bob))
	id := Fork(cross(cur), 1, "Remix", "my version", `{"version":1,"name":"Remix"}`)
	uassert.Equal(t, 2, id)
	uassert.AbortsWithMessage(t, cur, errUnknown, func() { Fork(cross(cur), 7, "x", "", sample) })

	child := AppJSON(2)
	uassert.True(t, strings.Contains(child, `"forkOf":1`))
	uassert.True(t, strings.Contains(child, `"realmPath":"gno.land/r/demo/rsvp"`), "a fork keeps the parent's realm")
	uassert.True(t, strings.Contains(AppJSON(1), `"forks":1`), "the parent counts its forks")
	uassert.True(t, strings.Contains(Render("2"), "Forked from [Original](:app/1)"))

	testing.SetRealm(testing.NewUserRealm(alice))
	Unpublish(cross(cur), 1)
	uassert.True(t, strings.Contains(Render("2"), "has since been removed"), "forks outlive the original")
	uassert.True(t, strings.Contains(AppJSON(2), `"forkOf":1`))
}

func TestLikes(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Publish(cross(cur), "Liked", "", "", sample)
	uassert.AbortsWithMessage(t, cur, errOwnLike, func() { Like(cross(cur), 1) })

	testing.SetRealm(testing.NewUserRealm(bob))
	Like(cross(cur), 1)
	uassert.AbortsWithMessage(t, cur, errLiked, func() { Like(cross(cur), 1) })
	uassert.AbortsWithMessage(t, cur, errUnknown, func() { Like(cross(cur), 5) })
	uassert.True(t, strings.Contains(AppJSON(1), `"likes":1`))
	uassert.True(t, strings.Contains(Render(""), "1 like(s)"))
}

func TestEachOwnerHasALimitAndTheirOwnList(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 0; i < maxPerOwner; i++ {
		Publish(cross(cur), "App "+string(rune('A'+i)), "", "", sample)
	}
	uassert.AbortsWithMessage(t, cur, errLimit, func() { Publish(cross(cur), "One too many", "", "", sample) })

	testing.SetRealm(testing.NewUserRealm(bob))
	Publish(cross(cur), "Bob's", "", "", sample)

	uassert.Equal(t, 11, AppCount())
	mine := OwnerJSON(string(bob))
	uassert.True(t, strings.Contains(mine, `"name":"Bob's"`))
	uassert.False(t, strings.Contains(mine, `"name":"App A"`), "another owner's apps are not in the range")
	uassert.Equal(t, 10, strings.Count(OwnerJSON(string(alice)), `"id":`))

	// Removing one frees a place.
	testing.SetRealm(testing.NewUserRealm(alice))
	Unpublish(cross(cur), 1)
	Publish(cross(cur), "Fits again", "", "", sample)
}

func TestPagesAreNewestFirst(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 0; i < 5; i++ {
		Publish(cross(cur), "App "+string(rune('A'+i)), "", "", sample)
	}
	first := ListJSON(0, 2)
	uassert.True(t, strings.Contains(first, `"name":"App E"`))
	uassert.True(t, strings.Contains(first, `"name":"App D"`))
	uassert.False(t, strings.Contains(first, `"name":"App C"`))
	second := ListJSON(2, 2)
	uassert.True(t, strings.Contains(second, `"name":"App C"`))
	uassert.True(t, strings.Contains(second, `"name":"App B"`))
	uassert.Equal(t, "[]", ListJSON(10, 5))
	uassert.Equal(t, "[]", ListJSON(0, 0))
	uassert.Equal(t, 5, strings.Count(ListJSON(-3, 99), `"id":`), "odd arguments are clamped, not errors")
}

func TestAnEmptyGalleryReadsAsEmpty(cur realm, t *testing.T) {
	reset()
	uassert.Equal(t, "[]", LatestJSON())
	uassert.Equal(t, "[]", ListJSON(0, 5))
	uassert.Equal(t, "[]", OwnerJSON(string(alice)))
	uassert.Equal(t, "null", AppJSON(1))
	uassert.Equal(t, 0, AppCount())
	uassert.True(t, strings.Contains(Render(""), "Nothing here yet"))
}

func TestIdsSortAsNumbers(cur realm, t *testing.T) {
	uassert.Equal(t, "0000000007", padID(7))
	uassert.True(t, padID(9) < padID(10), "9 sorts before 10 as text")
	uassert.True(t, padID(99) < padID(100))
}

func TestTheAppIsEscapedInJSON(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Publish(cross(cur), `Say "hi"`, `back\slash`, "", `{"a":"b\\c"}`)
	one := AppJSON(1)
	uassert.True(t, strings.Contains(one, `"name":"Say \"hi\""`))
	uassert.True(t, strings.Contains(one, `"description":"back\\slash"`))
	uassert.True(t, strings.Contains(one, `"blueprint":"{\"a\":\"b\\\\c\"}"`))
}
