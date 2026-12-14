// Tavern: the open room of Tavern Commons. No pass needed; anyone can check in.
//
// This is the simplest possible room, and the template for an open one: a
// visitor log, a Layout() for the 3D village, and a Render page.
package tavern

import (
	"bytes"
	"chain"
	"errors"
	"strconv"
	"time"

	"gno.land/p/g1xlctt0s9japau5n4afdgzqudpx5rj8eplew93q/manifest"
)

const (
	RoomID      = "tavern"
	RoomName    = "The Grand Tavern"
	maxVisitors = 200
)

// Visit is one check-in.
type Visit struct {
	Visitor address
	At      int64
}

var (
	visits  []*Visit
	visited = make(map[string]bool)
)

// Layout tells the 3D village how to draw this room (fixed kit only).
func Layout() string {
	return manifest.Layout{
		Theme:   "tavern",
		Props:   []string{"table", "fireplace", "banner"},
		Actions: []string{"checkin"},
	}.String()
}

// CheckIn records the caller in the visitor log, once per address.
func CheckIn(cur realm) (bool, error) {
	caller := cur.Previous().Address()
	if caller == address("") {
		return false, errors.New("tavern: empty caller")
	}
	key := caller.String()
	if visited[key] {
		return false, errors.New("tavern: already checked in")
	}
	if len(visits) >= maxVisitors {
		return false, errors.New("tavern: visitor log is full")
	}
	visited[key] = true
	visits = append(visits, &Visit{Visitor: caller, At: time.Now().Unix()})

	chain.Emit("CheckIn", "roomID", RoomID, "visitor", key)
	return true, nil
}

// VisitorCount returns the number of check-ins. Non-crossing.
func VisitorCount() int {
	return len(visits)
}

// Render serves the room page.
func Render(path string) string {
	var b bytes.Buffer
	b.WriteString("# ")
	b.WriteString(RoomName)
	b.WriteString("\n\nChill, chat and make friends. Open to everyone.\n\n")
	b.WriteString("- Room ID: `")
	b.WriteString(RoomID)
	b.WriteString("`\n- Village: [Tavern Commons](/r/dev/commons)\n- Check in: `CheckIn(cur)`\n- Visitors: **")
	b.WriteString(strconv.Itoa(len(visits)))
	b.WriteString("**\n\n## Recent visitors\n\n")
	if len(visits) == 0 {
		b.WriteString("_Nobody yet._\n")
		return b.String()
	}
	shown := 0
	for i := len(visits) - 1; i >= 0 && shown < 10; i-- {
		b.WriteString("- `")
		b.WriteString(visits[i].Visitor.String())
		b.WriteString("` at `")
		b.WriteString(strconv.FormatInt(visits[i].At, 10))
		b.WriteString("`\n")
		shown++
	}
	return b.String()
}
