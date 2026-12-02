package advent

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/tally/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func reset() {
	days = [Days]*challenge{}
	board = tally.NewBoard()
	oracle = organizer
}

func TestCalendarAndReviews(cur realm, t *testing.T) {
	reset()
	defer reset()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	checker := testutils.TestAddress("oracle")
	hash, ciphertext := strings.Repeat("a", 64), strings.Repeat("b", 512)
	key := strings.Repeat("a", 588)
	next := time.Now().Unix() + 3600

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "organizer only", func() {
		Publish(cross(cur), 1, "First clue", "Follow the gnome.", key, next)
	})
	uassert.AbortsWithMessage(t, cur, "this door is still locked", func() {
		Submit(cross(cur), 1, hash, ciphertext)
	})

	testing.SetRealm(testing.NewUserRealm(organizer))
	Publish(cross(cur), 1, "The [hidden] seal", "One line\nTwo lines", key, next)
	Publish(cross(cur), 3, "Snow", "Third clue", key, next)
	SetOracle(cross(cur), checker)
	uassert.AbortsWithMessage(t, cur, "invalid or already open door", func() {
		Publish(cross(cur), 1, "New clue", "Follow the gnome.", key, next)
	})
	uassert.True(t, strings.Contains(Render(""), "2 / 24 doors open"), "calendar shows all opened doors")
	uassert.True(t, strings.Contains(Render("door/1"), `The \[hidden\] seal`), "title is escaped")
	uassert.True(t, strings.Contains(Render("door/1"), "> One line\n> Two lines"), "clue keeps line breaks")
	uassert.True(t, strings.Contains(Render("door/2"), "Still snowed in"), "unpublished doors stay closed")

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, 1, Submit(cross(cur), 1, hash, ciphertext))
	uassert.AbortsWithMessage(t, cur, "you already have a pending guess or a solve", func() {
		Submit(cross(cur), 1, hash, ciphertext)
	})
	uassert.AbortsWithMessage(t, cur, "oracle only", func() {
		Review(cross(cur), 1, 1, "1")
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, 2, Submit(cross(cur), 1, hash, ciphertext))
	testing.SetRealm(testing.NewUserRealm(checker))
	uassert.AbortsWithMessage(t, cur, "this case is still under seal", func() {
		Review(cross(cur), 1, 1, "01")
	})

	doors(1).reviewFrom = time.Now().Unix()
	uassert.AbortsWithMessage(t, cur, "verdict must be 0 or 1", func() {
		Review(cross(cur), 1, 1, "1x")
	})
	uassert.Equal(t, "1", Progress(alice.String())[:1])
	Review(cross(cur), 1, 1, "01")
	uassert.AbortsWithMessage(t, cur, "invalid review range", func() {
		Review(cross(cur), 1, 1, "11")
	})
	uassert.Equal(t, "2", Progress(alice.String())[:1])
	uassert.Equal(t, "3", Progress(bob.String())[:1])
	uassert.Equal(t, bob.String()+"\t1\n", Leaders())
	uassert.True(t, strings.Contains(Attempts(1, 2), "2\t"+bob.String()+"\t"+hash+"\t"+ciphertext+"\t3"), "sealed guess is publicly readable")
	uassert.True(t, strings.Contains(Render("seal/1/2"), hash), "individual proof shows full commitment")

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, 3, Submit(cross(cur), 1, hash, ciphertext))
	testing.SetRealm(testing.NewUserRealm(checker))
	Review(cross(cur), 1, 3, "1")
	uassert.Equal(t, 2, doors(1).solves)
	uassert.True(t, strings.Contains(Render("scores"), alice.String()), "late solve updates the board")
	uassert.True(t, strings.Contains(Render("door/1"), "2 solves"), "late solve updates the stats")

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "you already have a pending guess or a solve", func() {
		Submit(cross(cur), 1, hash, ciphertext)
	})
}

func ExampleRender_scores() {
	reset()
	print(Render("scores"))
	// Output:
	// [Gnoël calendar](/r/moul/advent/v0)
	//
	// ## 🏆 The Nice List
	//
	// _Nobody has thawed the scoreboard yet._
}
