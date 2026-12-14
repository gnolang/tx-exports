package templates

import (
	"strconv"
	"strings"

	"gno.land/p/nym-warren001/kit/v1"
)

// MaxOptions is the most options a Node may offer. Choosing one prints the
// player's line, a gift notice, the next node's text and its options, which
// must fit in kit.MaxLines.
const MaxOptions = 5

// Dialogue is a conversation with a character. "talk to <npc>" (or just
// "talk") shows the current node: what the character says and the numbered
// options; "choose <key>" picks one. An option may hand over an item, set a
// flag, and lead to the node named by Next. An empty Next ends the
// conversation, and so does reaching a node without options; the next "talk"
// starts again at Nodes[0]. If the room changes its Nodes while a player is
// mid-conversation, their next "choose" shows them where they now stand
// instead of acting on options they never saw.
//
// Flags:
//   - FlagKey() ("talk-<NPC>") holds the node the player is at while a
//     conversation is open. Only the Dialogue with an open conversation
//     answers "choose", and talking to one character ends the conversation
//     with any other, so a room may hold several characters and "choose"
//     always answers the one the player spoke to last. Flag keys beginning
//     "talk-" therefore belong to Dialogues; a room must not use them.
//   - An option's Grant is given once per player and item kind, remembered
//     in "got-<kind>" (so a character never hands out a pile of maps).
//   - Option.Flag ("key" for key=1, or "key=value") is set when the option
//     is chosen, for the room's own use: ctx.HasFlag("met-warden").
type Dialogue struct {
	NPC   string // the character, e.g. "the Warden"; players reach them by the last word
	Nodes []Node // Nodes[0] opens every conversation
}

// Node is one thing the character says and the replies the player can pick.
type Node struct {
	ID      string   // unique within the Dialogue: a word of [a-z0-9_-], at most 16 bytes
	Text    string   // printed as is; default "<NPC> says nothing."
	Options []Option // at most MaxOptions
}

// Option is one reply the player can choose.
type Option struct {
	Key   string    // what the player types after "choose", e.g. "1"
	Text  string    // the player's line, echoed as "You: <Text>"
	Next  string    // ID of the node to go to; "" ends the conversation
	Grant kit.Grant // an item the character hands over, once per player; zero for none
	Flag  string    // "key" or "key=value" to set when chosen; "key=" clears
}

// Handle handles "talk" (optionally naming the NPC) and, while a
// conversation with this character is open, "choose".
//
// Only the nodes a command shows are checked, so a mistake in a node is
// reported the first time a player reaches it, and a command costs about the
// same however many nodes there are.
func (d Dialogue) Handle(ctx kit.Ctx) (kit.Reply, bool) {
	switch ctx.Verb {
	case "talk":
		if len(ctx.Args) > 0 && !refers(ctx.Args, d.npc()) {
			return kit.Reply{}, false
		}
		key := d.FlagKey()
		return d.talk(ctx.Flags, key, ctx.Flag(key)), true
	case "choose":
		key := d.FlagKey()
		at := ctx.Flag(key)
		if at == "" {
			return kit.Reply{}, false
		}
		return d.choose(ctx, key, at), true
	}
	return kit.Reply{}, false
}

// FlagKey is the per-player flag holding the open conversation's node.
func (d Dialogue) FlagKey() string { return flagKey("talk-", d.npc()) }

// talk and choose take the conversation's flag key and the node it held when
// the command arrived (at), read once: each flag lookup costs gas. talk takes
// only the flags of ctx, because copying a whole kit.Ctx costs gas too.

func (d Dialogue) talk(flags []string, key, at string) kit.Reply {
	i := d.current(at)
	if i < 0 {
		return hangUp(flags, key, kit.Say(sentence(d.npc())+" has nothing to say."))
	}
	n := d.node(i, key)
	r := d.show(kit.Reply{}, n)
	if len(n.Options) > 0 {
		r = r.Then("(choose " + keys(n) + ")")
	}
	return hangUp(flags, key, d.move(key, at, r, n))
}

func (d Dialogue) choose(ctx kit.Ctx, key, at string) kit.Reply {
	i := d.current(at)
	if i < 0 { // the room dropped every node mid-conversation
		return kit.Say(sentence(d.npc()) + " has nothing to say.").Clear(key)
	}
	n := d.node(i, key)
	if n.ID != at || len(n.Options) == 0 {
		// The room changed mid-conversation: the player's node is gone, or
		// offers nothing now. Start again rather than act on a choice among
		// options the player never saw.
		return d.talk(ctx.Flags, key, at)
	}
	o, ok := pickOption(n, ctx.Args)
	if !ok {
		return kit.Say("Choose " + keys(n) + ".")
	}
	r := kit.Say("You: " + orElse(o.Text, o.Key))
	if g, ok := reward(o.Grant, "Dialogue", d.npc()); ok {
		got := flagKey("got-", g.Kind)
		if ctx.HasFlag(got) {
			r = r.Then(sentence(d.npc()) + " has already given you the " + g.Name + ".")
		} else {
			r = give(r, g, sentence(d.npc())+" gives you the "+g.Name+".").Set(got, "1")
		}
	}
	if o.Flag != "" {
		r = r.Set(splitFlag(o.Flag))
	}
	if o.Next == "" {
		return r.Then(sentence(d.npc()) + " nods.").Clear(key)
	}
	next := d.node(d.find(o.Next), key) // node(i) proved it exists
	return d.move(key, at, d.show(r, next), next)
}

