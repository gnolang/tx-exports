package milestone

import (
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var t0 = time.Date(2026, time.December, 21, 12, 0, 0, 0, time.UTC)

func TestAdd(t *testing.T) {
	r := New()
	alice := testutils.TestAddress("alice")

	c, err := r.Add(alice, 42, t0, "hello")
	urequire.NoError(t, err)
	uassert.Equal(t, 1, c.Serial)
	uassert.Equal(t, alice.String(), c.Addr.String())
	uassert.Equal(t, int64(42), c.Height)
	uassert.Equal(t, "hello", c.Note)
	uassert.True(t, r.Has(alice))
	uassert.Equal(t, 1, r.Size())

	got, ok := r.Get(alice)
	uassert.True(t, ok)
	uassert.Equal(t, 1, got.Serial)
	uassert.True(t, got.Time.Equal(t0))
}

func TestAdd_SerialsFollowClaimOrder(t *testing.T) {
	r := New()
	names := []string{"ada", "bayo", "chidi", "dami"}
	for i, name := range names {
		c, err := r.Add(testutils.TestAddress(name), int64(100+i), t0, "")
		urequire.NoError(t, err)
		uassert.Equal(t, i+1, c.Serial)
	}
	for i, name := range names {
		c, ok := r.BySerial(i + 1)
		uassert.True(t, ok)
		uassert.Equal(t, testutils.TestAddress(name).String(), c.Addr.String())
	}
}

func TestAdd_Twice(t *testing.T) {
	r := New()
	bob := testutils.TestAddress("bob")
	_, err := r.Add(bob, 1, t0, "")
	urequire.NoError(t, err)

	_, err = r.Add(bob, 2, t0, "again")
	uassert.ErrorIs(t, err, ErrAlreadyClaimed)
	uassert.Equal(t, 1, r.Size())

	c, _ := r.Get(bob)
	uassert.Equal(t, "", c.Note, "the first claim must stay unchanged")
}

func TestAdd_InvalidAddress(t *testing.T) {
	r := New()
	_, err := r.Add(address(""), 1, t0, "")
	uassert.ErrorIs(t, err, ErrInvalidAddress)
	_, err = r.Add(address("g1notanaddress"), 1, t0, "")
	uassert.ErrorIs(t, err, ErrInvalidAddress)
	uassert.Equal(t, 0, r.Size())
}

func TestGet_Missing(t *testing.T) {
	r := New()
	_, ok := r.Get(testutils.TestAddress("nobody"))
	uassert.False(t, ok)
	_, ok = r.BySerial(0)
	uassert.False(t, ok)
	_, ok = r.BySerial(1)
	uassert.False(t, ok)
}

func TestLatest_Paging(t *testing.T) {
	r := New()
	for i := 1; i <= 25; i++ {
		_, err := r.Add(testutils.TestAddress("user"+serialKey(i)), int64(i), t0, "")
		urequire.NoError(t, err)
	}

	first := r.Latest(0, 10)
	uassert.Equal(t, 10, len(first))
	uassert.Equal(t, 25, first[0].Serial, "newest first")
	uassert.Equal(t, 16, first[9].Serial)

	last := r.Latest(20, 10)
	uassert.Equal(t, 5, len(last), "the last page holds what is left")
	uassert.Equal(t, 5, last[0].Serial)
	uassert.Equal(t, 1, last[4].Serial)

	uassert.Equal(t, 0, len(r.Latest(25, 10)), "past the end")
	uassert.Equal(t, 0, len(r.Latest(-1, 10)), "negative offset")
	uassert.Equal(t, 0, len(r.Latest(0, 0)), "empty page")
	uassert.Equal(t, 3, r.Pages(10))
	uassert.Equal(t, 0, r.Pages(0))
}

func TestLatest_ReturnsCopies(t *testing.T) {
	r := New()
	carol := testutils.TestAddress("carol")
	_, err := r.Add(carol, 7, t0, "original")
	urequire.NoError(t, err)

	page := r.Latest(0, 1)
	page[0].Note = "changed"

	c, _ := r.Get(carol)
	uassert.Equal(t, "original", c.Note)
}

func TestSerialKey(t *testing.T) {
	uassert.Equal(t, "0000000001", serialKey(1))
	uassert.Equal(t, "0000000100", serialKey(100))
	uassert.True(t, serialKey(9) < serialKey(10), "keys sort in number order")
}
