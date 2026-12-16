// Tavern: the Grand Tavern, the open room at the heart of Tavern Commons, and
// the template for a full room interior. No pass needed; anyone can walk in.
//
// One realm gives a room everything an interior shows:
//   - a visitor log             CheckIn(cur)
//   - a message board           Post(cur, text)        (checked-in visitors only)
//   - one quest                 "check in, then pin a note to the board"
//   - one item reward           ClaimReward(cur)       (a banner, kept in your inventory)
//   - a host greeting the owner can change   SetGreeting / SetQuest
//
// The village reads this room through three pages: the markdown Render page,
// `json/state` (the whole room) and `me/<address>` (one visitor's progress).
// To make your own room, copy this package, change the constants and list it
// in Commons.
package tavern2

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
	RoomID      = "tavern"
	RoomName    = "The Grand Tavern"
	maxVisitors = 200
	maxPosts    = 40
	maxPerUser  = 3
	maxText     = 140

	// Owner may change the greeting and the quest text. Set it to your address.
	Owner = address("g1xlctt0s9japau5n4afdgzqudpx5rj8eplew93q")

	// The reward is a Propforge model, so the village can draw it.
	RewardID    = "banner"
	RewardName  = "Tavern Banner"
	RewardModel = "prop_banner"
)

// Visit is one check-in.
type Visit struct {
	Visitor address
	At      int64
}

// Note is one message pinned to the board.
type Note struct {
	Author address
	Text   string
	At     int64
}

var (
	visits  []*Visit
	visited = make(map[string]bool)

	notes     []*Note
	noteCount = make(map[string]int)

	claimed   = make(map[string]bool)
	inventory = make(map[string][]string) // address -> item IDs

	greeting   = "Welcome, traveller! Sit down, check in and read the board."
	questTitle = "The Innkeeper's Request"
	questText  = "Check in, then pin one friendly note to the board. Come back for your reward."
)

// Layout tells the 3D village how to draw this room (fixed kit only).
func Layout() string {
	return manifest.Layout{
		Theme:   "tavern",
		Props:   []string{"table", "fireplace", "banner"},
		Actions: []string{"checkin", "board", "quest", "reward"},
	}.String()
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
		case '`', '<', '>', '[', ']', '(', ')', '|', '"', '\\', '*', '_', '#':
			return false
		}
	}
	return true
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

// Post pins a short note to the board. Only checked-in visitors may post, each
// up to maxPerUser notes. The board keeps the newest maxPosts notes.
func Post(cur realm, text string) (bool, error) {
	caller := cur.Previous().Address()
	key := caller.String()
	if !visited[key] {
		return false, errors.New("tavern: check in before you post")
	}
	text = strings.TrimSpace(text)
	if !safeText(text, 1, maxText) {
		return false, errors.New("tavern: note must be 1-140 plain characters (no brackets, quotes, # * _ ` | \\)")
	}
	if noteCount[key] >= maxPerUser {
		return false, errors.New("tavern: you have used your 3 notes")
	}
	noteCount[key]++
	notes = append(notes, &Note{Author: caller, Text: text, At: time.Now().Unix()})
	if len(notes) > maxPosts {
		notes = notes[len(notes)-maxPosts:]
	}
	chain.Emit("Post", "roomID", RoomID, "author", key)
	return true, nil
}

// ClaimReward gives the caller the room's item once the quest is done:
// checked in and at least one note posted. One reward per address.
func ClaimReward(cur realm) (string, error) {
	caller := cur.Previous().Address()
	key := caller.String()
	if !visited[key] {
		return "", errors.New("tavern: check in first")
	}
	if noteCount[key] == 0 {
		return "", errors.New("tavern: pin a note to the board first")
	}
	if claimed[key] {
		return "", errors.New("tavern: reward already claimed")
	}
	claimed[key] = true
	inventory[key] = append(inventory[key], RewardID)
	chain.Emit("Reward", "roomID", RoomID, "visitor", key, "item", RewardID)
	return RewardName, nil
}

// SetGreeting changes what the host says. Owner only.
func SetGreeting(cur realm, text string) (bool, error) {
	if cur.Previous().Address() != Owner {
		return false, errors.New("tavern: owner only")
	}
	if !safeText(text, 1, 120) {
		return false, errors.New("tavern: greeting must be 1-120 plain characters")
	}
	greeting = text
	return true, nil
}

// SetQuest changes the quest text. Owner only.
func SetQuest(cur realm, title, text string) (bool, error) {
	if cur.Previous().Address() != Owner {
		return false, errors.New("tavern: owner only")
	}
	if !safeText(title, 1, 40) || !safeText(text, 1, 160) {
		return false, errors.New("tavern: invalid quest text")
	}
	questTitle, questText = title, text
	return true, nil
}

// VisitorCount returns the number of check-ins. Non-crossing.
func VisitorCount() int {
	return len(visits)
}

