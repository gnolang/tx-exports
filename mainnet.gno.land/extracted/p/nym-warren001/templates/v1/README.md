# templates — ready-made room behaviours

`gno.land/p/nym-warren001/templates/v1`

Doors, item gates, containers, riddles, dialogues and combination locks for
Warren rooms. Each template is a plain value with one pure method:

```go
Handle(ctx kit.Ctx) (kit.Reply, bool) // bool: "I handled this command"
```

Templates keep nothing themselves. What a player has done lives in that
player's flags (`ctx.Flags`); what everyone sees lives in the room's scene
state (`ctx.Scene`); the world stores both. A room built only from templates
is stateless: commands in it never write to the room's own realm, so players
pay it no storage deposit.

Chain them in your room's handler, gates before `Walk`:

```go
func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	if r, ok := sphinx.Handle(ctx); ok { return r }
	if r, ok := gate.Handle(ctx); ok { return r }
	if r, ok := chest.Handle(ctx); ok { return r }
	if r, ok := templates.Walk(ctx); ok { return r }
	return kit.Unknown(ctx)
}
```

The package documentation ([`doc.gno`](/p/nym-warren001/templates/v1$source&file=doc.gno))
has the whole room, owner and all; in the repository,
`filetests/z1_antechamber_filetest.gno` plays it through.

The examples here keep templates in package variables, which is fine for a
door or two. But a variable's value is stored in your realm, at your
deposit, and read back object by object in every transaction that uses it;
a function that returns the template is code, and costs neither. So build
anything larger in a function and call it once per command:

```go
func lectern() templates.Riddle {
	return templates.Riddle{Noun: "riddle", Prop: "lectern", Question: "...", Answers: []string{"star"}}
}

func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	lectern := lectern()
	if r, ok := lectern.Handle(ctx); ok { return r }
	return kit.Unknown(ctx)
}
```

Measured on gnodev: the launch library's riddle and ladder built this way
store 2.5 KB less and make a look there 0.13M gas cheaper; the commons'
Warden, a Dialogue of 18 nodes, is about 2M gas cheaper a talk.

A room's owner is the account that signs its `addpkg`: the world accepts no
other. Under `gno test` there is no signer, so give the room an `owner`
function that falls back to your own address, as the launch rooms and the
package documentation do:

```go
func owner(cur realm) address {
	if a := cur.Previous().Address(); a != "" {
		return a
	}
	return "g1..." // your own address
}
```

## Telling the room

A reply's lines are for the player who typed the command. Lines added with
`kit.Reply.Echo` go to everyone else in the room, in the room's own voice:
they read them, marked `»`, before the output of their next command, and a
player who walks in later finds them under "Earlier here". The player who
acted never hears their own echo. Templates do not echo; wrap one to tell
its big moments. A `Riddle` grants its reward only on a player's first
right answer, so this is told once per player:

```go
if r, ok := sphinx.Handle(ctx); ok {
	if len(r.Grants) > 0 {
		r = r.Echo(ctx.Name + " answers the sphinx, who yawns and drops a bone key.")
	}
	return r
}
```

What a bystander then sees:

```
» alice answers the sphinx, who yawns and drops a bone key.
```

At most `kit.MaxEchoes` (2) lines a reply, cut to `kit.MaxEchoLen` (140)
bytes, mid-word, so keep echoes shorter. The world keeps each in the room's log at the deposit of the player
who acted (the line's length and some 50 bytes more: on gnodev a wish at the
commons, a 94-byte echo, stored 142 bytes), so echo what the others should
notice, not every command. The launch rooms echo a wish at the fountain (commons), the
riddle solved (library), the lever and the lens (tinker), the telescope and
the star-stone (observatory) and a portal stepped through (portal hall);
their tests show each one heard.

## The templates

