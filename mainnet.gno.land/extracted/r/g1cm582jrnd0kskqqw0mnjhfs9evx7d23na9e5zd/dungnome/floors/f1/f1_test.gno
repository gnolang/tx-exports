package f1

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"
)

type good struct{}

func (good) Greet(n string) string { return "Hello, " + n + "!" }

type rude struct{}

func (rude) Greet(n string) string { return "Hi " + n }

type stranger struct{}

func TestRegistered(t *testing.T) {
	uassert.True(t, strings.Contains(strings.Join(dungnome.FloorIDs(), " "), "f1"))
}

func TestTrial(cur realm, t *testing.T) {
	uassert.Equal(t, "", trial{}.Run(cross(cur), "g1hero", good{}))
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", rude{}), "Greet("))
	uassert.Equal(t, "solution does not implement Greeter", trial{}.Run(cross(cur), "g1hero", stranger{}))
}