// current is the index of the node named at, else 0, so a flag naming a
// node the room has since removed starts over. It is -1 without nodes.
func (d Dialogue) current(at string) int {
	if i := d.find(at); i >= 0 {
		return i
	}
	if len(d.Nodes) == 0 {
		return -1
	}
	return 0
}

// hangUp ends the player's conversations with the room's other characters,
// so that only the one being talked to answers "choose". Every Dialogue
// keeps its conversation under flagKey("talk-", NPC), which is "talk" or
// begins "talk-", and option flags may not use those keys, so the prefix
// finds them all. There is normally at most one to close; the cap keeps the
// reply within kit.MaxFlagSets whatever the stored flags hold.
func hangUp(flags []string, key string, r kit.Reply) kit.Reply {
	for _, f := range flags {
		if !strings.HasPrefix(f, "talk") { // most flags: skip the Cut
			continue
		}
		k, _, _ := strings.Cut(f, "=")
		if k != key && isTalkKey(k) && len(r.Flags) < kit.MaxFlagSets {
			r = r.Clear(k)
		}
	}
	return r
}

// isTalkKey reports whether k is a key flagKey("talk-", ...) can produce.
func isTalkKey(k string) bool { return k == "talk" || strings.HasPrefix(k, "talk-") }

// move records where the player now is: at n while it offers options, or
// nowhere once it does not (the conversation is over). It writes the flag
// only when that changes.
func (d Dialogue) move(key, at string, r kit.Reply, n Node) kit.Reply {
	switch {
	case len(n.Options) > 0 && at != n.ID:
		return r.Set(key, n.ID)
	case len(n.Options) == 0 && at != "":
		return r.Clear(key)
	}
	return r
}

func (d Dialogue) show(r kit.Reply, n Node) kit.Reply {
	r = r.Then(orElse(n.Text, sentence(d.npc())+" says nothing."))
	for _, o := range n.Options {
		r = r.Then("[" + o.Key + "] " + orElse(o.Text, "..."))
	}
	return r
}

func (d Dialogue) find(id string) int {
	if id == "" {
		return -1
	}
	for i, n := range d.Nodes {
		if n.ID == id {
			return i
		}
	}
	return -1
}

func (d Dialogue) npc() string { return orElse(d.NPC, "the stranger") }

// node returns Nodes[i] after checking that every reply it can lead to is
// valid: its ID can be stored in the flag key, its options can be told
// apart, lead to nodes that exist, and mint and set only what kit.Validate
// accepts.
func (d Dialogue) node(i int, key string) Node {
	n := d.Nodes[i]
	bad := func(problem string) {
		fail("Dialogue", d.npc(), "node "+strconv.Itoa(i)+": "+problem)
	}
	if !kit.IsWord(n.ID, kit.MaxFlagKey) {
		bad("ID " + quote(n.ID) + " must be a word of at most 16 bytes")
	}
	for _, m := range d.Nodes[i+1:] { // node i is the first with its ID: find returned it
		if m.ID == n.ID {
			bad("duplicate ID " + quote(n.ID))
		}
	}
	if len(n.Options) > MaxOptions {
		bad("more than " + strconv.Itoa(MaxOptions) + " options")
	}
	for j, o := range n.Options {
		if !kit.IsWord(o.Key, kit.MaxFlagKey) {
			bad("option key " + quote(o.Key) + " must be a word")
		}
		for _, p := range n.Options[:j] {
			if p.Key == o.Key {
				bad("duplicate option key " + quote(o.Key))
			}
		}
		if o.Next != "" && d.find(o.Next) < 0 {
			bad("option " + quote(o.Key) + " leads to unknown node " + quote(o.Next))
		}
		checkGrant(o.Grant, "Dialogue", d.npc())
		if o.Flag == "" {
			continue
		}
		k, v := splitFlag(o.Flag)
		if !kit.IsWord(k, kit.MaxFlagKey) || clean(v, kit.MaxFlagVal) != v {
			bad("bad option flag " + quote(o.Flag))
		}
		if isTalkKey(k) { // hangUp would clear it whenever the player talks to someone
			bad("option flag " + quote(k) + " is reserved for conversations")
		}
	}
	return n
}

// pickOption finds the option whose key the player typed among args, so
// "choose 2" and "choose option 2" both work.
func pickOption(n Node, args []string) (Option, bool) {
	for _, a := range args {
		for _, o := range n.Options {
			if o.Key == a {
				return o, true
			}
		}
	}
	return Option{}, false
}

// keys lists a node's option keys: "1, 2 or 3".
func keys(n Node) string {
	var b strings.Builder
	for i, o := range n.Options {
		switch {
		case i == 0:
		case i == len(n.Options)-1:
			b.WriteString(" or ")
		default:
			b.WriteString(", ")
		}
		b.WriteString(o.Key)
	}
	return b.String()
}

// splitFlag reads an Option.Flag: "key=value", or a bare "key" meaning key=1.
func splitFlag(f string) (key, value string) {
	if k, v, ok := strings.Cut(f, "="); ok {
		return k, v
	}
	return f, "1"
}
