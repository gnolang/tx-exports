// Package brankas ("the vault") is the victim realm of the Gembok demo.
//
// It keeps five objects side by side and bumps all of them on every legit
// deposit (Tambah), so anything that does not match the deposit count was
// changed from outside:
//
//	polos     *pembanding.Polos     plain /p/ counter, no guard
//	implisit  *pembanding.Implisit  design A, guards with unsafe.CurrentRealm()
//	kunci     *gembok.Counter       design B (Gembok)
//	buku      *avl.Tree             plain /p/ map, no guard
//	peta      *peta.Map             design B (Gembok, gembok/peta)
//
// Holders follow the slot rules (unexported vars, writes only in crossing
// functions, no exported reset). On purpose, it also makes two mistakes that
// gno-security-guide.md warns about, to show which objects fail closed:
//
//   - MISTAKE 1 (§5.1, §5.1a): exported getters return pointers to the objects.
//   - MISTAKE 2 (§5.3): Kunjungi runs a caller-supplied function while brankas
//     holds its own authority.
package brankas

import (
	"strings"

	"gno.land/p/g1wqe0anscddfqgeqxdcgru6an0awzer8stq3c7e/gembok"
	"gno.land/p/g1wqe0anscddfqgeqxdcgru6an0awzer8stq3c7e/gembok/peta"
	"gno.land/p/g1wqe0anscddfqgeqxdcgru6an0awzer8stq3c7e/pembanding"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

var (
	polos     *pembanding.Polos
	implisit  *pembanding.Implisit
	kunci     *gembok.Counter
	buku      *avl.Tree
	petaKunci *peta.Map
	kosong    gembok.Counter // zero value: no owner, refuses everything
	sah       int            // number of legit deposits
)

func init(cur realm) {
	polos = &pembanding.Polos{}
	implisit = pembanding.NewImplisit()
	kunci = gembok.NewCounter(0, cur)
	buku = avl.NewTree()
	petaKunci = peta.New(0, cur)
}

// Tambah ("deposit") is the legit API. Anyone may call it; it bumps every
// object once and records the caller under the next sequence key.
func Tambah(cur realm) {
	sah++
	key := seqKey(sah)
	who := cur.Previous().String()
	polos.Inc()
	implisit.Inc()
	kunci.Inc(0, cur)
	buku.Set(key, who)
	petaKunci.Set(0, cur, key, who)
}

// ---- MISTAKE 1: pointers to mutable state leak through getters ----

func Polos() *pembanding.Polos       { return polos }
func Implisit() *pembanding.Implisit { return implisit }
func Kunci() *gembok.Counter         { return kunci }
func Buku() *avl.Tree                { return buku }
func Peta() *peta.Map                { return petaKunci }
func Kosong() *gembok.Counter        { return &kosong }

// ---- MISTAKE 2: run a visitor's function under brankas' authority ----

// Kunjungi ("visit") calls tamu while brankas is the realm-context.
func Kunjungi(cur realm, tamu func()) {
	tamu()
}

// Sah returns the number of legit deposits.
func Sah() int { return sah }

// seqKey zero-pads to 4 digits (ufmt has no width flags).
func seqKey(n int) string {
	s := ufmt.Sprintf("%d", n)
	for len(s) < 4 {
		s = "0" + s
	}
	return s
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# brankas: the vault\n\n")
	b.WriteString(ufmt.Sprintf("Legit deposits (`Tambah`): **%d**. Every object should show %d.\n\n", sah, sah))
	b.WriteString("| object | type | value | expected | status |\n|---|---|---|---|---|\n")
	row(&b, "polos", "pembanding.Polos (no guard)", polos.Get(), sah, "")
	row(&b, "implisit", "pembanding.Implisit (design A)", implisit.Get(), sah, "")
	row(&b, "kunci", "**gembok.Counter**", kunci.Get(), sah, "")
	row(&b, "buku", "avl.Tree (no guard)", buku.Size(), sah, foreignKeys(buku.Size(), func(i int) string { k, _ := buku.GetByIndex(i); return k }))
	row(&b, "peta", "**gembok/peta.Map**", petaKunci.Size(), sah, foreignKeys(petaKunci.Size(), func(i int) string { return petaKunci.Keys(i, 1)[0] }))
	row(&b, "kosong", "gembok.Counter (zero value)", kosong.Get(), 0, "")
	b.WriteString("\nOwner of `kunci` and `peta`: `" + kunci.Owner() + "`\n\n")
	b.WriteString("This realm leaks pointers to all five objects (`Polos()`, `Kunci()`, ...) and runs visitor callbacks " +
		"(`Kunjungi`): two mistakes the Gno security guide warns about (§5.1a, §5.3). " +
		"Gembok objects fail closed; the others do not.\n")
	return b.String()
}

func row(b *strings.Builder, name, typ string, got, want int, extra string) {
	status := "✅ intact"
	if got != want {
		sign := ""
		if got > want {
			sign = "+"
		}
		status = ufmt.Sprintf("❌ changed from outside (%s%d)", sign, got-want)
	}
	if extra != "" {
		status += ", foreign keys: " + extra
	}
	b.WriteString(ufmt.Sprintf("| %s | %s | %d | %d | %s |\n", name, typ, got, want, status))
}

// foreignKeys lists up to 5 keys that Tambah would never write.
func foreignKeys(size int, keyAt func(int) string) string {
	var out []string
	for i := 0; i < size && len(out) < 5; i++ {
		k := keyAt(i)
		if !isSeqKey(k) {
			out = append(out, "`"+k+"`")
		}
	}
	return strings.Join(out, " ")
}

func isSeqKey(k string) bool {
	if len(k) != 4 {
		return false
	}
	for _, c := range k {
		if c < '0' || c > '9' {
			return false
		}
	}
	return k != "0000" && k <= seqKey(sah)
}
