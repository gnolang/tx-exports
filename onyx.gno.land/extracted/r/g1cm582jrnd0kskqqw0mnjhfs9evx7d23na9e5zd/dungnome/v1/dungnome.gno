// Package dungnome adalah dungeon on-chain untuk belajar Gno.
//
// Setiap lantai (floor) mengajarkan satu konsep dan mendefinisikan sebuah
// interface. Pemain men-deploy realm miliknya sendiri di
// gno.land/r/<alamat-pemain>/... yang mengimplementasikan interface itu, lalu
// memanggil Submit dari realm tersebut. Dungnome memanggil kode pemain dengan
// input yang diturunkan dari seed, dan mencatat XP/level kalau lulus.
//
// Spesifikasi & acceptance scenario: SPEC.md (ID AC-* dirujuk di komentar).
package dungnome

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
)

const firstBloodXP = 50

// Hero adalah catatan progres satu pemain.
type Hero struct {
	Addr        string
	XP          int
	FirstSeen   int64     // block height saat pertama kali lulus
	FirstBloods int       // berapa kali jadi orang pertama yang lulus suatu lantai
	cleared     *avl.Tree // floorID → int64 (block height saat lulus)
}

func (h *Hero) hasCleared(floorID string) bool { return h.cleared.Has(floorID) }

var (
	admin       *ownable.Ownable // pemilik realm (deployer), hanya untuk pause darurat
	paused      bool
	heroes      = avl.NewTree() // address string → *Hero
	totalClears int
	realmPath   string // path realm ini, mis. "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v1" (untuk link & kerangka kode)
)

func init() {
	// Saat init(), OriginCaller adalah alamat yang men-deploy realm ini.
	deployer := unsafe.OriginCaller()
	admin = ownable.NewWithAddress(deployer)
	realmPath = unsafe.CurrentRealm().PkgPath()
	initSalt(deployer)
	initArt()
}

// Submit menguji solusi pemain untuk satu lantai. Crossing function: dipanggil
// dari realm pemain dengan `dungnome.Submit(cross(cur), "f1", solusi)`.
//
// Urutan: semua pengecekan dulu (panic = tx batal, tidak ada state berubah),
// baru setelah lulus state diubah (checks → effects).
func Submit(cur realm, floorID string, solution any) string {
	if paused {
		panic("dungeon is closed") // AC-SUB-9
	}

	// --- Identitas (AC-SUB-2..4) ---
	caller := cur.Previous() // realm yang memanggil kita
	if !caller.IsCode() {
		panic("submit from your own deployed realm")
	}
	owner := ownerFromPkgPath(caller.PkgPath())
	if owner == "" {
		panic("your realm must live in your address namespace: gno.land/r/<your-address>/...")
	}
	signer := unsafe.OriginCaller().String()
	if owner != signer {
		panic("namespace owner (" + owner + ") must be the signer (" + signer + ")")
	}

	// --- Lantai & urutan (AC-SUB-5, AC-PROG-2, AC-PROG-3) ---
	f := floorByID(floorID)
	h := heroOrNil(owner)
	if h != nil && h.hasCleared(f.ID) {
		return "already cleared"
	}
	if f.Index > 0 {
		prev := floors[f.Index-1]
		if h == nil || !h.hasCleared(prev.ID) {
			panic("floor locked")
		}
	}

	// --- Uji (memanggil kode pemain; panic kalau gagal) ---
	runTrial(f, solution, newSeed(owner, f.ID))

	// --- Effects: hanya tercapai kalau semua lulus ---
	height := runtime.ChainHeight()
	if h == nil {
		h = &Hero{Addr: owner, FirstSeen: height, cleared: avl.NewTree()}
		heroes.Set(owner, h)
	}
	gained := f.XP
	if f.FirstBlood == "" { // AC-PROG-4
		f.FirstBlood = owner
		gained += firstBloodXP
		h.FirstBloods++
	}
	h.XP += gained
	h.cleared.Set(f.ID, height)
	f.Clears++
	f.pushRecent(owner)
	totalClears++

	chain.Emit("FloorCleared", "hero", owner, "floor", f.ID, "xp", strconv.Itoa(gained)) // AC-PROG-5
	return "cleared " + f.ID
}

// ownerFromPkgPath: "gno.land/r/g1abc.../f1" → "g1abc...".
// Mengembalikan "" kalau path bukan realm di namespace alamat yang valid.
func ownerFromPkgPath(pkgPath string) string {
	const prefix = "gno.land/r/"
	if !strings.HasPrefix(pkgPath, prefix) {
		return ""
	}
	rest := pkgPath[len(prefix):]
	i := strings.Index(rest, "/")
	if i <= 0 {
		return ""
	}
	ns := rest[:i]
	if !address(ns).IsValid() {
		return "" // nama terdaftar (r/alice/...) belum didukung di MVP
	}
	return ns
}

func heroOrNil(addr string) *Hero {
	v := heroes.Get(addr)
	if v == nil {
		return nil
	}
	return v.(*Hero)
}

// ---------------- Read API untuk realm lain (AC-READ-*) ----------------

// Cleared: apakah addr sudah menaklukkan lantai floorID.
func Cleared(addr address, floorID string) bool {
	h := heroOrNil(addr.String())
	return h != nil && h.hasCleared(floorID)
}

// XP total addr (0 kalau belum pernah bermain).
func XP(addr address) int {
	if h := heroOrNil(addr.String()); h != nil {
		return h.XP
	}
	return 0
}

// Level addr (1 kalau belum pernah bermain).
func Level(addr address) int { return levelFor(XP(addr)) }

// levelThresholds[i] = XP minimum untuk level i+1.
var levelThresholds = []int{0, 100, 250, 500, 700}

func levelFor(xp int) int {
	lvl := 0
	for _, min := range levelThresholds {
		if xp >= min {
			lvl++
		}
	}
	return lvl
}

// ---------------- Admin (AC-ADM-*) ----------------

// SetPaused menghentikan/membuka Submit. Progres hero tidak tersentuh.
func SetPaused(cur realm, p bool) {
	admin.AssertOwnedBy(cur.Previous().Address())
	paused = p
}

func IsPaused() bool   { return paused }
func Admin() address   { return admin.Owner() }
func TotalClears() int { return totalClears }
func HeroCount() int   { return heroes.Size() }
