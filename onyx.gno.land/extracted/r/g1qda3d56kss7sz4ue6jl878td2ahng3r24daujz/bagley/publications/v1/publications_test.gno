package publications
import (
 "testing"
 "time"
 "gno.land/p/nt/testutils/v0"
 "gno.land/p/nt/uassert/v0"
)
func TestCuratorRevocationAndEpoch(cur realm,t *testing.T) {
 curator:=testutils.TestAddress("curator");digest:="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
 testing.SetRealm(testing.NewUserRealm(curator));deadline:=time.Now().UnixMilli()+3600000
 Authorize(cross(cur),digest,"publication-project","Our launch",deadline,0)
 uassert.True(t,CanPublish(digest,"publication-project","Our launch",curator,deadline,0))
 Revoke(cross(cur),digest);uassert.False(t,CanPublish(digest,"publication-project","Our launch",curator,deadline,0))
 Authorize(cross(cur),digest,"publication-project","Our launch",deadline,0)
 InvalidateAll(cross(cur));uassert.False(t,CanPublish(digest,"publication-project","Our launch",curator,deadline,0))
}
