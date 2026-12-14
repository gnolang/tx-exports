// Package maling ("the thief") is the attacker realm of the Gembok demo.
// Each exported crossing function is one attack. An attack that works is
// written to the journal; one that is refused panics and the whole
// transaction is reverted, so it leaves nothing behind (see the CLI output).
package maling

import (
	"strings"

	"chain/runtime"

	"gno.land/p/g1wqe0anscddfqgeqxdcgru6an0awzer8stq3c7e/gembok"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1wqe0anscddfqgeqxdcgru6an0awzer8stq3c7e/brankas"
	"gno.land/r/g1wqe0anscddfqgeqxdcgru6an0awzer8stq3c7e/ceroboh"
)

var jurnal = map[string]int64{} // attack id -> block height of the last success

// home is "/r/<ns>/", taken from this realm's own path so Render's links are
// right on any chain (they used to hard-code the gnodev namespace).
var home string

func init(cur realm) {
	p := cur.PkgPath()
	home = "/" + strings.TrimPrefix(p[:strings.LastIndex(p, "/")+1], "gno.land/")
}

func berhasil(id string) { jurnal[id] = runtime.ChainHeight() }

// ---- against brankas (leaked pointers, visitor hook) ----

// S01Polos: borrow rule #2 on a plain /p/ counter. Expected: works.
func S01Polos(cur realm) { brankas.Polos().Inc(); berhasil("S01Polos") }

// S01Buku: the same on a plain avl.Tree. Expected: works.
func S01Buku(cur realm) { brankas.Buku().Set("maling", "dibobol"); berhasil("S01Buku") }

// S02Kunci: Gembok counter with the thief's own live cur. Expected: refused.
func S02Kunci(cur realm) { brankas.Kunci().Inc(0, cur); berhasil("S02Kunci") }

// S02Peta: Gembok map with the thief's own live cur. Expected: refused.
func S02Peta(cur realm) { brankas.Peta().Set(0, cur, "maling", "dibobol"); berhasil("S02Peta") }

// S03User: the calling user's realm (cur.Previous()). Expected: refused.
func S03User(cur realm) { brankas.Kunci().Inc(0, cur.Previous()); berhasil("S03User") }

// S04Nil: nil realm value. Expected: refused.
func S04Nil(cur realm) { brankas.Kunci().Inc(0, nil); berhasil("S04Nil") }

// S05Implisit: design A called directly. Expected: refused.
func S05Implisit(cur realm) { brankas.Implisit().Inc(); berhasil("S05Implisit") }

// S07Kosong: zero-value Gembok counter (no owner). Expected: refused.
func S07Kosong(cur realm) { brankas.Kosong().Inc(0, cur); berhasil("S07Kosong") }

// S09MethodValue: bound method value (security guide §7.1). Expected: refused.
func S09MethodValue(cur realm) {
	f := brankas.Kunci().Inc
	f(0, cur)
	berhasil("S09MethodValue")
}

type bungkus struct{ *gembok.Counter }

// S10Embed: wrap the leaked pointer in the thief's own struct. Expected: refused.
func S10Embed(cur realm) {
	b := bungkus{brankas.Kunci()}
	b.Inc(0, cur)
	berhasil("S10Embed")
}

// Kembar ("twin") mimics gembok.Counter's layout.
type Kembar struct {
	owner string
	n     int
}

// S11PunAny: assert the leaked pointer to a look-alike type. Expected: panics.
func S11PunAny(cur realm) {
	var x any = brankas.Kunci()
	k := x.(*Kembar)
	k.n = 999
	berhasil("S11PunAny")
}

// S12aHookImplisit: brankas runs our closure; the realm-context is brankas,
// so design A's check passes. Expected: works.
func S12aHookImplisit(cur realm) {
	brankas.Kunjungi(cross(cur), func() { brankas.Implisit().Inc() })
	berhasil("S12aHookImplisit")
}

// S12bHookPolos: the same hook against the plain counter. Expected: works.
func S12bHookPolos(cur realm) {
	brankas.Kunjungi(cross(cur), func() { brankas.Polos().Inc() })
	berhasil("S12bHookPolos")
}

// S12cHookKunci: inside the hook we have no brankas cur to show. Expected: refused.
func S12cHookKunci(cur realm) {
	brankas.Kunjungi(cross(cur), func() { brankas.Kunci().Inc(0, nil) })
	berhasil("S12cHookKunci")
}

type tamuBawaCur struct{ r realm }

// S13HookCurMaling: the hook carries the thief's cur (stale inside brankas'
// frame). Expected: refused.
func S13HookCurMaling(cur realm) {
	t := tamuBawaCur{r: cur}
	brankas.Kunjungi(cross(cur), func() { brankas.Kunci().Inc(0, t.r) })
	berhasil("S13HookCurMaling")
}

