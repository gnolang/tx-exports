package feed

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
)

func resetFeeds() {
	feeds = avl.Tree{}
}

func assertAborts(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Errorf("%s: expected abort/panic, got none", label)
	}
}

func TestPostRenderNewestFirstAndPruning(cur realm, t *testing.T) {
	resetFeeds()
	alice := testutils.TestAddress("feed-alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	// Post 55 updates -> must cap at 50 and render latest 5 newest-first.
	for i := 1; i <= 55; i++ {
		testing.SetHeight(int64(100 + i))
		testing.SetRealm(testing.NewUserRealm(alice))
		Post(cross(cur), "Update #"+strconv.Itoa(i))
	}

	if PostCount(alice) != MaxPostsPerOwner {
		t.Fatalf("expected %d posts after pruning, got %d", MaxPostsPerOwner, PostCount(alice))
	}

	out := Widget().Render(croftkit.RenderCtx{Owner: alice})
	idx55 := strings.Index(out, "Update #55")
	idx51 := strings.Index(out, "Update #51")
	if idx55 < 0 || idx51 < 0 || idx55 >= idx51 {
		t.Fatalf("expected Update #55 before Update #51:\n%s", out)
	}
	if strings.Contains(out, "Update #50") {
		t.Fatalf("expected only latest 5 posts, found Update #50:\n%s", out)
	}
}

func TestFeedSecurityAndLimits(cur realm, t *testing.T) {
	resetFeeds()
	alice := testutils.TestAddress("feed-sec")

	// Realm caller rejected (T2)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/v0"))
	assertAborts(t, "realm Post", func() {
		Post(cross(cur), "bot post")
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	// Empty and >280 byte posts rejected
	assertAborts(t, "empty post", func() { Post(cross(cur), "   ") })
	assertAborts(t, "too long post", func() { Post(cross(cur), strings.Repeat("a", MaxPostBytes+1)) })

	// Forged button escaped (T3)
	Post(cross(cur), `Hello <gno-button href="/r/evil$help" label="Pwn" />`)
	out := Widget().Render(croftkit.RenderCtx{Owner: alice, Handle: "alice"})
	if strings.Contains(out, `<gno-button href="/r/evil`) || strings.Contains(out, "/r/evil$help") {
		t.Fatalf("forged button survived in feed render:\n%s", out)
	}
	if !strings.Contains(out, "### Updates") || !strings.Contains(out, "<gno-frame>") || !strings.Contains(out, "**@alice**") {
		t.Fatalf("expected X-style Timeline cards in feed render:\n%s", out)
	}
}

func TestFeedPageScopedIsolation(cur realm, t *testing.T) {
	resetFeeds()
	alice := testutils.TestAddress("feed-scope-alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	PostPage(cross(cur), "alice/project", "v0.1 shipped")
	PostPage(cross(cur), "alice/event", "Doors open at 6pm")

	if PostCountPage(alice, "alice/project") != 1 || PostCountPage(alice, "alice/event") != 1 {
		t.Fatalf("expected 1 post per scoped feed")
	}
	if PostCount(alice) != 0 {
		t.Fatalf("expected default feed empty, got %d", PostCount(alice))
	}

	projOut := Widget().Render(croftkit.RenderCtx{Owner: alice, PageID: "alice/project"})
	if !strings.Contains(projOut, "v0.1 shipped") || strings.Contains(projOut, "Doors open") {
		t.Fatalf("feed leaked across page scopes:\n%s", projOut)
	}
}

func TestTimelineLikesRepliesAndCommunityFeed(cur realm, t *testing.T) {
	resetFeeds()
	owner := testutils.TestAddress("comm-owner")
	member := testutils.TestAddress("comm-member")
	stranger := testutils.TestAddress("comm-stranger")

	// Owner enables admin-curated Community Mode and approves member.
	testing.SetRealm(testing.NewUserRealm(owner))
	SetCommunityMode(cross(cur), "guild", true, false)
	AddMember(cross(cur), "guild", member)

	// Stranger cannot post when openPosting == false.
	testing.SetRealm(testing.NewUserRealm(stranger))
	assertAborts(t, "stranger PostAsMember", func() {
		PostAsMember(cross(cur), owner, "guild", "Spam")
	})

	// Approved member CAN post to Community Feed.
	testing.SetRealm(testing.NewUserRealm(member))
	PostAsMember(cross(cur), owner, "guild", "Shipping our new Gno realm today!")

	// Stranger CAN like once (double-like panics) and reply.
	testing.SetRealm(testing.NewUserRealm(stranger))
	Like(cross(cur), owner, "guild", 1)
	assertAborts(t, "double Like", func() {
		Like(cross(cur), owner, "guild", 1)
	})
	Reply(cross(cur), owner, "guild", 1, "Awesome work!")

	out := Widget().Render(croftkit.RenderCtx{Owner: owner, PageID: "guild", Handle: "guild"})
	for _, want := range []string{"### Member updates", "Shipping our new Gno realm today!", "Like 1", "Reply 1", "Awesome work"} {
		if !strings.Contains(out, want) {
			t.Errorf("community feed render missing %q:\n%s", want, out)
		}
	}
}
