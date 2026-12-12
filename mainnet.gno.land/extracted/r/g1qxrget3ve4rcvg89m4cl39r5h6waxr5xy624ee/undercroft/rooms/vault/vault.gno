// Package vault is the Vault of Three. It only opens for someone carrying
// three things made by three different realms: the Trapdoor's lantern, the
// Foundry's brass key and the Well's token. Inside, you carve your name.
package vault

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"

	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft/rooms/door"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft/rooms/foundry"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft/rooms/well"
)

const showNames = 12

type vault struct{}

type carving struct {
	who    address
	name   string // escaped
	height int64
}

var (
	names   []carving
	carvers = avl.NewTree() // address -> position on the wall
)

func lantern() string {
	return undercroft.ItemID("gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft", "lantern")
}

func (vault) Admit(v *undercroft.Visit) (bool, string) {
	var missing []string
	if !v.Has(lantern()) {
		missing = append(missing, "a lantern (the Trapdoor)")
	}
	if !v.Has(foundry.Key()) {
		missing = append(missing, "a brass key (the Foundry)")
	}
	if !v.Has(well.Token()) {
		missing = append(missing, "a well token (the Riddle Well)")
	}
	if len(missing) == 0 {
		v.Say("Three sockets in the vault door take your lantern, your key and your token. They give them back. The door rolls aside.")
		return true, ""
	}
	return false, "Three empty sockets. Still missing: " + strings.Join(missing, ", ") + "."
}

func (vault) Look(v *undercroft.Visit) string {
	if !v.Ghost() && !carvers.Has(v.Player().String()) {
		carvers.Set(v.Player().String(), len(names))
		names = append(names, carving{who: v.Player(), name: sanitize.InlineText(v.Handle()), height: v.Height()})
		v.Say("You carve your name into the wall: " + v.Handle() + ". You are number " + strconv.Itoa(len(names)) + ".")
	}
	var b strings.Builder
	b.WriteString("A round room cut from one stone. There is no treasure. There are names, carved one under another, ")
	b.WriteString("by everyone who brought the three things here.\n\n")
	from := len(names) - showNames
	if from < 0 {
		from = 0
	}
	for i := len(names) - 1; i >= from; i-- {
		b.WriteString(strconv.Itoa(i+1) + ". " + names[i].name + " _(block " + strconv.FormatInt(names[i].height, 10) + ")_\n")
	}
	if from > 0 {
		b.WriteString("\n_…and " + strconv.Itoa(from) + " older names, worn smooth._")
	}
	return b.String()
}

// Carved is how many names are on the wall.
func Carved() int { return len(names) }

// ID is this room's number in the Undercroft.
var ID int

func init(cur realm) {
	_ = door.ID // the vault is dug behind the Clockwork Door
	ID = undercroft.Dig(cross(cur), 3, 0, "Vault of Three", "Bring a lantern, a key and a token.", vault{})
}
