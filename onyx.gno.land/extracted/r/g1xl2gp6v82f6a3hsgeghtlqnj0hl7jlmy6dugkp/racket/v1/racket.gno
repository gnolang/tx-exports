// Package racket is one endless marble run. Strangers build it one room at a
// time: Build drops the marble through the ramps of a new room and refuses
// the room unless the marble rings its three bells and leaves at the bottom. Nothing here can be changed after the fact, by
// anyone, apart from a room's list of children.
package racket

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1xl2gp6v82f6a3hsgeghtlqnj0hl7jlmy6dugkp/racket/marble/v1"
)

// WebURL is the web builder, which previews rooms with the same physics.
const WebURL = "https://racket-run.vercel.app"

const maxRun = 50 // the most rooms Run returns

// Room is one stretch of the run: the ramps a builder placed and what the marble did.
type Room struct {
	ID       int
	Parent   int
	Depth    int
	Score    int // how many hands the marble has been passed along this branch
	Builder  address
	Exit     marble.State // where the marble leaves, and the entry of every child
	Steps    int
	Layout   int    // which of the parent's sets of bells the room has, see marble.Bells
	Ramps    string // in the wire format of marble.ParseRamps
	Path     string // the marble's path through the room, see marble.Path
	Children []int
}

var (
	rooms    avl.Tree // room id -> *Room
	builders avl.Tree // builder address -> true
	tip      int      // the end of the main run
)

func init() {
	rooms.Set("0", drop())
}

// drop is room 0: no bells, no ramps and no builder, only a marble held still at the top.
func drop() *Room {
	return &Room{Parent: -1, Exit: marble.State{X: 50 * marble.Unit}}
}

// Build adds a room under parent, with the bells of layout 0, 1 or 2. The
// ramps must steer the marble through all three bells and out at the bottom,
// or Build panics and stores nothing. It returns the new room's id. Anyone can
// build under any room.
func Build(cur realm, parent, layout int, ramps string) int {
	if !cur.Previous().IsUserCall() {
		panic("only a user account can build a room")
	}
	if len(unsafe.OriginSend()) != 0 { // nothing here could ever send them back
		panic("building a room takes no coins")
	}
	builder := cur.Previous().Address()
	room, why := newRoom(parent, layout, ramps, builder)
	if why != "" {
		panic("room refused: " + why)
	}

	room.ID = rooms.Size()
	rooms.Set(itoa(room.ID), room)
	builders.Set(string(builder), true)
	p := getRoom(parent)
	p.Children = append(p.Children, room.ID)

	// Extending the run always advances it; a branch must have passed the marble through more hands.
	if parent == tip || room.Score > getRoom(tip).Score {
		tip = room.ID
	}
	chain.Emit("Build", "room", itoa(room.ID), "parent", itoa(parent), "builder", builder.String())
	return room.ID
}

// Check says "ok" if Build would accept the room, and otherwise why not.
func Check(parent, layout int, ramps string) string {
	if _, why := newRoom(parent, layout, ramps, ""); why != "" {
		return why
	}
	return "ok"
}

// Run lists the rooms from room `from` upward, newest first, at most limit of
// them (never more than 50). from -1 means the tip of the main run. A line is
//
//	id|parent|depth|score|builder|x,y,vx,vy|steps|layout|ramps|children
//
// where x,y,vx,vy is the exit state and children a comma list of ids.
func Run(from, limit int) string {
	if from < 0 {
		from = tip
	}
	if limit > maxRun {
		limit = maxRun
	}
	var lines []string
	for r := getRoom(from); r != nil && len(lines) < limit; r = getRoom(r.Parent) {
		lines = append(lines, r.line())
	}
	return strings.Join(lines, "\n")
}

// Stats is rooms|tip|builders: how many rooms there are (the drop included),
// the id of the main run's tip, and how many accounts have built.
func Stats() string {
	return itoa(rooms.Size()) + "|" + itoa(tip) + "|" + itoa(builders.Size())
}

// Bells lists the bells of a room under parent, as "x,y;x,y;x,y" from top to bottom.
func Bells(parent, layout int) string {
	if getRoom(parent) == nil || layout < 0 || layout >= marble.Layouts {
		return ""
	}
	var parts []string
	for _, b := range marble.Bells(parent, layout) {
		parts = append(parts, itoa(b.X)+","+itoa(b.Y))
	}
	return strings.Join(parts, ";")
}

// newRoom checks ramps under parent and returns the room without an id, or why it won't work.
func newRoom(parent, layout int, ramps string, builder address) (*Room, string) {
	p := getRoom(parent)
	if p == nil {
		return nil, "the parent room does not exist"
	}
	if layout < 0 || layout >= marble.Layouts {
		return nil, "the bell layout must be 0, 1 or 2"
	}
	parsed, err := marble.ParseRamps(ramps)
	if err != nil {
		return nil, err.Error()
	}
	res := marble.Simulate(p.Exit, parsed, marble.Bells(parent, layout))
	if !res.OK {
		return nil, res.Reason
	}
	score := p.Score
	if builder != p.Builder {
		score++
	}
	return &Room{
		Parent:  parent,
		Depth:   p.Depth + 1,
		Score:   score,
		Builder: builder,
		Exit:    res.Exit,
		Steps:   res.Steps,
		Layout:  layout,
		Ramps:   ramps,
		Path:    marble.Path(res.Samples),
	}, ""
}

func (r *Room) line() string {
	children := make([]string, len(r.Children))
	for i, c := range r.Children {
		children[i] = itoa(c)
	}
	e := r.Exit
	return strings.Join([]string{
		itoa(r.ID), itoa(r.Parent), itoa(r.Depth), itoa(r.Score), r.Builder.String(),
		itoa(e.X) + "," + itoa(e.Y) + "," + itoa(e.VX) + "," + itoa(e.VY),
		itoa(r.Steps), itoa(r.Layout), r.Ramps, strings.Join(children, ","),
	}, "|")
}

// getRoom returns nil for an id that is not a room.
func getRoom(id int) *Room {
	r, _ := rooms.Get(itoa(id)).(*Room)
	return r
}

func itoa(n int) string { return strconv.Itoa(n) }
