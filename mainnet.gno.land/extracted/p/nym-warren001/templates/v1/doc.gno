// Package templates provides ready-made behaviours for Warren rooms: a Door
// that wants a key, an ItemGate that checks which room made an item, a
// Container each player loots once, a Riddle, a Dialogue with a character,
// and a combination Lock whose code is different for every player.
//
// Every template is a plain value with a pure method
//
//	Handle(ctx kit.Ctx) (kit.Reply, bool)
//
// that reports whether it handled the command. Templates keep nothing
// themselves: what one player has done lives in that player's flags
// (ctx.Flags), what everyone sees lives in the room's scene state
// (ctx.Scene), and the world stores both. A room built only from templates
// is therefore stateless: commands in it write nothing to the room's own
// realm, so players pay it no storage deposit.
//
// # A complete room
//
// A sphinx guards a gate; answer her riddle to get the key, then loot the
// chest beyond. Three templates and Walk make the whole room:
//
//	package antechamber
//
//	import (
//		"gno.land/p/nym-warren001/kit/v1"
//		"gno.land/p/nym-warren001/templates/v1"
//		world "gno.land/r/nym-warren001/world/v1"
//	)
//
//	const self = "gno.land/r/alice/antechamber/v1"
//
//	var (
//		sphinx = templates.Riddle{
//			Prop:     "sphinx",
//			Question: `The sphinx purrs: "What has keys but opens no locks?"`,
//			Answers:  []string{"piano", "keyboard"},
//			Reward:   kit.Grant{Kind: "key", Name: "bone key", Note: "Warm, and faintly humming."},
//			Right:    "The sphinx yawns and drops a bone key at your feet.",
//		}
//		gate = templates.Door{
//			Exit:    "north",
//			Prop:    "gate",
//			Key:     "key",
//			Issuer:  self, // a key from any other room won't fit
//			Consume: true,
//			Locked:  "An iron gate bars the way north. Its keyhole is shaped like a bone.",
//		}
//		chest = templates.Container{
//			Prop:     "chest",
//			Contents: []kit.Grant{{Kind: "coin", Name: "sphinx coin", Note: "Stamped with a smug cat."}},
//		}
//	)
//
//	func init(cur realm) {
//		world.RegisterRoom(cross(cur), kit.Spec{
//			Owner: owner(cur), // you: the account that signs the addpkg
//			Title: "The Sphinx's Antechamber",
//			Blurb: "A sphinx dozes before an iron gate. A chest sits in the corner.",
//			Scene: "bg=brick;floor=sand;prop=gate:door@4,0;prop=sphinx:statue@3,3;prop=chest@9,4",
//			Verbs: "go,read,answer,unlock,open,search",
//		}, nil, handle)
//	}
//
//	// gno test loads packages with no signer, and the world refuses an
//	// empty owner, so under test the room is yours by address.
//	func owner(cur realm) address {
//		if a := cur.Previous().Address(); a != "" {
//			return a
//		}
//		return "g1..." // your own address
//	}
//
//	func handle(cur realm, ctx kit.Ctx) kit.Reply {
//		kit.Check(ctx, cur)
//		if r, ok := sphinx.Handle(ctx); ok {
//			return r
//		}
//		if r, ok := gate.Handle(ctx); ok { // gates before Walk
//			return r
//		}
//		if r, ok := chest.Handle(ctx); ok {
//			return r
//		}
//		if r, ok := templates.Walk(ctx); ok {
//			return r
//		}
//		return kit.Unknown(ctx)
//	}
//
// In the repository, filetests/z1_antechamber_filetest.gno plays this room
// through.
//
// # Telling the room
//
// A reply's Lines are for the player who typed the command. Lines added
// with kit.Reply.Echo go to everyone else in the room, in the room's own
// voice, before the output of their next command ("» alice answers the
// sphinx, ..."). Templates do not echo; wrap one to tell its big moments.
// A Riddle grants its reward only on a player's first right answer, so this
// is told once per player:
//
//	if r, ok := sphinx.Handle(ctx); ok {
//		if len(r.Grants) > 0 {
//			r = r.Echo(ctx.Name + " answers the sphinx, who yawns and drops a bone key.")
//		}
//		return r
//	}
//
// At most kit.MaxEchoes lines a reply, of kit.MaxEchoLen bytes. The world
// keeps each in the room's log at the deposit of the player who acted, so
// echo what the others should notice, not every command.
//
// # Rules every template follows
//
//   - Every reply passes kit.Validate. A configuration mistake (an item kind
//     that is not a word, a dialogue option leading to a node that does not
//     exist, ...) panics with a "templates: " message as soon as a command
//     reaches the faulty part, so a room's transcript tests catch it.
//   - Every message has a default; set the field to replace it.
//   - Spec.Verbs is what help lists and how the world words its stock
//     replies ("Answer what?"), and the first words a mistyped verb is
//     matched against when the handler returns kit.Unknown ("tlak" is not a
//     command here. Did you mean talk?). Any verb the world does not own
//     reaches the handler of a listed room, declared or not. The world answers look,
//     say, emote, who, inventory, drop, give, home, help and the
//     @-commands itself; the handler sees take only for "take X from Y" or
//     things not on the floor, and examine only for things that are not
//     items.
//   - A template that gates "go <exit>" only sees that command when the room
//     declares the "go" verb; otherwise the world moves players itself. Put
//     gates before Walk. Gates check their exit on every move, so one that
//     could never match ("North" or "n" instead of "north") panics rather
//     than quietly leaving the way open.
//   - The grammar reads move, walk and travel as go, always ("move rug" is
//     "go rug"), so a room cannot have a verb move: use push, shift or lift.
//   - Each template documents the flag keys it uses (see the FlagKey
//     methods). The world keeps at most kit.MaxFlags flags per player per
//     room, so keep a room's templates within that budget, and give two
//     templates of the same type different names.
//   - Issuer is the package path of the room that must have minted an item.
//     The world stamps it on every item and no room can forge it, but anyone
//     can deploy a room that mints a "key": leave Issuer empty only when any
//     key will do.
package templates
