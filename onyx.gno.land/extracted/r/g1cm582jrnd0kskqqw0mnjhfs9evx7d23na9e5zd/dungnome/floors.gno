package dungnome

// Definisi lantai dan pemeriksanya (AC-F1..F4-*). Interface bersifat
// struktural: pemain tidak perlu meng-import tipe ini, cukup punya metode yang
// sama persis.

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"sort"
	"strconv"
	"strings"
)

// Greeter: lantai 1, The Greeting Hall.
type Greeter interface {
	Greet(name string) string
}

// Shrine: lantai 2, The Render Shrine.
type Shrine interface {
	Page(title string, items []string) string
}

// Vault: lantai 3, The AVL Vault.
type Vault interface {
	Set(key string, value int)
	Get(key string) (int, bool)
	Size() int
	Keys(offset, limit int) []string
}

// Herald: lantai 4, The Herald's Bridge.
type Herald interface {
	Announce(msg string) string
}

const maxRecent = 10

type Floor struct {
	Index      int
	ID         string
	Title      string
	Concept    string
	Interface  string // nama interface, untuk pesan & tampilan
	XP         int
	FirstBlood string // alamat penakluk pertama
	Clears     int
	Recent     []string // penakluk terbaru, maksimal maxRecent
}

func (f *Floor) pushRecent(addr string) {
	f.Recent = append([]string{addr}, f.Recent...)
	if len(f.Recent) > maxRecent {
		f.Recent = f.Recent[:maxRecent]
	}
}

var floors = []*Floor{
	{Index: 0, ID: "f1", Title: "The Greeting Hall", Concept: "Deploy a realm and call another realm", Interface: "Greeter", XP: 100},
	{Index: 1, ID: "f2", Title: "The Render Shrine", Concept: "Build Markdown for gnoweb", Interface: "Shrine", XP: 150},
	{Index: 2, ID: "f3", Title: "The AVL Vault", Concept: "Persistent state with avl.Tree", Interface: "Vault", XP: 250},
	{Index: 3, ID: "f4", Title: "The Herald's Bridge", Concept: "Import a realm and call its public functions", Interface: "Herald", XP: 200},
}

func floorByID(id string) *Floor {
	for _, f := range floors {
		if f.ID == id {
			return f
		}
	}
	panic("unknown floor " + id) // AC-SUB-5
}

// FloorIDs mengembalikan daftar ID lantai berurutan (untuk realm/web lain).
func FloorIDs() []string {
	ids := make([]string, len(floors))
	for i, f := range floors {
		ids[i] = f.ID
	}
	return ids
}

func fail(msg string) { panic("trial failed: " + msg) }

// AC-SUB-6
func notImplementing(iface string) { panic("solution does not implement " + iface) }

// runTrial memanggil pemeriksa yang sesuai. Semua kegagalan = panic.
func runTrial(f *Floor, sol any, s *seed) {
	switch f.ID {
	case "f1":
		checkGreeter(sol, s)
	case "f2":
		checkShrine(sol, s)
	case "f3":
		checkVault(sol, s)
	case "f4":
		checkHerald(sol, s)
	default:
		panic("no checker for " + f.ID)
	}
}

// F1: Greet(n) harus persis "Hello, <n>!".
func checkGreeter(sol any, s *seed) {
	g, ok := sol.(Greeter)
	if !ok {
		notImplementing("Greeter")
	}
	for i := 0; i < 5; i++ {
		n := s.name()
		if got := g.Greet(n); got != "Hello, "+n+"!" {
			fail("Greet(" + strconv.Quote(n) + ") = " + strconv.Quote(got))
		}
	}
}

// F2: baris pertama "# <title>", lalu tiap item muncul sebagai "- <item>" berurutan.
func checkShrine(sol any, s *seed) {
	sh, ok := sol.(Shrine)
	if !ok {
		notImplementing("Shrine")
	}
	title := s.name()
	want := make([]string, 1+s.intn(5))
	for i := range want {
		want[i] = s.word()
	}
	// Kirim salinan, supaya kode pemain tidak bisa mengubah daftar acuan kita.
	given := make([]string, len(want))
	copy(given, want)

	lines := strings.Split(sh.Page(title, given), "\n")
	if lines[0] != "# "+title {
		fail("first line must be " + strconv.Quote("# "+title) + ", got " + strconv.Quote(lines[0]))
	}
	j := 0
	for _, ln := range lines[1:] {
		if j < len(want) && ln == "- "+want[j] {
			j++
		}
	}
	if j != len(want) {
		fail("missing or out-of-order list item " + strconv.Quote("- "+want[j]))
	}
}

// F3: vault kosong → Set (dengan overwrite) → Get/Size/Keys terurut + paginasi.
func checkVault(sol any, s *seed) {
	v, ok := sol.(Vault)
	if !ok {
		notImplementing("Vault")
	}
	if n := v.Size(); n != 0 {
		fail("vault must be empty before the trial, Size() = " + strconv.Itoa(n))
	}
	expect := map[string]int{}
	for i := 0; i < 12; i++ { // 12 penulisan ke 8 kemungkinan key → pasti ada overwrite
		k := "k" + strconv.Itoa(s.intn(8))
		x := s.intn(1000)
		v.Set(k, x)
		expect[k] = x
	}
	keys := make([]string, 0, len(expect))
	for k := range expect {
		keys = append(keys, k)
	}
	sort.Strings(keys)

	for _, k := range keys {
		if got, found := v.Get(k); !found || got != expect[k] {
			fail("Get(" + strconv.Quote(k) + ") = " + strconv.Itoa(got) + ", want " + strconv.Itoa(expect[k]))
		}
	}
	if _, found := v.Get("no-such-key"); found {
		fail("Get(\"no-such-key\") must report not found")
	}
	if n := v.Size(); n != len(keys) {
		fail("Size() = " + strconv.Itoa(n) + ", want " + strconv.Itoa(len(keys)) + " (overwrites must not add keys)")
	}
	if got := v.Keys(0, len(keys)); !sameStrings(got, keys) {
		fail("Keys(0, " + strconv.Itoa(len(keys)) + ") = " + listString(got) + ", want sorted " + listString(keys))
	}
	if len(keys) >= 3 {
		if got := v.Keys(1, 2); !sameStrings(got, keys[1:3]) {
			fail("Keys(1, 2) = " + listString(got) + ", want " + listString(keys[1:3]))
		}
	}
}

// F4: Announce(m) harus sama dengan dungnome.Seal(m).
func checkHerald(sol any, s *seed) {
	hd, ok := sol.(Herald)
	if !ok {
		notImplementing("Herald")
	}
	for i := 0; i < 3; i++ {
		m := s.word() + " " + s.word()
		want := Seal(m)
		if got := hd.Announce(m); got != want {
			fail("Announce(" + strconv.Quote(m) + ") = " + strconv.Quote(got) + ", want dungnome.Seal(...)")
		}
	}
}

// ---------------- Seal (dipakai di lantai 4) ----------------

var salt string

func initSalt(deployer address) {
	h := sha256.Sum256([]byte(strconv.FormatInt(runtime.ChainHeight(), 10) + "|" + deployer.String()))
	salt = hex.EncodeToString(h[:])
}

// Seal mengembalikan segel 12 karakter untuk msg. Pemain lantai 4 harus
// meng-import realm ini dan memanggil Seal, bukan menyalin rumusnya.
func Seal(msg string) string {
	h := sha256.Sum256([]byte(salt + "|" + msg))
	return hex.EncodeToString(h[:])[:12]
}

func sameStrings(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func listString(xs []string) string { return "[" + strings.Join(xs, " ") + "]" }