| Template | Players type | Remembers (per player) | Gas per command* |
|---|---|---|---|
| `Walk` | `go <exit>` | nothing | 0.03M |
| `Door` | `go <exit>`, `unlock door [with key]`, `open door` | `door-<exit>` (or scene `Prop=open` when Shared) | 0.6M |
| `ItemGate` | `go <exit>` | nothing | 0.1M |
| `Container` | `open chest`, `search chest`, `take coin from chest` | `loot-<noun>` | 0.8M |
| `Riddle` | `read lectern`, `answer <words>` | `riddle-<noun>` | 0.9M |
| `Dialogue` | `talk to <npc>`, `choose <key>` | `talk-<npc>`, `got-<kind>`, option flags | 1.0–1.2M |
| `Lock` | `dial <code> on <noun>`, `enter <code>` | `lock-<name>` | 0.7M |

\* Measured for the handler call alone, on the most expensive common path
(a right answer with a reward, a gift from a character, ...). Commands a
template does not handle cost it almost nothing: all seven together turn down
an unrelated verb for 0.06M.

### Walk

Moves the player through any exit the room has. A room that declares the `go`
verb receives every movement command, so it needs `Walk` (last) to keep its
ungated exits working. `go` somewhere that is not an exit is left to the room.

```go
if r, ok := templates.Walk(ctx); ok {
	return r
}
return kit.Unknown(ctx)
```

### Door

