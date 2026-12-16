package sealbox

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var alice = testutils.TestAddress("alice")

const minAmt = int64(100000)

func TestSealTopUpOpen(t *testing.T) {
	l := NewLedger(minAmt)
	id, err := l.Seal(alice, 500000, "  happy birthday  ", 0, 10)
	urequire.NoError(t, err)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, int64(500000), l.Total())

	b, ok := l.Get(id)
	uassert.True(t, ok)
	uassert.Equal(t, "happy birthday", b.Note, "note is trimmed")
	uassert.Equal(t, alice, b.Sealer)
	uassert.Equal(t, int64(10), b.SealedAt)

	amt, err := l.TopUp(id, 250000)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(750000), amt)
	uassert.Equal(t, int64(750000), l.Total())

	out, err := l.Open(id, 11)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(750000), out)
	uassert.Equal(t, int64(0), l.Total())
	uassert.Equal(t, 0, l.Live())
	uassert.Equal(t, 1, l.Opened())

	_, err = l.Open(id, 12)
	uassert.ErrorIs(t, err, ErrUnknownBox, "a second open finds nothing")
	_, err = l.TopUp(id, 1)
	uassert.ErrorIs(t, err, ErrUnknownBox, "an opened box cannot be topped up")
}

func TestSealRefusals(t *testing.T) {
	l := NewLedger(minAmt)
	_, err := l.Seal(alice, minAmt-1, "", 0, 1)
	uassert.ErrorIs(t, err, ErrBelowMinimum)
	_, err = l.Seal(alice, 0, "", 0, 1)
	uassert.ErrorIs(t, err, ErrBelowMinimum)
	_, err = l.Seal(alice, minAmt, strings.Repeat("é", 141), 0, 1)
	uassert.ErrorIs(t, err, ErrNoteTooLong)
	_, err = l.Seal(alice, minAmt, "", -1, 1)
	uassert.ErrorIs(t, err, ErrBadNotBefore)
	_, err = l.Seal(address("nope"), minAmt, "", 0, 1)
	uassert.ErrorIs(t, err, ErrInvalidSealer)

	_, err = l.Seal(alice, minAmt, strings.Repeat("é", 140), 0, 1)
	uassert.NoError(t, err, "140 characters is allowed even when multi-byte")
	uassert.Equal(t, 1, l.Live(), "failed seals leave nothing behind")
}

func TestTopUpRefusals(t *testing.T) {
	l := NewLedger(minAmt)
	id, _ := l.Seal(alice, minAmt, "", 0, 1)
	_, err := l.TopUp(id, 0)
	uassert.ErrorIs(t, err, ErrZeroAmount)
	_, err = l.TopUp(id, -5)
	uassert.ErrorIs(t, err, ErrZeroAmount)
	_, err = l.TopUp(99, 5)
	uassert.ErrorIs(t, err, ErrUnknownBox)
}

func TestOverflow(t *testing.T) {
	l := NewLedger(1)
	const maxInt64 = int64(9223372036854775807)
	id, err := l.Seal(alice, maxInt64-10, "", 0, 1)
	urequire.NoError(t, err)
	_, err = l.TopUp(id, 11)
	uassert.ErrorIs(t, err, ErrOverflow)
	_, err = l.Seal(alice, 11, "", 0, 1)
	uassert.ErrorIs(t, err, ErrOverflow, "running total is checked too")
	b, _ := l.Get(id)
	uassert.Equal(t, maxInt64-10, b.Amount, "refused top-up changes nothing")
	uassert.Equal(t, maxInt64-10, l.Total())
}

func TestNotBefore(t *testing.T) {
	l := NewLedger(minAmt)
	id, _ := l.Seal(alice, minAmt, "", 50, 10)
	_, err := l.Open(id, 49)
	uassert.ErrorIs(t, err, ErrTooEarly)
	uassert.Equal(t, 1, l.Live(), "a refused open keeps the box")
	amt, err := l.Open(id, 50)
	uassert.NoError(t, err)
	uassert.Equal(t, minAmt, amt)
}

func TestIterateNewest(t *testing.T) {
	l := NewLedger(minAmt)
	for i := 0; i < 12; i++ {
		l.Seal(alice, minAmt, "", 0, 1)
	}
	l.Open(11, 2)
	var ids []uint64
	l.IterateNewest(func(b Box) bool {
		ids = append(ids, b.ID)
		return len(ids) == 3
	})
	uassert.Equal(t, 3, len(ids))
	uassert.Equal(t, uint64(12), ids[0], "ids sort numerically, not as text")
	uassert.Equal(t, uint64(10), ids[1], "opened boxes are skipped")
	uassert.Equal(t, uint64(9), ids[2])
	uassert.Equal(t, uint64(12), l.LastID())
}
