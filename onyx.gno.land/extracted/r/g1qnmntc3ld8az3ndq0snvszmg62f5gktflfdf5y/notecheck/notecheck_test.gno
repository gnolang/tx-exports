package notecheck

import (
	"testing"

	"gno.land/p/nt/urequire/v0"
	crossnotes "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1"
)

func TestCheckMatchesCrossnotes(cur realm, t *testing.T) {
	id := "2098720099829973429"
	want := crossnotes.GetNote(id).Status.String()
	got := Check(cross(cur), id)
	urequire.Equal(t, want, got, "direct answer is the realm's status")
}
