// Commons realm: the village registry for Tavern Commons.
//
// Anyone can list a room (a realm that accepts, or ignores, a Wristband pass)
// and join as an adventurer. The registry stores only listings; room logic and
// pass checks live in the room realms and the Wristband issuer. A room's
// "gated" flag is the room's own claim: users can verify it by reading the
// room's source.
//
// Rules enforced here:
//   - The owner is always the transaction caller, never a user argument.
//   - Validate before mutate. A failed call leaves state untouched.
//   - Every user-supplied string that is rendered is checked for markdown-unsafe
//     characters first.
package commons

import (
	"bytes"
	"chain"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1xlctt0s9japau5n4afdgzqudpx5rj8eplew93q/manifest"
)

const (
	maxRoomsPerOwner = 3
	maxTags          = 3
)

// Room is one listed room.
type Room struct {
	ID          string
	Name        string
	Description string
	Path        string
	Tags        []string
	Gated       bool
	Layout      string
	Owner       address
	CreatedAt   int64
}

// Adventurer is a joined player profile.
type Adventurer struct {
	Addr     address
	Name     string
	JoinedAt int64
}

var (
	rooms       = make(map[string]*Room)
	roomIDs     []string
	roomPaths   = make(map[string]string) // path -> room ID
	adventurers = make(map[string]*Adventurer)
	adventurerN []string // join order, by address string
)

// Register lists a room. tags is a comma-separated list (max 3). layout is a
// manifest line; anything invalid in it is replaced by defaults.
func Register(cur realm, id, name, description, path, tags string, gated bool, layout string) (string, error) {
	owner := cur.Previous().Address()
	if owner == address("") {
		return "", errors.New("commons: empty caller")
	}
	if !validRoomID(id) {
		return "", errors.New("commons: invalid room ID")
	}
	if _, taken := rooms[id]; taken {
		return "", errors.New("commons: room ID already taken")
	}
	if !safeText(name, 1, 40) {
		return "", errors.New("commons: invalid name")
	}
	if !safeText(description, 1, 100) {
		return "", errors.New("commons: invalid description")
	}
	if !validRoomPath(path) {
		return "", errors.New("commons: invalid room path")
	}
	if _, used := roomPaths[path]; used {
		return "", errors.New("commons: path already listed")
	}
	tagList, err := parseTags(tags)
	if err != nil {
		return "", err
	}
	if countOwned(owner) >= maxRoomsPerOwner {
		return "", errors.New("commons: room limit reached for this address")
	}

	rooms[id] = &Room{
		ID:          id,
		Name:        name,
		Description: description,
		Path:        path,
		Tags:        tagList,
		Gated:       gated,
		Layout:      manifest.Normalize(layout),
		Owner:       owner,
		CreatedAt:   time.Now().Unix(),
	}
	roomIDs = append(roomIDs, id)
	roomPaths[path] = id

	chain.Emit(
		"RoomRegistered",
		"roomID", id,
		"owner", owner.String(),
		"path", path,
		"gated", strconv.FormatBool(gated),
	)
	return id, nil
}

// Remove delists a room. Owner-only.
func Remove(cur realm, id string) error {
	caller := cur.Previous().Address()
	r, ok := rooms[id]
	if !ok {
		return errors.New("commons: room not found")
	}
	if caller != r.Owner {
		return errors.New("commons: not room owner")
	}
	delete(rooms, id)
	delete(roomPaths, r.Path)
	next := make([]string, 0, len(roomIDs))
	for _, x := range roomIDs {
		if x != id {
			next = append(next, x)
		}
	}
	roomIDs = next

	chain.Emit("RoomRemoved", "roomID", id, "owner", caller.String())
	return nil
}

// Join creates the caller's adventurer profile.
func Join(cur realm, name string) error {
	caller := cur.Previous().Address()
	if caller == address("") {
		return errors.New("commons: empty caller")
	}
	if !safeText(name, 1, 24) {
		return errors.New("commons: invalid name")
	}
	key := caller.String()
	if _, ok := adventurers[key]; ok {
		return errors.New("commons: already joined")
	}
	adventurers[key] = &Adventurer{Addr: caller, Name: name, JoinedAt: time.Now().Unix()}
	adventurerN = append(adventurerN, key)

	chain.Emit("AdventurerJoined", "adventurer", key, "name", name)
	return nil
}

// GetRoom returns a copy of a listed room. Non-crossing.
func GetRoom(id string) (Room, bool) {
	r, ok := rooms[id]
	if !ok {
		return Room{}, false
	}
	return *r, true
}

// RoomCount returns the number of listed rooms. Non-crossing.
func RoomCount() int {
	return len(roomIDs)
}

// GetAdventurer returns a copy of a profile. Non-crossing.
func GetAdventurer(addr address) (Adventurer, bool) {
	a, ok := adventurers[addr.String()]
	if !ok {
		return Adventurer{}, false
	}
	return *a, true
}

func countOwned(owner address) int {
	n := 0
	for _, id := range roomIDs {
		if rooms[id].Owner == owner {
			n++
		}
	}
	return n
}

func parseTags(tags string) ([]string, error) {
	if strings.TrimSpace(tags) == "" {
		return nil, nil
	}
	parts := strings.Split(tags, ",")
	if len(parts) > maxTags {
		return nil, errors.New("commons: at most 3 tags")
	}
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if !validTag(p) {
			return nil, errors.New("commons: invalid tag")
		}
		out = append(out, p)
	}
	return out, nil
}

