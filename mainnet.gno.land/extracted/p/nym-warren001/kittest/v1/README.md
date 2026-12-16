# kittest: transcript tests for Warren rooms

A Warren room is a realm that strangers' commands run through. The natural way
to test one is to play it: join, walk in, pull the lever, and check what the
world says back. `kittest` lets you write that session down as a transcript
and replay it in `gno test`.

```
alice> @join alice
alice> go east
  == Dusty Study ==
alice> pull lever
  floor drops away
```

kittest only *reads* transcripts. Playing them means calling the world realm,
and a `/p/` package cannot import a realm, so the loop that does it lives in
your room's `_test.gno` (twenty lines, below). kittest never imports
`testing`, so it is an ordinary deployable package.

## Script format

| Line | Meaning |
|---|---|
| blank, or first non-blank character `#` | ignored |
| `alice> look` | a step: `alice` runs `world.Do("look")` |
| `alice> @join alice` | a step: `alice` runs `world.Join("alice")` |
| `alice> @dig from dir to [back]` | a step: `alice` runs `world.Dig(from, dir, to, back)`; `back` is optional |
| indented `text` | the output of the step above must contain `text`, after the previous expectation's text |
| indented `!text` | the step above must panic with a message containing `text` (and expects no output) |
| indented `\text` | expect `text` literally, for output that starts with `!`, `#` or `\` |

- **Actors** are names of 1 to 20 of `a-z 0-9 _ -` (`alice`, `bob-2`),
  starting with a letter or digit and not ending in `_` (`TestAddress` pads
  names with `_`, so `bob_` would be `bob`). Each is its own account:
  `kittest.Addr("alice")` is `testutils.TestAddress("alice")`, so alice is
  the same account in every package's tests. An actor can also be a real
  address (`g1h32vs2...882s> @dig ...`), to act as your room's owner.
- **Expectations** are substrings, matched in order without overlapping. Pin
  what the step is about (`floor drops away`), not every line of output.
- Every other command, including `@source` and `@exits`, is an ordinary
  `Do`. `@join` and `@dig` are the only directives.
- A mistake in the script panics with its line number, e.g.
  `kittest: line 12: expectation before any command`, so a typo can never
  make a test quietly check less.

## The test loop

This is the canonical loop, verified on gno v1.8.1 against a mock of the
world realm with the API of `docs/design-core.md` §9.2. It goes in your
room's package, next to the room:

```go
func TestTranscript(cur realm, t *testing.T) {
	for _, s := range kittest.Parse(transcript) {
		testing.SetRealm(testing.NewUserRealm(kittest.Addr(s.Actor)))
		out := ""
		abort := revive(func() {
			switch s.Kind {
			case "join":
				out = world.Join(cross(cur), s.Command)
			case "dig":
				f := append(strings.Fields(s.Command), "") // f[3] is back, or ""
				world.Dig(cross(cur), f[0], f[1], f[2], f[3])
			default:
				out = world.Do(cross(cur), s.Command)
			}
		})
		if diff := s.Check(out, abort); diff != "" {
			t.Fatal(diff)
		}
	}
}
```

How each piece works:

- **`cur realm`.** A test function may take `cur realm` first; that is the
  test's own realm, which `cross(cur)` crosses from.
- **`testing.SetRealm(testing.NewUserRealm(addr))`** makes the next crossing
  call look like a user's MsgCall: inside the world, `cur.Previous()` is a
  user realm with `IsUserCall()` true and `Address()` equal to `addr`. That
  is exactly what `Join`, `Do` and `Dig` require, so each step really runs as
  its actor.
- **`revive(fn)`** runs `fn` and returns the value of a panic that crossed a
  realm boundary on the way out, or `nil`. It is how a test observes the
  world refusing something. It exists only in tests for now.
- **`s.Check(out, abort)`** returns `""` when the step did what the script
  says, or a report like this one, ready for `t.Fatal`:

  ```
  line 9: alice> go east
    want, in order:
      ok      "== Dusty Study =="
      MISSING "Exits: west"
    got:
      | == Dusty Study ==
      | A cramped study. Dust motes drift in a beam of light.
      | Exits: north
  ```

  It also reports a panic the script didn't expect (with its message), a
  panic with the wrong message, and an expected panic that never came.

## Testing your room against the real world

1. **Write the room.** It registers itself with the world from `init`:

   ```go
   package study

   import (
   	"gno.land/p/nym-warren001/kit/v1"
   	world "gno.land/r/nym-warren001/world/v1"
   )

   func init(cur realm) {
   	world.RegisterRoom(cross(cur), kit.Spec{
   		Owner: owner(cur), // you: the account that signs the addpkg
   		Title: "Dusty Study",
   		Blurb: "A cramped study. Dust motes drift in a beam of light.",
   		Verbs: "pull,teleport",
   	}, nil, handle)
   }

   // gno test loads packages with no signer, and the world refuses an
   // empty owner, so under test the room is yours by address.
   func owner(cur realm) address {
   	if a := cur.Previous().Address(); a != "" {
   		return a
   	}
   	return "g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s" // your own address
   }

   func handle(cur realm, ctx kit.Ctx) kit.Reply {
   	kit.Check(ctx, cur)
   	switch {
   	case ctx.Is("pull", "lever"):
   		return kit.Say("Click. The floor drops away beneath you!")
   	case ctx.Verb == "teleport":
   		return kit.Say("Whoosh!").Go("throne-room") // not an exit of ours
   	}
   	return kit.Unknown(ctx)
   }
   ```

   Use your own address in `owner`. On chain the world accepts only the
   account that signs the `addpkg` as the room's owner, so the fallback
   never applies there; under `gno test` it makes the room yours, and your
   address is the actor that digs its way in. If another package's tests
   will import your room, start `init` with
   `if world.RoomOwner(cur.PkgPath()) != "" { return }`: `gno test` shares
   loaded packages between the packages it tests, so `init` can run twice
   there (never on chain).

2. **Write the transcript and the loop** in `study_test.gno` in the same
   package. `gno test` runs the room's `init` first, under the room's real
   package path from its `gnomod.toml`, so the room is registered before the
   first step. It starts unconnected, so the script's first job is to dig a
   way in, acting as the owner. The script names rooms by slug: the last
   part of the path before `/vN` (`study` for `gno.land/r/you/study/v1`),
   with `-2`, `-3` added if it is taken (`commons`, `library`, `tinker`,
   `observatory` and `portalhall` are reserved). `@dig`, `Dig` and every
   read accept the path or the slug.

   ```go
   package study

   import (
   	"strings"
   	"testing"

   	"gno.land/p/nym-warren001/kittest/v1"
   	world "gno.land/r/nym-warren001/world/v1"
   )

   const transcript = `
   # The owner connects the study to the spawn room. An address as the
   # actor acts as that real account.
   g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @join author
   g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig threshold east study west

   alice> @join alice
     == The Threshold ==
   alice> go east
     == Dusty Study ==
     Exits: west
   alice> pull lever
     floor drops away
   # The world refuses a reply that moves through an exit the room lacks.
   alice> teleport
     !move through an exit this room does not have
   bob> look
     !join first
   `

   // TestTranscript: the loop above.
   ```

3. **Run it** from the workspace root: `gno test -v ./r/<you>/study/v1/`.
   Inside the Warren repository the world and every package it uses resolve
   from disk through `gno/gnowork.toml`; that is the simplest place to
   develop a room. Outside it, run
   `gno mod download -remote-overrides gno.land=https://rpc.onyx.testnets.gno.land:443`
   in your room's directory, and run it again after every new import, test
   files included. `gno test` cannot take the override: it fetches anything
   still missing from `rpc.gno.land`, which fails with
   `package "gno.land/p/nym-warren001/kittest/v1" is not available` while
   the Warren is not deployed there.

