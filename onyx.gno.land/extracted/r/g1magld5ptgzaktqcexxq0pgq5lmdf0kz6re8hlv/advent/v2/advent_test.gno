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
	publisher = organizer
	carryingOver = false
	project = "advent"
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
	uassert.AbortsWithMessage(t, cur, "publisher only", func() {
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
		Review(cross(cur), 1, 1, "1", "")
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, 2, Submit(cross(cur), 1, hash, ciphertext))
	testing.SetRealm(testing.NewUserRealm(checker))
	uassert.AbortsWithMessage(t, cur, "this case is still under seal", func() {
		Review(cross(cur), 1, 1, "01", "")
	})

	doors(1).reviewFrom = time.Now().Unix()
	uassert.AbortsWithMessage(t, cur, "verdict must be 0 or 1", func() {
		Review(cross(cur), 1, 1, "1x", "")
	})
	uassert.Equal(t, "1", Progress(alice.String())[:1])
	Review(cross(cur), 1, 1, "01", doors(1).snapshot(1, 2))
	uassert.AbortsWithMessage(t, cur, "invalid review range", func() {
		Review(cross(cur), 1, 1, "11", "")
	})
	uassert.Equal(t, "2", Progress(alice.String())[:1])
	uassert.Equal(t, "3", Progress(bob.String())[:1])
	uassert.Equal(t, bob.String()+"\t1\n", Leaders())
	uassert.True(t, strings.Contains(Attempts(1, 2), "2\t"+bob.String()+"\t"+hash+"\t"+ciphertext+"\t3"), "sealed guess is publicly readable")
	uassert.True(t, strings.Contains(Render("seal/1/2"), hash), "individual proof shows full commitment")

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, 3, Submit(cross(cur), 1, hash, ciphertext))
	testing.SetRealm(testing.NewUserRealm(checker))
	Review(cross(cur), 1, 3, "1", doors(1).snapshot(3, 1))
	uassert.Equal(t, 2, doors(1).solves)
	uassert.True(t, strings.Contains(Render("scores"), alice.String()), "late solve updates the board")
	uassert.True(t, strings.Contains(Render("door/1"), "2 solves"), "late solve updates the stats")

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "you already have a pending guess or a solve", func() {
		Submit(cross(cur), 1, hash, ciphertext)
	})
}

func TestUpdateClue(cur realm, t *testing.T) {
	reset()
	defer reset()
	player := testutils.TestAddress("clue-player")
	key := strings.Repeat("a", 588)
	now := time.Now().Unix()
	testing.SetRealm(testing.NewUserRealm(organizer))
	Publish(cross(cur), 1, "The original title", "Original body", key, now+3600)
	uassert.AbortsWithMessage(t, cur, "this door is still locked", func() {
		UpdateClue(cross(cur), 2, "Corrected body")
	})

	testing.SetRealm(testing.NewUserRealm(player))
	Submit(cross(cur), 1, strings.Repeat("a", 64), strings.Repeat("b", 512))
	uassert.AbortsWithMessage(t, cur, "publisher only", func() {
		UpdateClue(cross(cur), 1, "Wrong organizer")
	})

	testing.SetRealm(testing.NewUserRealm(organizer))
	d := doors(1)
	d.reviewFrom = now
	Review(cross(cur), 1, 1, "1", d.snapshot(1, 1))
	before := Attempts(1, 1)
	uassert.AbortsWithMessage(t, cur, "invalid clue", func() {
		UpdateClue(cross(cur), 1, strings.Repeat("a", 2501))
	})
	uassert.Equal(t, "Original body", d.clue)

	UpdateClue(cross(cur), 1, "The corrected body")
	uassert.Equal(t, "The corrected body", d.clue)
	uassert.True(t, strings.Contains(Render("door/1"), "> The corrected body"), "GnoWeb renders the corrected clue")
	uassert.True(t, strings.Contains(Calendar(), "VGhlIGNvcnJlY3RlZCBib2R5"), "the rich app reads the corrected clue")
	uassert.Equal(t, "The original title", d.title)
	uassert.Equal(t, key, d.publicKey)
	uassert.Equal(t, now, d.reviewFrom)
	uassert.Equal(t, before, Attempts(1, 1))
	uassert.Equal(t, player.String()+"\t1\n", Leaders())
}

