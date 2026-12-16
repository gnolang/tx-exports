package templates

import "gno.land/p/nym-warren001/kit/v1"

// Door gates "go <Exit>" until the player opens it with "unlock door" or
// "open door". With a Key, opening needs an item of kind Key, minted by
// Issuer when Issuer is set; holding it is enough. Consume burns the key, so
// the player must name it ("unlock door with key"), because the world only
// lets a room take an item the command named.
//
// A Shared door opens once for everyone: its state is the room's scene state
// Prop=open, so Prop must name a scene prop whose sprite has an "open" state
// (door, trapdoor, chest, book). Otherwise every player opens their own,
// remembered in the flag FlagKey() ("door-<Exit>", value "open").
//
// Players may call the door by its Exit ("unlock north door"), its Prop, or
// simply "door". The last two are ignored when the command also names
// another of the room's exits, so "unlock east door" reaches the east door
// even when a north Door comes first in the handler. The Exit counts
// wherever it appears, so a Door on an exit that is also a preposition
// ("in") hears "open box in corner" too: put the room's other templates
// before such a Door.
type Door struct {
	Exit    string // the exit it gates, e.g. "north"
	Prop    string // the scene prop that shows it, e.g. "door"; required when Shared
	Key     string // item kind that opens it; "" opens without one
	Issuer  string // package path of the room that must have minted the key; "" accepts any
	Consume bool   // burn the key on use
	Shared  bool   // one door for everyone (scene state) rather than one per player (flag)

	Locked   string // refusal while shut; default "The door is locked." ("closed" without a Key)
	Unlocked string // when it opens; default "You unlock the door with your <key>." ("You open the door.")
	Opened   string // when opening an open door; default "The door is already open."
}

// Handle handles "go <Exit>", and "unlock"/"open" naming the door.
func (d Door) Handle(ctx kit.Ctx) (kit.Reply, bool) {
	switch {
	case ctx.Verb == "go":
		// Checked on every move, not just moves through Exit: an Exit the
		// grammar can never deliver ("North", "") would otherwise leave the
		// way to Walk without a word.
		d.check()
		if goal(ctx) != d.Exit {
			return kit.Reply{}, false
		}
		if !d.IsOpen(ctx) {
			return kit.Say(d.locked()), true
		}
		return through(ctx, d.Exit), true
	case (ctx.Verb == "unlock" || ctx.Verb == "open") && d.named(ctx):
		d.check()
		return d.open(ctx), true
	}
	return kit.Reply{}, false
}

// IsOpen reports whether the door is open for the player in ctx; a room's
// describe func can use it.
func (d Door) IsOpen(ctx kit.Ctx) bool {
	if d.Shared {
		return ctx.State(d.Prop) == "open"
	}
	return ctx.Flag(d.FlagKey()) == "open"
}

// FlagKey is the per-player flag of a door that is not Shared.
func (d Door) FlagKey() string { return flagKey("door-", d.Exit) }

func (d Door) open(ctx kit.Ctx) kit.Reply {
	if d.IsOpen(ctx) {
		return kit.Say(orElse(d.Opened, "The "+d.noun()+" is already open."))
	}
	var r kit.Reply
	if d.Key == "" {
		r = kit.Say(orElse(d.Unlocked, "You open the "+d.noun()+"."))
	} else {
		key, ok := pick(ctx, d.Issuer, d.Key, !d.Consume)
		if !ok {
			return kit.Say(d.refuse(ctx))
		}
		r = kit.Say(orElse(d.Unlocked, "You unlock the "+d.noun()+" with your "+itemName(key)+"."))
		if d.Consume {
			r = r.Take(key)
		}
	}
	if d.Shared {
		return r.Show(d.Prop, "open")
	}
	return r.Set(d.FlagKey(), "open")
}