Each `gno test` run starts from fresh state, so the world your test sees
holds only The Threshold, your room, and whatever the transcript builds. The
Threshold is that world's spawn, so `@join` and `home` lead there; on chain
the launch makes the commons the spawn (`world.SetSpawn`), and newcomers
arrive beside the Warden, one step north of the Threshold. To
test how your room composes with another (an `ItemGate` on another room's
item, say), import that room for its side effect
(`_ "gno.land/r/.../library/v1"`) so its `init` registers it too, and dig to
it in the script.

## What the others hear

A reply's echoes (`kit.Say(...).Echo(...)`, at most `kit.MaxEchoes`) reach
the others in the room at their next command, before its own output, each
marked as the room's words with `» `; the player whose command set them off
does not hear them back. To test one, put a second actor in the room and
give them a command:

```
alice> knock
  You knock on the trapdoor. Something knocks back.
bob> look
  » alice knocks on the trapdoor. Something knocks back.
  == Dusty Study ==
```

A player who walks in later finds the room's last lines under "Earlier
here:", echoes among them. The launch rooms' transcripts test each of their
echoes this way, with a bystander: the wish at the fountain
(`rooms/commons/v1/commons_test.gno`), the riddle solved
(`library_test.gno`), the lever and the lens (`tinker_test.gno`), the
telescope and the star-stone (`observatory_test.gno`) and a portal stepped
through (`portalhall_test.gno`).

