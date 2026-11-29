package backstage

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-scottof001/ontab/v0"
)

var (
	creator = testutils.TestAddress("creator")
	fan     = testutils.TestAddress("fan")
	lurker  = testutils.TestAddress("lurker")

	ontabAddr = chain.PackageAddress("gno.land/r/nym-scottof001/ontab/v0")
)

func reset() {
	clubs = avl.Tree{}
	order = nil
}

// newPlan creates an OnTab plan owned by creator: 1 GNOT per minute.
func newPlan(cur realm) uint64 {
	return ontab.CreatePlan(cross(cur), "Fan club", 1_000_000, 60)
}

func TestCreateClub(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(creator))
	plan := newPlan(cur)
	CreateClub(cross(cur), "the-bard", "The Bard", "Songs from the tavern.", plan)

	v := GetClub("the-bard")
	uassert.Equal(t, "The Bard", v.Title)
	uassert.Equal(t, creator.String(), v.Creator)
	uassert.Equal(t, "Fan club", v.PlanName)
	uassert.Equal(t, int64(1_000_000), v.Price)
	uassert.Equal(t, 0, v.Members)
	uassert.Equal(t, 1, ClubCount())

	uassert.AbortsContains(t, cur, "slug already taken", func() { CreateClub(cross(cur), "the-bard", "X", "", plan) })
	uassert.AbortsContains(t, cur, "slug", func() { CreateClub(cross(cur), "No Caps", "X", "", plan) })
	uassert.AbortsContains(t, cur, "title", func() { CreateClub(cross(cur), "other", "", "", plan) })
	uassert.AbortsContains(t, cur, "unknown plan", func() { CreateClub(cross(cur), "other", "X", "", 999) })
}

func TestUpdateClub(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(creator))
	plan := newPlan(cur)
	CreateClub(cross(cur), "the-bard", "The Bard", "Old bio", plan)
	UpdateClub(cross(cur), "the-bard", "The Tavern Bard", "New bio")
	v := GetClub("the-bard")
	uassert.Equal(t, "The Tavern Bard", v.Title)
	uassert.Equal(t, "New bio", v.Bio)
	uassert.AbortsContains(t, cur, "title", func() { UpdateClub(cross(cur), "the-bard", "", "") })

	testing.SetRealm(testing.NewUserRealm(lurker))
	uassert.AbortsContains(t, cur, "only the creator", func() { UpdateClub(cross(cur), "the-bard", "Hijacked", "") })
}

func TestOnlyPlanOwnerCanOpenClub(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(creator))
	plan := newPlan(cur)
	testing.SetRealm(testing.NewUserRealm(lurker))
	uassert.AbortsContains(t, cur, "your own OnTab plan", func() { CreateClub(cross(cur), "fake", "Fake", "", plan) })
}

func TestMembersOnlyPosting(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(creator))
	plan := newPlan(cur)
	CreateClub(cross(cur), "the-bard", "The Bard", "", plan)
	Post(cross(cur), "the-bard", "Welcome to the club!")

	// Not a member: rejected.
	testing.SetRealm(testing.NewUserRealm(lurker))
	uassert.False(t, CanPost("the-bard", lurker))
	uassert.AbortsContains(t, cur, "members only", func() { Post(cross(cur), "the-bard", "let me in") })

	// Subscribing through OnTab unlocks posting.
	testing.SetRealm(testing.NewUserRealm(fan))
	testing.IssueCoins(ontabAddr, chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	ontab.Subscribe(cross(cur), plan, 1)
	uassert.True(t, CanPost("the-bard", fan))
	Post(cross(cur), "the-bard", "Big fan!")

	posts := Posts("the-bard", 0, 10)
	uassert.Equal(t, 2, len(posts))
	uassert.Equal(t, "Big fan!", posts[0].Body)
	uassert.False(t, posts[0].ByCreator)
	uassert.True(t, posts[1].ByCreator)
	uassert.Equal(t, 1, GetClub("the-bard").Members)

	// When the subscription lapses, posting locks again.
	testing.SkipHeights(13) // 65 seconds > 60 second period
	uassert.False(t, CanPost("the-bard", fan))
	uassert.AbortsContains(t, cur, "members only", func() { Post(cross(cur), "the-bard", "still here?") })
	uassert.Equal(t, 0, GetClub("the-bard").Members)
}

func TestPostValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(creator))
	plan := newPlan(cur)
	CreateClub(cross(cur), "the-bard", "The Bard", "", plan)
	uassert.AbortsContains(t, cur, "1-280", func() { Post(cross(cur), "the-bard", "") })
	uassert.AbortsContains(t, cur, "1-280", func() { Post(cross(cur), "the-bard", strings.Repeat("a", 281)) })
	uassert.AbortsContains(t, cur, "unknown club", func() { Post(cross(cur), "nope", "hi") })
}

func TestWallIsBounded(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(creator))
	plan := newPlan(cur)
	CreateClub(cross(cur), "busy", "Busy", "", plan)
	for i := 0; i < wallSize+5; i++ {
		Post(cross(cur), "busy", "post")
	}
	uassert.Equal(t, wallSize, len(mustGet("busy").posts))
	uassert.Equal(t, wallSize+5, GetClub("busy").Posts)
}

func TestRender(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No clubs yet"))
	testing.SetRealm(testing.NewUserRealm(creator))
	plan := newPlan(cur)
	CreateClub(cross(cur), "the-bard", "The <b>Bard</b>", "Songs", plan)
	Post(cross(cur), "the-bard", "[click](https://evil.example)")

	home := Render("")
	uassert.True(t, strings.Contains(home, "the-bard"), home)
	uassert.False(t, strings.Contains(home, "<b>"), "titles must be sanitized")
	page := Render("the-bard")
	uassert.True(t, strings.Contains(page, `exec="Post"`), page)
	uassert.True(t, strings.Contains(page, "**creator**"), page)
	uassert.False(t, strings.Contains(page, "](https://evil.example)"), "post bodies must not render links")
	uassert.True(t, strings.Contains(Render("nope"), "not found"))
}