Gates `go <Exit>` until the player opens it: `unlock door`, `open door`,
`unlock north door with brass key`. With a `Key`, opening needs an item of that
kind, minted by `Issuer` if set; `Consume` burns it (the player must then name
it). `Shared` doors open for everyone through the scene (`Prop=open`, so the
prop's sprite needs an `open` state); others open per player.

```go
var hatch = templates.Door{
	Exit:    "down",
	Prop:    "trapdoor",
	Key:     "key",
	Issuer:  "gno.land/r/bob/forge/v1", // only bob's keys fit
	Consume: true,
	Locked:  "The trapdoor is padlocked. The lock has a forge mark.",
}
```

### ItemGate

Lets a player through `go <Exit>` only while they hold a `Kind` item minted by
`Issuer`. Nothing is consumed: the item is a pass. Because the world stamps
every item with the room that minted it, a gate here can demand a lens that
only someone else's room can make. Set `Issuer`: anyone can deploy a room that
mints "lenses".

```go
var stairs = templates.ItemGate{
	Exit:   "up",
	Issuer: "gno.land/r/nym-warren001/rooms/tinker/v1",
	Kind:   "lens",
	Refuse: "The stair is dark. You would need a lens to see the steps.",
}
```

### Container

Something each player loots once: `open chest`, `search chest`,
`take coin from chest` (or `take all from chest`). The first opening hands over
all `Contents` (up to 3 items); afterwards it is empty for that player and still
full for everyone else. An optional `Key` (from `Issuer`) is needed in the
inventory, not consumed. `Prop` is shown open in the scene the first time anyone
opens it; leave it empty for sprites without an `open` state (barrel, crate).

```go
var chest = templates.Container{
	Prop: "chest",
	Contents: []kit.Grant{
		{Kind: "coin", Name: "gold coin", Note: "Heavy for its size."},
		{Kind: "gem", Name: "ruby"},
	},
	Empty: "Only dust and a smell of pennies.",
}
```

### Riddle

`read lectern` (or `examine`) shows the `Question`; `answer <words>` checks the
words against `Answers`, ignoring case, punctuation and a/an/the. The first
right answer grants `Reward` and, with `Solves`, marks the room solved, once
per player. `answer` names no object, so keep one Riddle per room.

```go
var lectern = templates.Riddle{
	Noun:     "lectern",
	Prop:     "book",
	Question: "I follow you all day but vanish at noon. What am I?",
	Answers:  []string{"shadow", "your shadow"},
	Reward:   kit.Grant{Kind: "feather", Name: "silver feather"},
	Solves:   true,
}
```

### Dialogue

`talk to warden` shows the current node and its options; `choose 2` picks one.
An option can hand over an item (once per player and kind), set a flag for the
room's own logic (`"met-warden"` or `"mood=curious"`), and lead to the node
named by `Next`; an empty `Next`, or a node without options, ends the
conversation. Only the character a player is talking to answers `choose`, and
talking to one character ends the conversation with any other, so a room can
hold several. Flag keys beginning `talk-` belong to Dialogues. At most 5
options per node.

```go
var warden = templates.Dialogue{NPC: "the Warden", Nodes: []templates.Node{
	{ID: "hello", Text: `The Warden looks up. "Lost, traveller?"`, Options: []templates.Option{
		{Key: "1", Text: "How do I build a room?", Next: "build"},
		{Key: "2", Text: "May I have a map?", Next: "hello", Grant: kit.Grant{Kind: "map", Name: "warren map"}},
		{Key: "3", Text: "Goodbye."},
	}},
	{ID: "build", Text: `"Deploy a realm, register it, and dig a door to it."`},
}}
```

### Lock

A combination lock: `dial 4815 on telescope`, `enter 4815`, `dial 4 8 1 5`. The
code is different for every player — `templates.Code(room, player, digits)`,
the first decimal digits of the hex SHA-256 of `room + "|" + address` — so
another room can reveal it as a clue, and players cannot just share it. The
right code grants `Reward`, can `Solve` the room and move the player through
`Move`; with `Move` set the Lock also gates `go <Move>`.

```go
var scope = templates.Lock{
	Name:   "brass dial",
	Noun:   "telescope",
	Digits: 4,
	Reward: kit.Grant{Kind: "chart", Name: "star chart"},
	Solves: true,
}
// In the library, the clue:  templates.Code(observatoryPath, ctx.Actor, 4)
```

## Rules every template follows

- **Every reply passes `kit.Validate`.** The tests drive each template, alone
  and all together, through a battery of commands from players holding
  nothing, genuine items and look-alikes, and validate every reply.
- **Mistakes in configuration panic early**, with a message naming the
  template (`templates: Dialogue "the Warden": node 1: option "2" leads to
  unknown node "bild"`), the first time a command reaches the faulty part. A
  room's first transcript test finds them.
- **Every message has a default.** Set a field to replace it.
- **Flags are budgeted.** The world keeps at most 8 flags per player per room;
  each template documents its keys (`FlagKey()`), derived from its names. Give
  two templates of the same type different names.
- **Issuer is identity.** It is the package path of the room that minted an
  item, stamped by the world and impossible to forge. Leave it empty only when
  an item from anywhere will do.
- **Verbs.** `Spec.Verbs` is what `help` lists and how the world words its
  stock replies (`Answer what?`, `You can't answer that here.`), and the
  first words a mistyped verb is matched against when the handler returns
  `kit.Unknown` (`"tlak" is not a command here. Did you mean talk?`). Any
  verb the world does not own reaches the handler of a listed room, declared
  or not.
  The world always answers `look`, `say`, `emote`, `who`, `inventory`,
  `drop`, `give`, `home`, `help` and the @-commands itself; your handler sees
  `take` only for `take X from Y` or things not on the floor, and `examine`
  only for things that are not items.
- **Gates need the `go` verb.** A room that does not declare `go` is moved by
  the world directly, and its gates never see the command.
- **Gates fail closed.** Door, ItemGate and Lock (with `Move`) check their exit
  on every move, so a gate whose exit could never match (`"North"`, `"n"`,
  `""`) panics instead of quietly letting `Walk` wave everyone through. Name
  exits as the world does: `north`, `up`, never `n` or `u`.
- **`move` means `go`.** The grammar reads `move`, `walk` and `travel` as `go`
  whatever follows (`move rug` is `go rug`), so a room cannot have a verb
  `move`: use `push`, `shift` or `lift`.

## Testing

```sh
cd gno
gno test -v ./p/nym-warren001/templates/v1/
```

The tests run each template inside a small simulated world (`sim_test.gno`)
that builds every `kit.Ctx` and applies every `kit.Reply` the way the world
does, so state machines are checked across many commands and players.
