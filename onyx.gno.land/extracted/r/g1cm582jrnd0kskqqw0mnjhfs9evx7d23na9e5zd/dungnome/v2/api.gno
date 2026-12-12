package dungnome

// Structured read API for the web game and other clients.
//
// Every getter BUILDS a fresh struct when called, and clients read it with a
// `vm/qeval_json` query (the node encodes JSON outside the VM, which is cheap
// and safe). Never return a stored object such as tower[i] or f.Recent
// directly: it would show up as a RefValue instead of an inline value, which
// is why slices are copied.
//
//	vm/qeval_json  "gno.land/r/<ns>/dungnome/v2.Floors()"
//	vm/qeval_json  "gno.land/r/<ns>/dungnome/v2.HeroCard(address(\"g1...\"))"

import (
	"sort"
	"strings"

	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
)

const hallSize = 50

// FloorView is one floor with its learning content.
type FloorView struct {
	Index      int    // position in the tower (unlock order)
	ID         string
	Act        int
	Kind       string // "quiz" or "code"
	Format     string // floorkit.FormatTodo or floorkit.FormatFix (code floors)
	Title      string
	Concept    string
	Interface  string
	XP         int
	Clears     int
	FirstBlood string   // address, "" if nobody yet
	Recent     []string // latest heroes first
	Pack       string   // floor pack path, "" for quiz floors
	Lore       string
	Lesson     string
	Iface      string
	Starter    string // with the core path filled in
	Hint       string
	Steps      []StepView // guided project steps, empty for other floors
	Badge      string     // data URI
}

// StepView is one step of a guided project.
type StepView struct {
	Title  string
	Lesson string
	Hint   string
}

// ClearView is one floor cleared by a hero.
type ClearView struct {
	Floor  string
	Height int64
}

// HeroCardView is the progress of one address. Exists is false for an
// address that never entered (other fields still hold defaults: level 1).
type HeroCardView struct {
	Addr        string
	Exists      bool
	XP          int
	Level       int
	LevelName   string
	NextLevelXP int // XP needed for the next level; 0 at the top level
	FirstBloods int
	Familiar    string // accepted AI agent, "" if none
	ForgeNumber int    // input for floor O4
	Cleared     []ClearView
	Sprite      string // data URI of the gnome for this level
}

// HallEntry is one row of the Hall of Fame.
type HallEntry struct {
	Rank     int
	Addr     string
	XP       int
	Level    int
	Floors   int
	Familiar bool
}

// StatsView holds dungeon-wide numbers.
type StatsView struct {
	Heroes      int
	TotalClears int
	Floors      int
	Paused      bool
	RealmPath   string
	PackPrefix  string
}

// ArtView holds the shared pixel art, so the web shows the same images as
// gnoweb.
type ArtView struct {
	HeroSprites     []string // index = level-1
	LevelNames      []string
	LevelThresholds []int
	Lock            string
	Familiar        string
}

// Floors returns every floor in tower order.
func Floors() []FloorView {
	out := make([]FloorView, len(tower))
	for i, f := range tower {
		out[i] = floorView(i, f)
	}
	return out
}

func floorView(i int, f *floor) FloorView {
	kind, format := "code", f.info.Format
	if f.quiz {
		kind, format = "quiz", ""
	}
	return FloorView{
		Index:      i,
		ID:         f.info.ID,
		Act:        f.info.Act,
		Kind:       kind,
		Format:     format,
		Title:      f.info.Title,
		Concept:    f.info.Concept,
		Interface:  f.info.Interface,
		XP:         f.info.XP,
		Clears:     f.Clears,
		FirstBlood: f.FirstBlood,
		Recent:     append([]string{}, f.Recent...),
		Pack:       f.pack,
		Lore:       f.info.Lore,
		Lesson:     f.info.Lesson,
		Iface:      f.info.Iface,
		Starter:    starterCode(f),
		Hint:       f.info.Hint,
		Steps:      stepViews(f),
		Badge:      f.badge,
	}
}

func stepViews(f *floor) []StepView {
	out := make([]StepView, len(f.info.Steps))
	for i, s := range f.info.Steps {
		out[i] = StepView{Title: s.Title, Lesson: s.Lesson, Hint: s.Hint}
	}
	return out
}

// starterCode fills the core path into a pack's starter realm.
func starterCode(f *floor) string {
	return strings.ReplaceAll(f.info.Starter, floorkit.CorePlaceholder, realmPath)
}

// HeroCard returns the progress of addr.
func HeroCard(addr address) HeroCardView {
	v := HeroCardView{Addr: addr.String(), Cleared: []ClearView{}, ForgeNumber: forgeNumber(addr.String())}
	if h := heroOrNil(addr.String()); h != nil {
		v.Exists = true
		v.XP = h.XP
		v.FirstBloods = h.FirstBloods
		v.Familiar = h.Familiar
		for _, f := range tower {
			if height := h.cleared.Get(f.info.ID); height != nil {
				v.Cleared = append(v.Cleared, ClearView{Floor: f.info.ID, Height: height.(int64)})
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

// Hall returns up to limit top heroes (XP descending; ties go to whoever
// entered first). limit is clamped to 1..hallSize.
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
		out[i] = HallEntry{
			Rank: i + 1, Addr: h.Addr, XP: h.XP, Level: levelFor(h.XP),
			Floors: h.cleared.Size(), Familiar: h.Familiar != "",
		}
	}
	return out
}

// Stats returns dungeon-wide numbers.
func Stats() StatsView {
	return StatsView{
		Heroes:      heroes.Size(),
		TotalClears: totalClears,
		Floors:      len(tower),
		Paused:      paused,
		RealmPath:   realmPath,
		PackPrefix:  packPrefix,
	}
}

// Art returns the shared sprites as data URIs.
func Art() ArtView {
	return ArtView{
		HeroSprites:     append([]string{}, heroImg...),
		LevelNames:      append([]string{}, levelNames...),
		LevelThresholds: append([]int{}, levelThresholds...),
		Lock:            lockImg,
		Familiar:        familiarImg,
	}
}

// rankedHeroes returns every hero in Hall of Fame order.
func rankedHeroes() []*Hero {
	list := make([]*Hero, 0, heroes.Size())
	heroes.Iterate("", "", func(_ string, v any) bool {
		list = append(list, v.(*Hero))
		return false
	})
	sort.Sort(heroList(list))
	return list
}

type heroList []*Hero

func (l heroList) Len() int      { return len(l) }
func (l heroList) Swap(i, j int) { l[i], l[j] = l[j], l[i] }
func (l heroList) Less(i, j int) bool {
	if l[i].XP != l[j].XP {
		return l[i].XP > l[j].XP
	}
	return l[i].EnteredAt < l[j].EnteredAt
}
