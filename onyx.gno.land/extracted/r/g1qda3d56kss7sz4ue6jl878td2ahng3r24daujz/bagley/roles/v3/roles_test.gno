package roles

import (
	"gno.land/p/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/testkit/v3"
	"testing"
	"time"
)

func TestLocalOwnerAndStateVersion(cur realm, t *testing.T) {
	owner := testkit.TestAddress("owner")
	member := testkit.TestAddress("member")
	digest := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	testing.SetRealm(testing.NewUserRealm(owner))
	RegisterProject(cross(cur), "permission-project")
	deadline := time.Now().UnixMilli() + 3600000
	Authorize(cross(cur), digest, "permission-project", member, "maintainer", deadline, 1)
	testkit.True(t, CanGrant(digest, "permission-project", owner, member, "maintainer", deadline, 1, "gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/coordinator/v3"))
	SetRole(cross(cur), "permission-project", member, "member")
	testkit.False(t, CanGrant(digest, "permission-project", owner, member, "maintainer", deadline, 1, "gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/coordinator/v3"))
	testing.SetRealm(testing.NewUserRealm(member))
	testkit.AbortsWithMessage(t, cur, "only the project owner", func() { Authorize(cross(cur), digest, "permission-project", member, "maintainer", deadline, 2) })
}
