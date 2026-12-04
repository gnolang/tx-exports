package coordinator

import (
	"gno.land/p/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/testkit/v3"
	"gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/roles/v3"
	"testing"
	"time"
)

func TestConsentIsVersionBound(cur realm, t *testing.T) {
	sponsor := testkit.TestAddress("sponsor")
	owner := testkit.TestAddress("owner")
	curator := testkit.TestAddress("curator")
	testing.SetRealm(testing.NewUserRealm(owner))
	roles.RegisterProject(cross(cur), "version-project")
	testing.SetRealm(testing.NewUserRealm(sponsor))
	id := Create(cross(cur), "Build together", "Test agreement", sponsor, owner, curator, "version-project", "maintainer", 1000000, time.Now().UnixMilli()+3600000)
	old := agreements[id].digest
	Approve(cross(cur), id, old)
	Revise(cross(cur), id, "Changed terms", "Updated", "reviewer", 2000000, time.Now().UnixMilli()+7200000)
	a := agreements[id]
	testkit.False(t, a.approvals[sponsor])
	testkit.NotEqual(t, old, a.digest)
	testkit.AbortsWithMessage(t, cur, "terms changed; review the current version", func() { Approve(cross(cur), id, old) })
	testkit.AbortsWithMessage(t, cur, "approvals, deposit, or application state are not ready", func() { Execute(cross(cur), id, a.digest) })
}
func TestUnrelatedCallerCannotApprove(cur realm, t *testing.T) {
	sponsor := testkit.TestAddress("second-sponsor")
	owner := testkit.TestAddress("second-owner")
	curator := testkit.TestAddress("second-curator")
	testing.SetRealm(testing.NewUserRealm(owner))
	roles.RegisterProject(cross(cur), "second-project")
	testing.SetRealm(testing.NewUserRealm(sponsor))
	id := Create(cross(cur), "A pact", "", sponsor, owner, curator, "second-project", "member", 1, time.Now().UnixMilli()+3600000)
	testing.SetRealm(testing.NewUserRealm(testkit.TestAddress("outsider")))
	testkit.AbortsWithMessage(t, cur, "not a named approver", func() { Approve(cross(cur), id, agreements[id].digest) })
	testkit.AbortsWithMessage(t, cur, "only the sponsor", func() { Cancel(cross(cur), id) })
}
