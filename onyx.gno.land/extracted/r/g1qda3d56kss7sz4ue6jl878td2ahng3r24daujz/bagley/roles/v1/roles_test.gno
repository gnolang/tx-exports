package roles
import (
 "testing"
 "time"
 "gno.land/p/nt/testutils/v0"
 "gno.land/p/nt/uassert/v0"
)
func TestLocalOwnerAndStateVersion(cur realm,t *testing.T) {
 owner:=testutils.TestAddress("owner");member:=testutils.TestAddress("member");digest:="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
 testing.SetRealm(testing.NewUserRealm(owner));RegisterProject(cross(cur),"permission-project")
 deadline:=time.Now().UnixMilli()+3600000
 Authorize(cross(cur),digest,"permission-project",member,"maintainer",deadline,1)
 uassert.True(t,CanGrant(digest,"permission-project",owner,member,"maintainer",deadline,1,"gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/coordinator/v1"))
 SetRole(cross(cur),"permission-project",member,"member")
 uassert.False(t,CanGrant(digest,"permission-project",owner,member,"maintainer",deadline,1,"gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/coordinator/v1"))
 testing.SetRealm(testing.NewUserRealm(member))
 uassert.AbortsWithMessage(t,cur,"only the project owner",func(){Authorize(cross(cur),digest,"permission-project",member,"maintainer",deadline,2)})
}