// validRoomID: starts with a-z, then a-z 0-9 or '-', 2-32 chars.
func validRoomID(id string) bool {
	if len(id) < 2 || len(id) > 32 {
		return false
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		if i == 0 {
			if c < 'a' || c > 'z' {
				return false
			}
			continue
		}
		if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' {
			continue
		}
		return false
	}
	return true
}

// validTag: lowercase letters and digits, 2-16 chars.
func validTag(t string) bool {
	if len(t) < 2 || len(t) > 16 {
		return false
	}
	for i := 0; i < len(t); i++ {
		c := t[i]
		if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') {
			continue
		}
		return false
	}
	return true
}

// safeText accepts printable text without characters that could break the
// markdown or JSON this realm renders.
func safeText(s string, min, max int) bool {
	if len(s) < min || len(s) > max {
		return false
	}
	if strings.TrimSpace(s) == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < ' ' || c == 127 {
			return false
		}
		switch c {
		case '`', '<', '>', '[', ']', '|', '"', '\\':
			return false
		}
	}
	return true
}

func validRoomPath(path string) bool {
	const prefix = "gno.land/r/"
	if !strings.HasPrefix(path, prefix) || len(path) == len(prefix) || len(path) > 128 {
		return false
	}
	for i := 0; i < len(path); i++ {
		c := path[i]
		if c <= ' ' || c == 127 || c == '`' || c == '"' || c == '\'' || c == '<' || c == '>' || c == '[' || c == ']' || c == '|' || c == '\\' {
			return false
		}
	}
	return true
}

// Render serves the village, one room page, and a JSON listing for frontends.
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "json/rooms":
		return renderJSONRooms()
	case strings.HasPrefix(path, "room/"):
		return renderRoom(strings.TrimPrefix(path, "room/"))
	case strings.HasPrefix(path, "adventurer/"):
		return renderAdventurer(strings.TrimPrefix(path, "adventurer/"))
	default:
		return "# Not found\n\nNo such Commons page.\n"
	}
}

func renderHome() string {
	var b bytes.Buffer
	b.WriteString("# Tavern Commons\n\n")
	b.WriteString("A village of rooms on Gno.land. Rooms marked 🔒 need an access pass to enter.\n\n")
	b.WriteString("- Rooms: **")
	b.WriteString(strconv.Itoa(len(roomIDs)))
	b.WriteString("**\n- Adventurers: **")
	b.WriteString(strconv.Itoa(len(adventurerN)))
	b.WriteString("**\n\n## Rooms\n\n")
	if len(roomIDs) == 0 {
		b.WriteString("_No rooms yet. Be the first to list one._\n")
		return b.String()
	}
	for _, id := range roomIDs {
		r := rooms[id]
		b.WriteString("### [")
		b.WriteString(r.Name)
		b.WriteString("](/r/dev/commons:room/")
		b.WriteString(r.ID)
		b.WriteString(")")
		if r.Gated {
			b.WriteString(" 🔒")
		}
		b.WriteString("\n\n")
		b.WriteString(r.Description)
		b.WriteString("\n\n")
		if len(r.Tags) > 0 {
			b.WriteString("Tags: ")
			b.WriteString(strings.Join(r.Tags, ", "))
			b.WriteString("\n\n")
		}
	}
	return b.String()
}

func renderRoom(id string) string {
	r, ok := rooms[id]
	if !ok {
		return "# Room not found\n"
	}
	var b bytes.Buffer
	b.WriteString("# ")
	b.WriteString(r.Name)
	b.WriteString("\n\n")
	b.WriteString(r.Description)
	b.WriteString("\n\n")
	b.WriteString("- Realm: `")
	b.WriteString(r.Path)
	b.WriteString("`\n- Door: ")
	if r.Gated {
		b.WriteString("🔒 needs a Wristband pass (the room's own claim; read its source to verify)")
	} else {
		b.WriteString("open")
	}
	b.WriteString("\n- Owner: `")
	b.WriteString(r.Owner.String())
	b.WriteString("`\n- Layout: `")
	b.WriteString(r.Layout)
	b.WriteString("`\n")
	return b.String()
}

func renderAdventurer(addr string) string {
	a, ok := adventurers[addr]
	if !ok {
		return "# Adventurer not found\n"
	}
	var b bytes.Buffer
	b.WriteString("# ")
	b.WriteString(a.Name)
	b.WriteString("\n\n- Address: `")
	b.WriteString(a.Addr.String())
	b.WriteString("`\n- Joined: `")
	b.WriteString(strconv.FormatInt(a.JoinedAt, 10))
	b.WriteString("`\n")
	return b.String()
}

func renderJSONRooms() string {
	var b bytes.Buffer
	b.WriteString(`{"rooms":[`)
	for i, id := range roomIDs {
		r := rooms[id]
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"id":`)
		b.WriteString(strconv.Quote(r.ID))
		b.WriteString(`,"name":`)
		b.WriteString(strconv.Quote(r.Name))
		b.WriteString(`,"description":`)
		b.WriteString(strconv.Quote(r.Description))
		b.WriteString(`,"path":`)
		b.WriteString(strconv.Quote(r.Path))
		b.WriteString(`,"gated":`)
		b.WriteString(strconv.FormatBool(r.Gated))
		b.WriteString(`,"layout":`)
		b.WriteString(strconv.Quote(r.Layout))
		b.WriteString(`,"owner":`)
		b.WriteString(strconv.Quote(r.Owner.String()))
		b.WriteString(`,"tags":[`)
		for j, t := range r.Tags {
			if j > 0 {
				b.WriteString(",")
			}
			b.WriteString(strconv.Quote(t))
		}
		b.WriteString(`]}`)
	}
	b.WriteString(`]}`)
	return b.String()
}
