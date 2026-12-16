package p2

import (
	"errors"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
)

// good is the reference solution.
type good struct{ entries *avl.Tree }

func newGood() *good { return &good{entries: avl.NewTree()} }

func (b *good) Count() int { return b.entries.Size() }

func (b *good) Sign(cur realm, msg string) error {
	if strings.TrimSpace(msg) == "" || len(msg) > 140 {
		return errors.New("bad message")
	}
	b.entries.Set(cur.Previous().Address().String(), msg)
	return nil
}

func (b *good) Page(path string) string {
	out := "# Guestbook\n\n"
	b.entries.Iterate("", "", func(k string, v any) bool {
		out += "- " + k + ": " + v.(string) + "\n"
		return false
	})
	return out
}

// shared keys every entry by the tx signer: all callers collide.
type shared struct{ *good }

func (b shared) Sign(cur realm, msg string) error {
	if strings.TrimSpace(msg) == "" || len(msg) > 140 {
		return errors.New("bad message")
	}
	b.entries.Set("everyone", msg)
	return nil
}

// lax accepts any message.
type lax struct{ *good }

func (b lax) Sign(cur realm, msg string) error {
	b.entries.Set(cur.Previous().Address().String(), msg)
	return nil
}

// plain renders without the heading.
type plain struct{ *good }

func (b plain) Page(path string) string { return strings.TrimPrefix(b.good.Page(path), "# Guestbook\n") }

func TestTrial(cur realm, t *testing.T) {
	uassert.Equal(t, "", trial{}.Run(cross(cur), "g1hero", newGood()))
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", shared{newGood()}), "step 2: two different callers"))
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", lax{newGood()}), "step 3:"))
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", plain{newGood()}), "step 4: the first line"))
}

// A book that already has entries can still pass.
func TestTrialOnUsedBook(cur realm, t *testing.T) {
	b := newGood()
	b.entries.Set("g1someone", "hi")
	uassert.Equal(t, "", trial{}.Run(cross(cur), "g1hero", b))
}
