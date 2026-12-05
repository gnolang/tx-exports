package dungnome

// Read API terstruktur untuk web dan realm lain (task 6.2).
//
// Pola: setiap getter MEMBANGUN struct baru saat dipanggil, lalu klien membaca
// hasilnya dengan query `vm/qeval_json` (node meng-encode JSON di luar VM,
// jadi murah dan aman). Jangan mengembalikan objek yang tersimpan (mis.
// `floors[i]` atau `f.Recent`) secara langsung: itu akan tampil sebagai
// RefValue, bukan nilai inline. Karena itu slice disalin dengan append.
//
// Contoh dari klien:
//
//	vm/qeval_json  "gno.land/r/<ns>/dungnome/v1.Floors()"
//	vm/qeval_json  "gno.land/r/<ns>/dungnome/v1.HeroCard(address(\"g1...\"))"
//	vm/qtype_json  "gno.land/r/<ns>/dungnome/v1.FloorView"   (nama field)

import "sort"

// FloorView: satu lantai, lengkap dengan konten belajarnya.
type FloorView struct {
	Index      int
	ID         string
	Title      string
	Concept    string
	Interface  string // nama interface, mis. "Greeter"
	XP         int
	Clears     int
	FirstBlood string   // alamat, "" kalau belum ada
	Recent     []string // penakluk terbaru, terbaru di depan
	Lore       string
	Lesson     string
	Iface      string // definisi interface (kode)
	Starter    string // kerangka realm pemain, path realm ini sudah terisi
	Hint       string
	Badge      string // data URI SVG badge
}

// ClearView: satu lantai yang sudah dilulusi seorang hero.
type ClearView struct {
	Floor  string
	Height int64 // block height saat lulus
}

// HeroCardView: progres satu alamat. Exists=false untuk alamat yang belum
// pernah lulus lantai apa pun (nilai lain tetap terisi: Level 1, XP 0).
type HeroCardView struct {
	Addr        string
	Exists      bool
	XP          int
	Level       int
	LevelName   string
	NextLevelXP int // XP minimum level berikutnya; 0 kalau sudah level maksimum
	FirstBloods int
	FirstSeen   int64
	Cleared     []ClearView // urut sesuai lantai
	Sprite      string      // data URI SVG gnome sesuai level
}

// HallEntry: satu baris Hall of Fame.
type HallEntry struct {
	Rank   int
	Addr   string
	XP     int
	Level  int
	Floors int // jumlah lantai yang sudah dilulusi
}

// StatsView: statistik global dungeon.
type StatsView struct {
	Heroes      int
	TotalClears int
	Floors      int
	Paused      bool
	RealmPath   string
}

// ArtView: semua aset pixel on-chain, supaya web memakai gambar yang sama
// dengan gnoweb.
type ArtView struct {
	HeroSprites     []string // indeks = level-1
	LevelNames      []string // indeks = level-1
	LevelThresholds []int    // XP minimum tiap level
	Badges          []string // indeks = Floor.Index
	Lock            string
}

// Floors mengembalikan semua lantai berurutan.
func Floors() []FloorView {
	out := make([]FloorView, len(floors))
	for i, f := range floors {
		t := texts[i]
		out[i] = FloorView{
			Index:      f.Index,
			ID:         f.ID,
			Title:      f.Title,
			Concept:    f.Concept,
			Interface:  f.Interface,
			XP:         f.XP,
			Clears:     f.Clears,
			FirstBlood: f.FirstBlood,
			Recent:     append([]string{}, f.Recent...), // salinan, bukan slice tersimpan
			Lore:       t.Lore,
			Lesson:     t.Lesson,
			Iface:      t.Iface,
			Starter:    starterCode(f),
			Hint:       t.Hint,
			Badge:      badgeImg[i],
		}
	}
	return out
}

// HeroCard mengembalikan progres addr.
func HeroCard(addr address) HeroCardView {
	v := HeroCardView{Addr: addr.String(), Cleared: []ClearView{}}
	h := heroOrNil(addr.String())
	if h != nil {
		v.Exists = true
		v.XP = h.XP
		v.FirstBloods = h.FirstBloods
		v.FirstSeen = h.FirstSeen
		for _, f := range floors {
			if height := h.cleared.Get(f.ID); height != nil {
				v.Cleared = append(v.Cleared, ClearView{Floor: f.ID, Height: height.(int64)})
			}
		}
	}
	v.Level = levelFor(v.XP)
	v.LevelName = levelNames[v.Level-1]
	if v.Level < len(levelThresholds) {
		v.NextLevelXP = levelThresholds[v.Level]
	}
	v.Sprite = heroImg[v.Level-1]
	return v
}

// Hall mengembalikan hingga limit hero teratas (XP menurun; seri → yang lebih
// dulu bermain di atas). limit dibatasi 1..hallSize.
func Hall(limit int) []HallEntry {
	if limit < 1 || limit > hallSize {
		limit = hallSize
	}
	ranked := rankedHeroes()
	if len(ranked) > limit {
		ranked = ranked[:limit]
	}
	out := make([]HallEntry, len(ranked))
	for i, h := range ranked {
		out[i] = HallEntry{Rank: i + 1, Addr: h.Addr, XP: h.XP, Level: levelFor(h.XP), Floors: h.cleared.Size()}
	}
	return out
}

// Stats mengembalikan statistik global.
func Stats() StatsView {
	return StatsView{
		Heroes:      heroes.Size(),
		TotalClears: totalClears,
		Floors:      len(floors),
		Paused:      paused,
		RealmPath:   realmPath,
	}
}

// Art mengembalikan semua sprite & badge (data URI SVG).
func Art() ArtView {
	return ArtView{
		HeroSprites:     append([]string{}, heroImg...),
		LevelNames:      append([]string{}, levelNames...),
		LevelThresholds: append([]int{}, levelThresholds...),
		Badges:          append([]string{}, badgeImg...),
		Lock:            lockImg,
	}
}

// rankedHeroes: semua hero, urut untuk Hall of Fame (dipakai Render & Hall).
func rankedHeroes() []*Hero {
	list := make([]*Hero, 0, heroes.Size())
	heroes.Iterate("", "", func(_ string, v any) bool {
		list = append(list, v.(*Hero))
		return false
	})
	sort.Sort(heroList(list))
	return list
}
