package f7

import (
	"chain"
	"errors"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

const packPath = "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f7"

// guarded checks the caller: the fix players must write.
type guarded struct {
	owner address
	motto string
}

func (k *guarded) Motto() string { return k.motto }
func (k *guarded) SetMotto(cur realm, motto string) error {
	if cur.Previous().Address() != k.owner {
		return errors.New("only the owner")
	}
	k.motto = motto
	return nil
}

// open is the starter: no check.
type open struct{ motto string }

func (k *open) Motto() string { return k.motto }
func (k *open) SetMotto(cur realm, motto string) error {
	k.motto = motto
	return nil
}

// locked refuses everyone, the owner included.
type locked struct{ motto string }

func (k *locked) Motto() string                          { return k.motto }
func (k *locked) SetMotto(cur realm, motto string) error { return errors.New("no") }

func TestTrial(cur realm, t *testing.T) {
	owner := chain.PackageAddress(packPath)
	uassert.Equal(t, "", trial{}.Run(cross(cur), "g1hero", &guarded{owner: owner}))
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", &open{}), "an intruder realm changed the motto"))
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", &locked{}), "the owner ("))
}
