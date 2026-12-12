package dungnome

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
	"gno.land/p/nt/avl/v0"
)

const maxRecent = 10

// floor is one entry of the tower: a quiz floor run by this realm, or a
// coding floor tested by a floor pack.
type floor struct {
	info  floorkit.Info  // our own copy, taken at registration
	quiz  bool           // Act I floor answered with Answer
	pack  string         // pkgpath of the floor pack ("" for quiz floors)
	trial floorkit.Trial // nil for quiz floors
	badge string         // data URI of the badge

	FirstBlood string   // first hero to clear it (coding floors only)
	Clears     int
	Recent     []string // latest heroes first, at most maxRecent
}

func (f *floor) pushRecent(addr string) {
	f.Recent = append([]string{addr}, f.Recent...)
	if len(f.Recent) > maxRecent {
		f.Recent = f.Recent[:maxRecent]
	}
}

var (
	floorsByID = avl.NewTree() // id → *floor
	tower      []*floor        // sorted by (Act, Order, ID): the unlock order
)

// RegisterFloor is called by a floor pack, usually from its init(cur realm).
//
// Authority comes from the package path: only realms under packPrefix may
// register, and only the owner of this namespace can deploy there. The floor
// id must match the pack path (.../floors/<id> or .../floors/<id>/v2), so one
// pack cannot take over another floor. Registering an id again replaces the
// pack (a fixed checker) and keeps the floor's stats and heroes' clears.
func RegisterFloor(cur realm, t floorkit.Trial) {
	pack := cur.Previous().PkgPath()
	id := packFloorID(pack)
	if id == "" {
		panic("only floor packs under " + packPrefix + " may register")
	}
	if t == nil {
		panic("nil trial")
	}
	info := copyInfo(t.Info())
	if info.ID != id {
		panic("floor id " + strconv.Quote(info.ID) + " must match the pack path (" + id + ")")
	}
	validateInfo(info)

	if v := floorsByID.Get(id); v != nil {
		f := v.(*floor)
		if f.quiz {
			panic("cannot replace quiz floor " + id)
		}
		f.info, f.pack, f.trial = info, pack, t
		f.badge = badgeURI(info.Badge)
		placeInTower(f) // Act/Order may have changed
	} else {
		f := &floor{info: info, pack: pack, trial: t, badge: badgeURI(info.Badge)}
		floorsByID.Set(id, f)
		placeInTower(f)
	}
	chain.Emit("FloorRegistered", "floor", id, "pack", pack)
}

// packFloorID: "<packPrefix>f5" or "<packPrefix>f5/v2" → "f5"; otherwise "".
func packFloorID(pkgPath string) string {
	if !strings.HasPrefix(pkgPath, packPrefix) {
		return ""
	}
	id, _, _ := strings.Cut(pkgPath[len(packPrefix):], "/")
	return id
}

// copyInfo deep-copies Info so we never keep a reference to an object owned
// by the pack realm.
func copyInfo(in floorkit.Info) floorkit.Info {
	out := in
	out.Badge = make([]string, len(in.Badge))
	copy(out.Badge, in.Badge)
	out.Steps = make([]floorkit.Step, len(in.Steps))
	copy(out.Steps, in.Steps)
	return out
}

func validateInfo(i floorkit.Info) {
	switch {
	case i.ID == "" || len(i.ID) > 16:
		panic("floor id must be 1-16 characters")
	case strings.TrimSpace(i.Title) == "":
		panic("floor needs a title")
	case i.Act < 1 || i.Act > 9:
		panic("act must be between 1 and 9")
	case i.XP < 1 || i.XP > 500:
		panic("xp must be between 1 and 500")
	case i.Format != floorkit.FormatTodo && i.Format != floorkit.FormatFix && i.Format != floorkit.FormatProject:
		panic("format must be floorkit.FormatTodo, FormatFix or FormatProject")
	case i.Format == floorkit.FormatProject && (len(i.Steps) < 2 || len(i.Steps) > 8):
		panic("a project has 2-8 steps")
	case i.Format != floorkit.FormatProject && len(i.Steps) > 0:
		panic("only projects have steps")
	case len(i.Badge) > 16:
		panic("badge is at most 16x16")
	}
	for _, row := range i.Badge {
		if len(row) > 16 {
			panic("badge is at most 16x16")
		}
	}
}

// placeInTower (re)inserts f so the tower stays sorted by (Act, Order, ID).
func placeInTower(f *floor) {
	rest := make([]*floor, 0, len(tower)+1)
	for _, x := range tower {
		if x != f {
			rest = append(rest, x)
		}
	}
	i := 0
	for i < len(rest) && !before(f, rest[i]) {
		i++
	}
	out := make([]*floor, 0, len(rest)+1)
	out = append(out, rest[:i]...)
	out = append(out, f)
	out = append(out, rest[i:]...)
	tower = out
}

func before(a, b *floor) bool {
	if a.info.Act != b.info.Act {
		return a.info.Act < b.info.Act
	}
	if a.info.Order != b.info.Order {
		return a.info.Order < b.info.Order
	}
	return a.info.ID < b.info.ID
}

func floorOrNil(id string) *floor {
	v := floorsByID.Get(id)
	if v == nil {
		return nil
	}
	return v.(*floor)
}

func mustFloor(id string) *floor {
	f := floorOrNil(id)
	if f == nil {
		panic("unknown floor " + id)
	}
	return f
}

func towerIndex(f *floor) int {
	for i, x := range tower {
		if x == f {
			return i
		}
	}
	return -1
}

func previousFloor(f *floor) *floor {
	if i := towerIndex(f); i > 0 {
		return tower[i-1]
	}
	return nil
}

// requiredFloor is the floor a hero must clear before f. Usually it is the
// floor right before f in the tower. The first floor of Act II only needs O1,
// so developers who already know the tools can skip the rest of Act I (they
// still need it for the Workshop and Gno Builder certificates).
func requiredFloor(f *floor) *floor {
	prev := previousFloor(f)
	if prev == nil {
		return nil
	}
	if prev.info.Act == 1 && f.info.Act == 2 {
		return floorOrNil("o1")
	}
	return prev
}

func nextFloor(f *floor) *floor {
	if i := towerIndex(f); i >= 0 && i+1 < len(tower) {
		return tower[i+1]
	}
	return nil
}

// FloorIDs returns every floor id in tower order.
func FloorIDs() []string {
	ids := make([]string, len(tower))
	for i, f := range tower {
		ids[i] = f.info.ID
	}
	return ids
}

// PackPrefix is where floor packs must be deployed.
func PackPrefix() string { return packPrefix }

// ---------------- Seal (used by the Herald floor) ----------------

var salt string

func initSalt(deployer address) {
	h := sha256.Sum256([]byte(strconv.FormatInt(runtime.ChainHeight(), 10) + "|" + deployer.String()))
	salt = hex.EncodeToString(h[:])
}

// Seal returns a 12-character seal for msg. The salt is private to this
// realm, so a player has to import this realm and call Seal; copying the
// formula is not enough.
func Seal(msg string) string {
	h := sha256.Sum256([]byte(salt + "|" + msg))
	return hex.EncodeToString(h[:])[:12]
}
