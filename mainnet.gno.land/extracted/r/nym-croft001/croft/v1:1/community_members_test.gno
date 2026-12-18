package croft

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/nym-croft001/feed/v1"
)

func TestAddAndRemoveCommunityMemberByUsername(cur realm, t *testing.T) {
	owner := testutils.TestAddress("comm-owner-u1")
	member := testutils.TestAddress("comm-member-u1")

	// Member sets a Croft username (no r/sys/users required).
	testing.SetOriginCaller(member)
	testing.SetRealm(testing.NewUserRealm(member))
	SetUsername(cross(cur), "AgentBot")

	// Owner publishes a community page with a feed.
	testing.SetOriginCaller(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	PublishCroftfile(cross(cur), "agent-guild", "title: Agent Guild\ntype: community\ntheme: moss\nwidget: feed\n")

	// Rendered page and :edit page both expose + Add member button wired to AddCommunityMember.
	if out := Render("agent-guild"); !strings.Contains(out, "AddCommunityMember") || !strings.Contains(out, "+ Add member") {
		t.Fatalf("expected + Add member button on community page:\n%s", out)
	}
	if editOut := Render("edit:agent-guild"); !strings.Contains(editOut, "AddCommunityMember") || !strings.Contains(editOut, "RemoveCommunityMember") {
		t.Fatalf("expected member management buttons on :edit page:\n%s", editOut)
	}

	// Owner adds member by username with leading '@' (case-insensitive).
	AddCommunityMember(cross(cur), "agent-guild", "@agentbot")

	// Member can now post to the community feed.
	testing.SetOriginCaller(member)
	testing.SetRealm(testing.NewUserRealm(member))
	feed.PostAsMember(cross(cur), owner, "agent-guild", "Hello from AgentBot!")
	if out := Render("agent-guild"); !strings.Contains(out, "Hello from AgentBot!") {
		t.Fatalf("expected member post to render on community page:\n%s", out)
	}

	// Owner removes member by plain username; subsequent post must abort.
	testing.SetOriginCaller(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	RemoveCommunityMember(cross(cur), "agent-guild", "AgentBot")

	testing.SetOriginCaller(member)
	testing.SetRealm(testing.NewUserRealm(member))
	ex := revive(func() {
		feed.PostAsMember(cross(cur), owner, "agent-guild", "Should fail after removal")
	})
	if ex == nil {
		t.Fatalf("expected PostAsMember to abort after RemoveCommunityMember")
	}
}
