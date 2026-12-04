package realmledger

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestCountAndFind(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, 0, Count())
	uassert.Equal(t, 0, Find(alice, "tool"))
	first := Register(cross(cur), "tool")
	testing.SetRealm(testing.NewUserRealm(bob))
	second := Register(cross(cur), "tool")
	uassert.Equal(t, 2, Count())
	uassert.Equal(t, first, Find(alice, "tool"))
	uassert.Equal(t, second, Find(bob, "tool"))
	uassert.Equal(t, 0, Find(alice, "other"))
	uassert.Equal(t, 0, Find(bob, "Tool"))
}

func TestLatest(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "versions")
	version, realmPath := Latest(id)
	uassert.Equal(t, "", version)
	uassert.Equal(t, "", realmPath)
	Publish(cross(cur), id, "v1", "gno.land/r/example/one", okSource, "first")
	Publish(cross(cur), id, "v2", "gno.land/r/example/two", okSource, "second")
	version, realmPath = Latest(id)
	uassert.Equal(t, "v2", version)
	uassert.Equal(t, "gno.land/r/example/two", realmPath)
	uassert.PanicsWithMessage(t, cur, "unknown project ID", func() { Latest(id + 1) })
	uassert.PanicsWithMessage(t, cur, "unknown project ID", func() { Latest(0) })
}

func TestStatus(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	old := Register(cross(cur), "old")
	next := Register(cross(cur), "new")
	retired, successor := Status(old)
	uassert.False(t, retired, "active project")
	uassert.Equal(t, 0, successor)
	Retire(cross(cur), old)
	retired, successor = Status(old)
	uassert.True(t, retired, "retired project")
	uassert.Equal(t, 0, successor)
	Replace(cross(cur), old, next)
	retired, successor = Status(old)
	uassert.True(t, retired, "still retired")
	uassert.Equal(t, next, successor)
	retired, successor = Status(next)
	uassert.False(t, retired, "successor is active")
	uassert.Equal(t, 0, successor)
	uassert.PanicsWithMessage(t, cur, "unknown project ID", func() { Status(99) })
}
