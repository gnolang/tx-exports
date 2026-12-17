package feed

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
)

func TestEditPostWindowAndDeletePost(cur realm, t *testing.T) {
	owner := testutils.TestAddress("feed-edit-owner")
	member := testutils.TestAddress("feed-edit-member")
	stranger := testutils.TestAddress("feed-edit-stranger")

	// Enable community mode and add member.
	testing.SetOriginCaller(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	SetCommunityMode(cross(cur), "guild", true, false)
	AddMember(cross(cur), "guild", member)

	// Member posts an update.
	testing.SetOriginCaller(member)
	testing.SetRealm(testing.NewUserRealm(member))
	PostAsMember(cross(cur), owner, "guild", "Initial update")

	// Within 15 minutes: Edit button renders and author can edit.
	w := Widget()
	ctx := croftkit.RenderCtx{Owner: owner, PageID: "guild", PageType: croftkit.PageTypeCommunity}
	if out := w.Render(ctx); !strings.Contains(out, "EditPost") || !strings.Contains(out, "DeletePost") {
		t.Fatalf("expected EditPost and DeletePost buttons:\n%s", out)
	}

	// Non-author (even page owner) cannot edit another member's post.
	testing.SetOriginCaller(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	if ex := revive(func() { EditPost(cross(cur), owner, "guild", 1, "Hijack") }); ex == nil {
		t.Fatalf("expected non-author EditPost to abort")
	}

	// Author edits within 15-minute window -> succeeds and shows edited marker.
	testing.SetOriginCaller(member)
	testing.SetRealm(testing.NewUserRealm(member))
	EditPost(cross(cur), owner, "guild", 1, "Updated within 15 mins")
	if out := w.Render(ctx); !strings.Contains(out, "Updated within 15 mins") || !strings.Contains(out, "edited") {
		t.Fatalf("expected updated text and edited marker:\n%s", out)
	}

	// Simulate > 15 minutes elapsed by backdating CreatedAt by 15m + 1s.
	p := getPost(owner, "guild", 1)
	p.CreatedAt -= EditWindowSeconds + 1

	// After 15 minutes: Edit button disappears and EditPost aborts.
	if out := w.Render(ctx); strings.Contains(out, "EditPost") {
		t.Fatalf("expected EditPost button hidden after 15-minute window:\n%s", out)
	}
	if ex := revive(func() { EditPost(cross(cur), owner, "guild", 1, "Too late") }); ex == nil {
		t.Fatalf("expected EditPost after 15 minutes to abort")
	}

	// Stranger cannot delete the post.
	testing.SetOriginCaller(stranger)
	testing.SetRealm(testing.NewUserRealm(stranger))
	if ex := revive(func() { DeletePost(cross(cur), owner, "guild", 1) }); ex == nil {
		t.Fatalf("expected stranger DeletePost to abort")
	}

	// Page owner can delete a member's post (moderation).
	testing.SetOriginCaller(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	DeletePost(cross(cur), owner, "guild", 1)
	if PostCountPage(owner, "guild") != 0 {
		t.Fatalf("expected post count 0 after owner DeletePost, got %d", PostCountPage(owner, "guild"))
	}

	// Member posts again and deletes their own post.
	testing.SetOriginCaller(member)
	testing.SetRealm(testing.NewUserRealm(member))
	PostAsMember(cross(cur), owner, "guild", "Self-deleted post")
	DeletePost(cross(cur), owner, "guild", 2)
	if PostCountPage(owner, "guild") != 0 {
		t.Fatalf("expected post count 0 after author DeletePost, got %d", PostCountPage(owner, "guild"))
	}
}