func TestPublisherDelegation(cur realm, t *testing.T) {
	reset()
	defer reset()
	agent := testutils.TestAddress("publisher")
	key := strings.Repeat("a", 588)
	next := time.Now().Unix() + 3600

	testing.SetRealm(testing.NewUserRealm(agent))
	uassert.AbortsWithMessage(t, cur, "organizer only", func() {
		SetPublisher(cross(cur), agent)
	})

	testing.SetRealm(testing.NewUserRealm(organizer))
	SetPublisher(cross(cur), agent)
	uassert.Equal(t, agent, Publisher())
	uassert.Equal(t, organizer, oracle)
	uassert.AbortsWithMessage(t, cur, "publisher only", func() {
		Publish(cross(cur), 2, "Old publisher", "Wrong account", key, next)
	})

	testing.SetRealm(testing.NewUserRealm(agent))
	Publish(cross(cur), 2, "Agent’s door", "Original body", key, next)
	UpdateClue(cross(cur), 2, "Corrected body")
	uassert.Equal(t, "Corrected body", doors(2).clue)
}

func TestReplaceCarriedSeal(cur realm, t *testing.T) {
	reset()
	defer reset()
	player := testutils.TestAddress("legacy-player")
	hash, ciphertext := strings.Repeat("a", 64), strings.Repeat("b", 512)
	newHash := strings.Repeat("c", 64)
	now := time.Now().Unix()
	testing.SetRealm(testing.NewUserRealm(organizer))
	Publish(cross(cur), 1, "The first door", "Clue", strings.Repeat("a", 588), now+3600)
	carryingOver = true
	CarryOver(cross(cur), player, hash, ciphertext)
	uassert.True(t, strings.Contains(Attempts(1, 1), "/advent/v0"), "legacy seals keep their original commitment domain")

	testing.SetRealm(testing.NewUserRealm(player))
	uassert.AbortsWithMessage(t, cur, "the original seals are being carried over", func() {
		ReplaceGuess(cross(cur), 1, newHash, ciphertext)
	})

	testing.SetRealm(testing.NewUserRealm(organizer))
	FinishCarryOver(cross(cur))
	d := doors(1)
	d.reviewFrom = now
	oldSnapshot := d.snapshot(1, 1)

	testing.SetRealm(testing.NewUserRealm(player))
	uassert.Equal(t, 1, ReplaceGuess(cross(cur), 1, newHash, ciphertext))
	uassert.Equal(t, 1, d.submitted)
	uassert.Equal(t, "", d.attempt(1).origin)
	uassert.Equal(t, newHash, d.attempt(1).commitment)

	testing.SetRealm(testing.NewUserRealm(organizer))
	uassert.AbortsWithMessage(t, cur, "a seal changed; read the attempts again", func() {
		Review(cross(cur), 1, 1, "1", oldSnapshot)
	})
	Review(cross(cur), 1, 1, "0", d.snapshot(1, 1))

	testing.SetRealm(testing.NewUserRealm(player))
	uassert.AbortsWithMessage(t, cur, "only a pending guess can be replaced", func() {
		ReplaceGuess(cross(cur), 1, hash, ciphertext)
	})
	uassert.Equal(t, 2, Submit(cross(cur), 1, hash, ciphertext))
}

func ExampleRender_scores() {
	reset()
	print(Render("scores"))
	// Output:
	// [Gnoël calendar](/r/moul/advent/v2)
	//
	// ## 🏆 The Nice List
	//
	// _Nobody has thawed the scoreboard yet._
}
