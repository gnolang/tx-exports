package coordinator
import (
 "testing"
 "time"
 "gno.land/p/nt/testutils/v0"
 "gno.land/p/nt/uassert/v0"
 "gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/roles/v1"
)
func TestConsentIsVersionBound(cur realm,t *testing.T) {
 sponsor:=testutils.TestAddress("sponsor");owner:=testutils.TestAddress("owner");curator:=testutils.TestAddress("curator")
 testing.SetRealm(testing.NewUserRealm(owner));roles.RegisterProject(cross(cur),"version-project")
 testing.SetRealm(testing.NewUserRealm(sponsor))
 id:=Create(cross(cur),"Build together","Test agreement",sponsor,owner,curator,"version-project","maintainer",1000000,time.Now().UnixMilli()+3600000)
 old:=agreements[id].digest
 Approve(cross(cur),id,old)
 Revise(cross(cur),id,"Changed terms","Updated","reviewer",2000000,time.Now().UnixMilli()+7200000)
 a:=agreements[id]
 uassert.False(t,a.approvals[sponsor]);uassert.NotEqual(t,old,a.digest)
 uassert.AbortsWithMessage(t,cur,"terms changed; review the current version",func(){Approve(cross(cur),id,old)})
 uassert.AbortsWithMessage(t,cur,"approvals, deposit, or application state are not ready",func(){Execute(cross(cur),id,a.digest)})
}
func TestUnrelatedCallerCannotApprove(cur realm,t *testing.T) {
 sponsor:=testutils.TestAddress("second-sponsor");owner:=testutils.TestAddress("second-owner");curator:=testutils.TestAddress("second-curator")
 testing.SetRealm(testing.NewUserRealm(owner));roles.RegisterProject(cross(cur),"second-project")
 testing.SetRealm(testing.NewUserRealm(sponsor));id:=Create(cross(cur),"A pact","",sponsor,owner,curator,"second-project","member",1,time.Now().UnixMilli()+3600000)
 testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("outsider")))
 uassert.AbortsWithMessage(t,cur,"not a named approver",func(){Approve(cross(cur),id,agreements[id].digest)})
 uassert.AbortsWithMessage(t,cur,"only the sponsor",func(){Cancel(cross(cur),id)})
}
