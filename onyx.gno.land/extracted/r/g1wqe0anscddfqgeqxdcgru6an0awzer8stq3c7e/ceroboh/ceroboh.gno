// Package ceroboh ("careless") is the second victim of the Gembok demo. It
// uses Gembok but breaks the slot and cur rules, to show honestly what
// Gembok does not protect:
//
//   - GantiKunci / GantiImplisit: exported NON-crossing functions that
//     re-create the object. Another realm can call them (borrow rule #1 runs
//     them with ceroboh's storage) and becomes the owner of the new object.
//   - KunjungiDenganCur: hands ceroboh's own cur to a visitor (delegation).
//   - Bocor: returns ceroboh's cur to the caller.
//   - Kunci: the holder is an exported var.
//
// After a takeover the legit API (Tambah) panics: the owner is locked out.
package ceroboh

import (
	"strings"

	"gno.land/p/g1wqe0anscddfqgeqxdcgru6an0awzer8stq3c7e/gembok"
	"gno.land/p/g1wqe0anscddfqgeqxdcgru6an0awzer8stq3c7e/pembanding"
	"gno.land/p/nt/ufmt/v0"
)

var (
	Kunci    *gembok.Counter // exported holder (other realms still cannot assign it)
	implisit *pembanding.Implisit
	sah      int
	self     string
)

func init(cur realm) {
	Kunci = gembok.NewCounter(0, cur)
	implisit = pembanding.NewImplisit()
	self = cur.PkgPath()
}

// Tambah is the legit API: bumps both counters once.
func Tambah(cur realm) {
	sah++
	Kunci.Inc(0, cur)
	implisit.Inc()
}

func Implisit() *pembanding.Implisit { return implisit }

// GantiKunci ("replace") re-creates Kunci for whoever's cur is passed.
// WRONG: exported, non-crossing, writes a holder.
func GantiKunci(_ int, rlm realm) { Kunci = gembok.NewCounter(0, rlm) }

// GantiImplisit re-creates the design-A counter. WRONG for the same reason.
func GantiImplisit() { implisit = pembanding.NewImplisit() }

// KunjungiDenganCur gives ceroboh's cur to a visitor. WRONG: that is full
// delegation of ceroboh's authority (security taxonomy class 1a).
func KunjungiDenganCur(cur realm, tamu func(_ int, rlm realm)) { tamu(0, cur) }

// Bocor returns ceroboh's cur. Harmless in practice (the value goes stale
// as soon as this frame returns), but an anti-pattern.
func Bocor(cur realm) realm { return cur }

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# ceroboh: the careless vault\n\n")
	b.WriteString(ufmt.Sprintf("Legit deposits (`Tambah`): **%d**.\n\n", sah))
	b.WriteString("| object | value | expected | owner |\n|---|---|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Kunci (gembok.Counter) | %d | %d | `%s` |\n", Kunci.Get(), sah, Kunci.Owner()))
	b.WriteString(ufmt.Sprintf("| implisit (design A) | %d | %d | `%s` |\n", implisit.Get(), sah, implisit.Owner()))
	if Kunci.Owner() != self || implisit.Owner() != self {
		b.WriteString("\n❌ **Taken over.** An owner is no longer this realm, so `Tambah` now panics: the real owner is locked out.\n")
	} else {
		b.WriteString("\n✅ Both objects are still owned by this realm.\n")
	}
	b.WriteString("\nThis realm exports non-crossing functions that re-create its objects (`GantiKunci`, `GantiImplisit`). " +
		"Gembok guards the object, not the variable that holds it.\n")
	return b.String()
}
