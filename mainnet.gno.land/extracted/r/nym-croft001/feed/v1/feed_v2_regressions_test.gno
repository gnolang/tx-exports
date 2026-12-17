package feed

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestFeedV2_R06_DeleteReplyUsesStableID(cur realm, t *testing.T) {
	owner := testutils.TestAddress("v2-r06-owner")
	userA := testutils.TestAddress("v2-r06-userA")
	userB := testutils.TestAddress("v2-r06-userB")

	testing.SetRealm(testing.NewUserRealm(owner))
	PostPage(cross(cur), "r06page", "Hello world")
	seq := uint64(1)

	testing.SetRealm(testing.NewUserRealm(userA))
	Reply(cross(cur), owner, "r06page", seq, "Reply zero")
	testing.SetRealm(testing.NewUserRealm(userB))
	Reply(cross(cur), owner, "r06page", seq, "Reply one")
	testing.SetRealm(testing.NewUserRealm(userA))
	Reply(cross(cur), owner, "r06page", seq, "Reply two")

	// userA deletes reply ID 0; reply ID 1 and ID 2 must keep their stable IDs!
	DeleteReply(cross(cur), owner, "r06page", seq, 0)

	// Owner deletes reply ID 2 (NOT index 2, which would have panicked or deleted wrong item).
	testing.SetRealm(testing.NewUserRealm(owner))
	DeleteReply(cross(cur), owner, "r06page", seq, 2)

	p := getPost(owner, "r06page", seq)
	if len(p.Replies) != 1 || p.Replies[0].ID != 1 || p.Replies[0].Msg != "Reply one" {
		t.Fatalf("R-06: expected only reply ID 1 ('Reply one') to remain, got %+v", p.Replies)
	}

	// Re-deleting ID 0 must abort with "reply not found".
	if revive(func() {
		DeleteReply(cross(cur), owner, "r06page", seq, 0)
	}) == nil {
		t.Fatalf("R-06: deleting already-deleted reply ID 0 must abort")
	}
}
