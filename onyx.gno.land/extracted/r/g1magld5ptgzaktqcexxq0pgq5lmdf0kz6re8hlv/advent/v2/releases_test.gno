package advent

import (
	"chain/runtime"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	reg "gno.land/r/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/releases/v0"
)

// One test, under a project name of its own because the registry keeps a
// name for good: the steps are the life of this version in order, unlisted,
// draft, latest, deprecated past its sunset, then yanked.
func TestReleaseGuard(cur realm, t *testing.T) {
	reset()
	defer reset()
	admin := testutils.TestAddress("admin")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	home := "# ✷ Gnoël"

	// The guard is only worth anything if self is this version's real path.
	uassert.Equal(t, "gno.land/r/moul/advent/v2", self)
	uassert.Equal(t, "", reg.Banner(project, self), "unlisted: no banner")
	uassert.True(t, strings.HasPrefix(Render(""), home))
	uassert.True(t, strings.Contains(Render(""), "[Versions](/r/moul/releases/v0:advent)"), "home links the stage")

	project = "advent-guard"

	// Listed as a draft while v1 is the live game: every page opens with the
	// banner that sends readers to v1.
	testing.SetRealm(testing.NewUserRealm(admin))
	reg.NewProject(cross(cur), project, "Gnoël, the advent calendar")
	reg.AddRelease(cross(cur), project, "v1", "gno.land/r/moul/advent/v1", "", "the live game", "supported")
	reg.AddRelease(cross(cur), project, "v2", self, "", "the release guard", "draft")
	banner := reg.Banner(project, self)
	uassert.Equal(t, "> 📝 **This is v2 of advent\\-guard, a draft.** The latest is [v1](/r/moul/advent/v1). [All versions](/r/moul/releases/v0:advent-guard).\n\n", banner)
	uassert.True(t, strings.HasPrefix(Render(""), banner+home), "the banner opens the home page")
	uassert.True(t, strings.HasPrefix(Render("door/1"), banner), "and every other page")

	// Supported, it is the latest and the banner goes.
	reg.SetStatus(cross(cur), project, "v2", "supported", "")
	uassert.Equal(t, "", reg.Banner(project, self))

	// Superseded by v3 with a sunset: still playable until that block.
	reg.AddRelease(cross(cur), project, "v3", "gno.land/r/moul/advent/v3", "", "", "supported")
	reg.Deprecate(cross(cur), project, "v2", "the game moved to v3", runtime.ChainHeight()+10)
	openDoor(1, "Sunset", "A door that outlives its version.", strings.Repeat("a", 588), time.Now().Unix()+1)
	hash, salt := strings.Repeat("a", 64), strings.Repeat("b", 512)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, 1, Submit(cross(cur), 1, hash, salt))
	uassert.True(t, strings.Contains(Render(""), "deprecated"), "the banner says so before the sunset")

	// Past it: no new guess, no new door, no correction. The seal accepted
	// before the sunset still gets its verdict.
	testing.SkipHeights(10)
	testing.SetRealm(testing.NewUserRealm(organizer))
	Review(cross(cur), 1, 1, "1", requireDoor(1).snapshot(1, 1))
	uassert.Equal(t, "3", Progress(alice.String())[:1], "the seal sent before the sunset is solved")
	uassert.AbortsWithMessage(t, cur, "writes are paused: the game moved to v3", func() {
		Publish(cross(cur), 2, "Late", "Too late.", strings.Repeat("a", 588), time.Now().Unix()+60)
	})
	uassert.AbortsWithMessage(t, cur, "writes are paused: the game moved to v3", func() {
		UpdateClue(cross(cur), 1, "Edited.")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "writes are paused: the game moved to v3", func() {
		ReplaceGuess(cross(cur), 1, hash, salt)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "writes are paused: the game moved to v3", func() {
		Submit(cross(cur), 1, hash, salt)
	})

	// Yanked, even the oracle stops.
	testing.SetRealm(testing.NewUserRealm(admin))
	reg.Yank(cross(cur), project, "v2", "withdrawn")
	testing.SetRealm(testing.NewUserRealm(organizer))
	uassert.AbortsWithMessage(t, cur, "paused: withdrawn", func() {
		Review(cross(cur), 1, 2, "1", "")
	})
}
