package f4

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"
)

type good struct{}

func (good) Announce(msg string) string { return dungnome.Seal(msg) }

type echo struct{}

func (echo) Announce(msg string) string { return msg }

func TestTrial(cur realm, t *testing.T) {
	uassert.Equal(t, "", trial{}.Run(cross(cur), "g1hero", good{}))
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", echo{}), "Announce("))
}
