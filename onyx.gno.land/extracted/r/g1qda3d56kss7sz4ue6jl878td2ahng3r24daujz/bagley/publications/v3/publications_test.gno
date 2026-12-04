package publications

import (
	"gno.land/p/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/testkit/v3"
	"testing"
	"time"
)

func TestCuratorRevocationAndEpoch(cur realm, t *testing.T) {
	curator := testkit.TestAddress("curator")
	digest := "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	testing.SetRealm(testing.NewUserRealm(curator))
	deadline := time.Now().UnixMilli() + 3600000
	Authorize(cross(cur), digest, "publication-project", "Our launch", deadline, 0)
	testkit.True(t, CanPublish(digest, "publication-project", "Our launch", curator, deadline, 0))
	Revoke(cross(cur), digest)
	testkit.False(t, CanPublish(digest, "publication-project", "Our launch", curator, deadline, 0))
	Authorize(cross(cur), digest, "publication-project", "Our launch", deadline, 0)
	InvalidateAll(cross(cur))
	testkit.False(t, CanPublish(digest, "publication-project", "Our launch", curator, deadline, 0))
}
