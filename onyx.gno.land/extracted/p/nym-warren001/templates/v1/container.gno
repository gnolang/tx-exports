package templates

import (
	"strings"

	"gno.land/p/nym-warren001/kit/v1"
)

// Container is something each player loots once: "open chest", "search
// chest" or "take coin from chest". The first time a player gets it open they
// receive all of Contents (at most kit.MaxGrants items); from then on it is
// empty for them and still full for everyone else. The flag FlagKey()
// ("loot-<Noun>", value "done") remembers who has looted it; a container with
// no Contents sets no flag.
//
// With a Key, opening needs an item of kind Key (minted by Issuer, when set)
// in the player's inventory. The key is not consumed.
//
// Prop, if set, names the scene prop that shows the container. It is shown
// open, room-wide, the first time anyone opens it, so its sprite needs an
// "open" state (chest, book, door, trapdoor); for a barrel or a crate, leave
// Prop empty and set Noun. Players may call the container by its Noun or its
// Prop.
type Container struct {
	Prop     string      // scene prop with an "open" state, e.g. "chest"
	Noun     string      // what players call it; default Prop, else "chest"
	Contents []kit.Grant // what each player finds, at most kit.MaxGrants
	Key      string      // item kind that unlocks it; "" for none
	Issuer   string      // package path of the room that must have minted the key; "" accepts any

	Opened string // on opening; default "You open the chest."
	Empty  string // once looted; default "The chest is empty."
}

// Handle handles "open", "search" and "unlock" naming the container, and
// "take <something> from <container>".
func (c Container) Handle(ctx kit.Ctx) (kit.Reply, bool) {
	var want []string // the words before "from" in a take
	switch ctx.Verb {
	case "open", "search", "unlock":
		if !refers(ctx.Args, c.Prop, c.noun()) {
			return kit.Reply{}, false
		}
	case "take":
		from := index(ctx.Args, "from")
		if from < 0 || !refers(ctx.Args[from+1:], c.Prop, c.noun()) {
			return kit.Reply{}, false
		}
		want = ctx.Args[:from]
	default:
		return kit.Reply{}, false
	}
	c.check()
	key := c.FlagKey()
	if ctx.HasFlag(key) {
		return kit.Say(c.empty()), true
	}
	var r kit.Reply
	if c.Key != "" {
		item, ok := pick(ctx, c.Issuer, c.Key, true)
		if !ok {
			if fake, ok := pick(ctx, "", c.Key, true); ok {
				return kit.Say("Your " + itemName(fake) + " doesn't fit the " + c.noun() + "."), true
			}
			return kit.Say("The " + c.noun() + " is locked."), true
		}
		r = kit.Say("You unlock the " + c.noun() + " with your " + itemName(item) + ".")
	}
	if !c.holds(want) {
		return kit.Say("There is no " + strings.Join(want, " ") + " in the " + c.noun() + "."), true
	}
	// The unlock line already says the container opens, so the default
	// opening line is only needed for one without a lock.
	if c.Opened != "" || c.Key == "" {
		r = r.Then(orElse(c.Opened, "You open the "+c.noun()+"."))
	}
	var names []string
	for _, g := range c.Contents {
		if item, ok := reward(g, "Container", c.noun()); ok {
			r = r.Give(item.Kind, item.Name, item.Note)
			names = append(names, item.Name)
		}
	}
	if len(names) == 0 {
		r = r.Then(c.empty())
	} else {
		r = r.Then("You take "+theList(names)+".").Set(key, "done")
	}
	if c.Prop != "" && ctx.State(c.Prop) != "open" {
		r = r.Show(c.Prop, "open")
	}
	return r, true
}

// Looted reports whether the player in ctx has emptied the container.
func (c Container) Looted(ctx kit.Ctx) bool { return ctx.HasFlag(c.FlagKey()) }

// FlagKey is the per-player flag recording the loot.
func (c Container) FlagKey() string { return flagKey("loot-", c.noun()) }

func (c Container) noun() string { return orElse(c.Noun, orElse(c.Prop, "chest")) }

func (c Container) empty() string { return orElse(c.Empty, "The "+c.noun()+" is empty.") }

func (c Container) check() {
	switch {
	case len(c.Contents) > kit.MaxGrants:
		fail("Container", c.noun(), "at most 3 Contents")
	case c.Prop != "" && !kit.IsWord(c.Prop, maxProp):
		fail("Container", c.noun(), "Prop must be a scene prop name")
	case c.Key != "" && !kit.IsWord(c.Key, kit.MaxKind):
		fail("Container", c.noun(), "Key must be an item kind")
	}
	for _, g := range c.Contents {
		checkGrant(g, "Container", c.noun())
	}
}

// holds reports whether "take <want> from ..." asks for something inside:
// nothing in particular, "all", "everything", or a word of an item's kind
// or name. A player who loots takes everything, so any match will do.
func (c Container) holds(want []string) bool {
	if len(want) == 0 || (len(want) == 1 && (want[0] == "all" || want[0] == "everything")) {
		return true
	}
	for _, g := range c.Contents {
		if g.Kind != "" && (refers(want, g.Kind) || refers(want, words(g.Name)...)) {
			return true
		}
	}
	return false
}