// refuse explains why the player could not open the door: the key they
// named comes from the wrong room, they hold the right key but did not name
// it (only possible when Consume is set), the only key they hold comes from
// the wrong room, or they have no key at all.
func (d Door) refuse(ctx kit.Ctx) string {
	fake, ok := ctx.Named(d.Key) // open found no genuine key, so a named one is fake
	if !ok {
		if _, held := pick(ctx, d.Issuer, d.Key, true); held {
			return sentence(ctx.Verb) + " the " + d.noun() + " with what?"
		}
		fake, ok = pick(ctx, "", d.Key, true)
	}
	if ok {
		return "Your " + itemName(fake) + " doesn't fit the " + d.noun() + "."
	}
	return d.locked()
}

// named reports whether an "unlock"/"open" command is about this door: it
// names the door's Exit, or its Prop or the word "door" but none of the
// room's other exits.
func (d Door) named(ctx kit.Ctx) bool {
	if refers(ctx.Args, d.Exit) {
		return true
	}
	if !refers(ctx.Args, d.Prop, "door") {
		return false
	}
	for _, exit := range ctx.Exits {
		if exit != d.Exit && refers(ctx.Args, exit) {
			return false
		}
	}
	return true
}

func (d Door) noun() string { return orElse(d.Prop, "door") }

func (d Door) locked() string {
	switch {
	case d.Locked != "":
		return d.Locked
	case d.Key == "":
		return "The " + d.noun() + " is closed."
	}
	return "The " + d.noun() + " is locked."
}

func (d Door) check() {
	switch {
	case !exitWord(d.Exit):
		fail("Door", d.Exit, "Exit must be an exit name, spelled as the world spells it (north, not n)")
	case d.Shared && !kit.IsWord(d.Prop, maxProp):
		fail("Door", d.Exit, "a Shared door needs a scene Prop")
	case d.Key != "" && !kit.IsWord(d.Key, kit.MaxKind):
		fail("Door", d.Exit, "Key must be an item kind")
	}
}

// ItemGate lets a player through "go <Exit>" only while they hold an item of
// kind Kind minted by Issuer. Nothing is consumed: the item is a pass.
//
// This is how rooms by different authors compose. The world stamps every
// item with the package path of the room that minted it, and no room can
// forge another's stamp, so a gate here can demand a brass lens that only the
// tinker's workshop, deployed by someone else, knows how to make.
//
// Set Issuer: with Issuer empty, a lens from any room will do, and anyone can
// deploy a room that mints lenses. Kind "" accepts any item from Issuer.
// ItemGate uses no flags.
type ItemGate struct {
	Exit   string // the exit it gates
	Issuer string // package path of the room that must have minted the pass
	Kind   string // item kind of the pass
	Refuse string // refusal; default "You need a <kind> to pass."
}

// Handle handles "go <Exit>".
func (g ItemGate) Handle(ctx kit.Ctx) (kit.Reply, bool) {
	if ctx.Verb != "go" {
		return kit.Reply{}, false
	}
	// Checked on every move, for the reason Door gives.
	switch {
	case !exitWord(g.Exit):
		fail("ItemGate", g.Exit, "Exit must be an exit name, spelled as the world spells it (north, not n)")
	case g.Kind != "" && !kit.IsWord(g.Kind, kit.MaxKind):
		fail("ItemGate", g.Exit, "Kind must be an item kind")
	}
	if goal(ctx) != g.Exit {
		return kit.Reply{}, false
	}
	if g.Allows(ctx) {
		return through(ctx, g.Exit), true
	}
	return kit.Say(g.refuse(ctx)), true
}

// Allows reports whether the player in ctx holds a pass.
func (g ItemGate) Allows(ctx kit.Ctx) bool {
	_, ok := pick(ctx, g.Issuer, g.Kind, true)
	return ok
}

func (g ItemGate) refuse(ctx kit.Ctx) string {
	switch {
	case g.Refuse != "":
		return g.Refuse
	case g.Kind == "":
		return "You may not pass."
	}
	if fake, ok := pick(ctx, "", g.Kind, true); ok {
		return "Your " + itemName(fake) + " doesn't work here: it was made in the wrong room."
	}
	return "You need " + an(g.Kind) + " to pass."
}