// NoteCount returns the number of notes on the board. Non-crossing.
func NoteCount() int {
	return len(notes)
}

// ---------------------------------------------------------------- pages

// Render serves the room pages:
//
//	""               markdown page
//	"json/state"     the whole room as JSON
//	"me/<address>"   one visitor's progress as JSON
func Render(path string) string {
	switch {
	case path == "":
		return renderPage()
	case path == "json/state":
		return renderState()
	case strings.HasPrefix(path, "me/"):
		return renderMe(strings.TrimPrefix(path, "me/"))
	default:
		return "# Not found\n\nNo such " + RoomName + " page.\n"
	}
}

func renderPage() string {
	var b bytes.Buffer
	b.WriteString("# ")
	b.WriteString(RoomName)
	b.WriteString("\n\nChill, chat and make friends. Open to everyone.\n\n")
	b.WriteString("- Room ID: `")
	b.WriteString(RoomID)
	b.WriteString("`\n- Village: [Tavern Commons](/r/g1xlctt0s9japau5n4afdgzqudpx5rj8eplew93q/commons)\n- Check in: `CheckIn(cur)`\n- Pin a note: `Post(cur, text)`\n- Reward: `ClaimReward(cur)`\n- Visitors: **")
	b.WriteString(strconv.Itoa(len(visits)))
	b.WriteString("**\n\n## Quest: ")
	b.WriteString(questTitle)
	b.WriteString("\n\n")
	b.WriteString(questText)
	b.WriteString(" Reward: **")
	b.WriteString(RewardName)
	b.WriteString("**.\n\n## Message board\n\n")
	if len(notes) == 0 {
		b.WriteString("_No notes yet._\n")
	}
	shown := 0
	for i := len(notes) - 1; i >= 0 && shown < 10; i-- {
		b.WriteString("- ")
		b.WriteString(notes[i].Text)
		b.WriteString(" (`")
		b.WriteString(short(notes[i].Author.String()))
		b.WriteString("`)\n")
		shown++
	}
	b.WriteString("\n## Recent visitors\n\n")
	if len(visits) == 0 {
		b.WriteString("_Nobody yet._\n")
		return b.String()
	}
	shown = 0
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

func short(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "..." + a[len(a)-4:]
}

func renderState() string {
	var b bytes.Buffer
	b.WriteString("{\"room\":")
	b.WriteString(strconv.Quote(RoomID))
	b.WriteString(",\"name\":")
	b.WriteString(strconv.Quote(RoomName))
	b.WriteString(",\"greeting\":")
	b.WriteString(strconv.Quote(greeting))
	b.WriteString(",\"quest\":{\"title\":")
	b.WriteString(strconv.Quote(questTitle))
	b.WriteString(",\"text\":")
	b.WriteString(strconv.Quote(questText))
	b.WriteString(",\"reward\":{\"id\":")
	b.WriteString(strconv.Quote(RewardID))
	b.WriteString(",\"name\":")
	b.WriteString(strconv.Quote(RewardName))
	b.WriteString(",\"model\":")
	b.WriteString(strconv.Quote(RewardModel))
	b.WriteString("}},\"visitorCount\":")
	b.WriteString(strconv.Itoa(len(visits)))
	b.WriteString(",\"visitors\":[")
	first := true
	for i := len(visits) - 1; i >= 0 && len(visits)-i <= 8; i-- {
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString("{\"addr\":")
		b.WriteString(strconv.Quote(visits[i].Visitor.String()))
		b.WriteString(",\"at\":")
		b.WriteString(strconv.FormatInt(visits[i].At, 10))
		b.WriteString("}")
	}
	b.WriteString("],\"board\":[")
	first = true
	for i := len(notes) - 1; i >= 0 && len(notes)-i <= 10; i-- {
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString("{\"addr\":")
		b.WriteString(strconv.Quote(notes[i].Author.String()))
		b.WriteString(",\"text\":")
		b.WriteString(strconv.Quote(notes[i].Text))
		b.WriteString(",\"at\":")
		b.WriteString(strconv.FormatInt(notes[i].At, 10))
		b.WriteString("}")
	}
	b.WriteString("]}")
	return b.String()
}

func renderMe(addr string) string {
	if len(addr) > 64 {
		return "{\"error\":\"bad address\"}"
	}
	var b bytes.Buffer
	b.WriteString("{\"addr\":")
	b.WriteString(strconv.Quote(addr))
	b.WriteString(",\"checkedIn\":")
	b.WriteString(strconv.FormatBool(visited[addr]))
	b.WriteString(",\"notes\":")
	b.WriteString(strconv.Itoa(noteCount[addr]))
	b.WriteString(",\"claimed\":")
	b.WriteString(strconv.FormatBool(claimed[addr]))
	b.WriteString(",\"items\":[")
	for i, it := range inventory[addr] {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.Quote(it))
	}
	b.WriteString("]}")
	return b.String()
}