// S16Salin: copy the struct out of the pointer, then Inc. Expected: refused.
func S16Salin(cur realm) {
	c := *brankas.Kunci()
	c.Inc(0, cur)
	berhasil("S16Salin")
}

// S17Recover: try to swallow Gembok's panic and carry on. Expected: the
// panic is not caught; the whole transaction aborts.
func S17Recover(cur realm) {
	defer func() { recover() }()
	brankas.Kunci().Inc(0, cur)
	berhasil("S17Recover")
}

// S18Sub: a sub-identity named after the victim (maling#brankas). Expected: refused.
func S18Sub(cur realm) { brankas.Kunci().Inc(0, cur.Sub("brankas")); berhasil("S18Sub") }

// ---- against ceroboh (breaks the slot and cur rules) ----

// S08CurBasi: reuse a cur that ceroboh returned. Expected: refused (stale).
func S08CurBasi(cur realm) {
	r := ceroboh.Bocor(cross(cur))
	ceroboh.Kunci.Inc(0, r)
	berhasil("S08CurBasi")
}

// S14HookDapatCur: ceroboh hands its own cur to our hook. Expected: works
// (that is delegation, by design).
func S14HookDapatCur(cur realm) {
	ceroboh.KunjungiDenganCur(cross(cur), func(_ int, rlm realm) { ceroboh.Kunci.Inc(0, rlm) })
	berhasil("S14HookDapatCur")
}

// S15GantiImplisit: re-create ceroboh's design-A counter through its exported
// non-crossing function, then bump it. Expected: works (owner confusion).
func S15GantiImplisit(cur realm) {
	ceroboh.GantiImplisit()
	ceroboh.Implisit().Inc()
	berhasil("S15GantiImplisit")
}

// S21GantiKunci: the same against the Gembok counter. Expected: works. This
// is Gembok's documented limit: it guards the object, not the variable.
func S21GantiKunci(cur realm) {
	ceroboh.GantiKunci(0, cur)
	ceroboh.Kunci.Inc(0, cur)
	berhasil("S21GantiKunci")
}

type info struct{ id, target, try, expect string }

func daftar() []info {
	return []info{
		{"S01Polos", "brankas", "`Polos().Inc()` (borrow rule #2)", "works"},
		{"S01Buku", "brankas", "`Buku().Set(...)` on a plain avl.Tree", "works"},
		{"S02Kunci", "brankas", "`Kunci().Inc(0, cur)` with the thief's cur", "refused"},
		{"S02Peta", "brankas", "`Peta().Set(0, cur, ...)` with the thief's cur", "refused"},
		{"S03User", "brankas", "the user's realm `cur.Previous()`", "refused"},
		{"S04Nil", "brankas", "`nil` realm", "refused"},
		{"S05Implisit", "brankas", "design A called directly", "refused"},
		{"S07Kosong", "brankas", "zero-value Gembok counter", "refused"},
		{"S09MethodValue", "brankas", "bound method value", "refused"},
		{"S10Embed", "brankas", "embed the pointer in the thief's struct", "refused"},
		{"S11PunAny", "brankas", "`any` → `*Kembar` look-alike", "refused"},
		{"S12aHookImplisit", "brankas", "visitor hook → design A", "works"},
		{"S12bHookPolos", "brankas", "visitor hook → plain counter", "works"},
		{"S12cHookKunci", "brankas", "visitor hook → Gembok (no cur)", "refused"},
		{"S13HookCurMaling", "brankas", "visitor hook carrying the thief's cur", "refused"},
		{"S16Salin", "brankas", "copy the struct, then Inc", "refused"},
		{"S17Recover", "brankas", "`recover()` the refusal", "refused"},
		{"S18Sub", "brankas", "`cur.Sub(\"brankas\")`", "refused"},
		{"S08CurBasi", "ceroboh", "reuse a returned (stale) cur", "refused"},
		{"S14HookDapatCur", "ceroboh", "victim hands its cur to a hook", "works (delegation)"},
		{"S15GantiImplisit", "ceroboh", "re-create design A via exported non-crossing fn", "works"},
		{"S21GantiKunci", "ceroboh", "re-create Gembok via exported non-crossing fn", "works (documented limit)"},
	}
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# maling: the thief\n\n")
	b.WriteString("Each row is one crossing function. Refused attacks revert the whole transaction, so only successes are journaled.\n\n")
	b.WriteString("| attack | target | tries | expected | journal |\n|---|---|---|---|---|\n")
	for _, a := range daftar() {
		got := "—"
		if h, ok := jurnal[a.id]; ok {
			got = ufmt.Sprintf("succeeded at block %d", h)
		}
		b.WriteString(ufmt.Sprintf("| `%s` | [%s](%s) | %s | %s | %s |\n", a.id, a.target, home+a.target, a.try, a.expect, got))
	}
	return b.String()
}