## Testing with the launch rooms

To test a room that works with the Star Chart (a gate that wants the
observatory's star chart, say), import the quest's rooms for their inits:

```go
_ "gno.land/r/nym-warren001/rooms/library/v1"
_ "gno.land/r/nym-warren001/rooms/observatory/v1"
_ "gno.land/r/nym-warren001/rooms/tinker/v1"
```

Under `gno test` they belong to `g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s`
and arrive unconnected. The Threshold is open there, and an open room gives
each account that does not own it one exit, so their owner digs one way in
and chains the rest from the library; your room takes its own exit:

```
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig threshold west library east
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library up observatory down
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library north tinker south
g1yours...> @dig threshold east yourroom west
```

The telescope's code is different for every player:
`templates.Code("gno.land/r/nym-warren001/rooms/observatory/v1", kittest.Addr("alice"), 4)`.
Put a placeholder such as `{alice}` in the script and replace it before
parsing, with `strings.NewReplacer("{alice}", code).Replace(transcript)`.

The launch rooms' own tests are external packages (`package library_test`)
for one reason: they dig the Threshold's exits as its owner, the world's
admin (the commons' and the observatory's also make the commons the spawn,
as the launch does), and a test function in the room's own package runs as
the room's realm. A builder's room needs none of that; the in-package loop
above works.

## What revive does and does not do (gno v1.8.1)

Verified with a mock world realm and rooms:

- `revive` returns the panic value as is: a `string` for `panic("...")` (all
  of the world's refusals), an `error` for `panic(err)`, a runtime error for
  a bug such as an index out of range. `Check` turns any of them into text.
  Two values it cannot tell apart: a panic with a value of some other type
  (say `type refusal string`) reads as `(unhandled)`, and `revive` returns
  `nil` for `panic(nil)`, which looks like a call that returned.
- A plain `defer func() { recover() }()` does **not** catch a panic that
  crossed a realm boundary; only `revive` does. Conversely, `revive` does not
  catch a panic raised in the test's own realm: that one fails the test.
- `revive` catches the abort but does **not** roll state back the way a
  failed transaction does on chain. Whatever the call wrote before it
  panicked stays written. And when the panic starts in another realm (your
  handler panicking inside `world.Do`), the deferred calls of the realms it
  unwinds through (the world's) do not run; your handler's own defers do.
- So `!` steps are safe anywhere for the world's refusals, which come before
  it applies anything: `!join first`, a bad `@dig`, a reply that breaks the
  contract (`!too many lines`). A step that makes your own handler panic
  leaves the world as it was mid-call. The world clears its re-entrancy lock
  at the start of every user call (a user call is always the outermost
  frame), so later steps still run, but keep such a step last.
- Each `gno test` run starts from fresh state; the test functions of one run
  share it, in order.

## API

```go
type Step struct {
	Line    int      // line of the command in the script, from 1
	Actor   string   // who types it: "alice"
	Kind    string   // "do" | "join" | "dig"
	Command string   // do: the command; join: the name; dig: "from dir to back"
	Expect  []string // substrings expected in order in the output
	Panics  string   // non-empty: the call must panic with a message containing this
}

func Parse(script string) []Step                  // panics "kittest: line N: ..." on a bad line
func (s Step) Check(got string, abort any) string // "" if ok, else a readable report
func Addr(name string) address                    // testutils.TestAddress(name), or name if it is an address
```
