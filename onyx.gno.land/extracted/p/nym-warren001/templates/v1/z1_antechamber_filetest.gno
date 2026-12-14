// Plays the room from the package documentation, the Sphinx's Antechamber,
// with a few lines standing in for the world: they build each kit.Ctx,
// validate each kit.Reply and apply it to one player's flags and inventory.
package main

import (
	"strings"

	"gno.land/p/nym-warren001/kit/v1"
	"gno.land/p/nym-warren001/templates/v1"
)

const self = "gno.land/r/alice/antechamber/v1"

var (
	sphinx = templates.Riddle{
		Prop:     "sphinx",
		Question: `The sphinx purrs: "What has keys but opens no locks?"`,
		Answers:  []string{"piano", "keyboard"},
		Reward:   kit.Grant{Kind: "key", Name: "bone key", Note: "Warm, and faintly humming."},
		Right:    "The sphinx yawns and drops a bone key at your feet.",
	}
	gate = templates.Door{
		Exit:    "north",
		Prop:    "gate",
		Key:     "key",
		Issuer:  self,
		Consume: true,
		Locked:  "An iron gate bars the way north. Its keyhole is shaped like a bone.",
	}
	chest = templates.Container{
		Prop:     "chest",
		Contents: []kit.Grant{{Kind: "coin", Name: "sphinx coin", Note: "Stamped with a smug cat."}},
	}
)

func handle(ctx kit.Ctx) kit.Reply {
	// A deployed room calls kit.Check(ctx, cur) here.
	if r, ok := sphinx.Handle(ctx); ok {
		return r
	}
	if r, ok := gate.Handle(ctx); ok {
		return r
	}
	if r, ok := chest.Handle(ctx); ok {
		return r
	}
	if r, ok := templates.Walk(ctx); ok {
		return r
	}
	return kit.Unknown(ctx)
}

// The stand-in world's records for one player.
var (
	flags, scene []string
	held         []kit.ItemRef
	serial       uint64
)

func play(line string) {
	words := strings.Fields(strings.ToLower(line)) // as the grammar delivers them
	ctx := kit.Ctx{
		World: "gno.land/r/nym-warren001/world/v1",
		Room:  self,
		Actor: "g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh",
		Verb:  words[0],
		Raw:   line,
		Held:  held,
		Flags: flags,
		Scene: scene,
		Exits: []string{"north", "south"},
	}
	for _, w := range words[1:] {
		if w != "a" && w != "an" && w != "the" {
			ctx.Args = append(ctx.Args, w)
		}
	}
	for _, it := range held {
		if ctx.Mentions(it.Kind) {
			ctx.Items = append(ctx.Items, it)
		}
	}
	r := handle(ctx)
	if msg := kit.Validate(r, ctx); msg != "" {
		panic(msg)
	}

	println("> " + line)
	for _, l := range r.Lines {
		println("  " + l)
	}
	for _, s := range r.Takes {
		for i, it := range held {
			if it.Serial == s {
				held = append(held[:i:i], held[i+1:]...)
				println("  (the " + it.Name + " is gone)")
				break
			}
		}
	}
	for _, g := range r.Grants {
		serial++
		held = append(held, kit.ItemRef{Serial: serial, Issuer: self, Kind: g.Kind, Name: g.Name})
	}
	flags, scene = merge(flags, r.Flags), merge(scene, r.Scene)
	if r.Move != "" {
		println("  (you go " + r.Move + ")")
	}
}

// merge applies "k=v" sets and "k=" clears.
func merge(kvs, changes []string) []string {
	for _, ch := range changes {
		k, _, _ := strings.Cut(ch, "=")
		var kept []string
		for _, kv := range kvs {
			if !strings.HasPrefix(kv, k+"=") {
				kept = append(kept, kv)
			}
		}
		if !strings.HasSuffix(ch, "=") {
			kept = append(kept, ch)
		}
		kvs = kept
	}
	return kvs
}

func main() {
	play("go north")
	play("read sphinx")
	play("answer a clock")
	play("answer A piano!")
	play("unlock gate")
	play("unlock gate with key")
	play("go north")
	play("open chest")
	play("search chest")
	play("dance")
	println("flags: " + strings.Join(flags, " "))
	println("scene: " + strings.Join(scene, " "))
}

// Output:
// > go north
//   An iron gate bars the way north. Its keyhole is shaped like a bone.
// > read sphinx
//   The sphinx purrs: "What has keys but opens no locks?"
// > answer a clock
//   That is not the answer.
// > answer A piano!
//   The sphinx yawns and drops a bone key at your feet.
//   You receive the bone key.
// > unlock gate
//   Unlock the gate with what?
// > unlock gate with key
//   You unlock the gate with your bone key.
//   (the bone key is gone)
// > go north
//   (you go north)
// > open chest
//   You open the chest.
//   You take the sphinx coin.
// > search chest
//   The chest is empty.
// > dance
//   You can't dance here.
// flags: riddle-sphinx=solved door-north=open loot-chest=done
// scene: chest=open
