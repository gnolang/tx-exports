# hints

`gno.land/p/nym-mugam001/hints/v0`. Version 0, unaudited.

A realm's functions reach people as bare names and Go types. The chain's
function docs (`vm/qdoc`) give a parameter its name and type and nothing else:
no label, no unit, no list of allowed values. This package lets a realm say
those things once, in code, and publish them as JSON that any wallet, form or
generated client can read.

## Use it in a realm

```go
import "gno.land/p/nym-mugam001/hints/v0"

var h = hints.New(
	hints.Func{
		Name:  "Sign",
		Label: "Sign the guestbook",
		Send:  hints.GNOT(),
		Params: []hints.Param{
			{Name: "message", Label: "Message", Example: "gm from Mugam", MaxLen: 280},
		},
	},
)

func MugamHints() string { return h.JSON() }
```

`MugamHints` is a plain function, so a client reads it with `vm/qeval` and no
transaction. `New` runs once, when the realm is deployed, and encodes the JSON
then; every later read returns the same stored text.

`Send: hints.GNOT()` says the function accepts coins and that people should
see and type the amount in GNOT, while the chain receives ugnot
(1 GNOT = 1,000,000 ugnot). A parameter can carry a unit the same way.

## What the JSON looks like

The example above gives exactly this, on one line:

```json
{"version":1,"funcs":[{"name":"Sign","label":"Sign the guestbook","send":{"display":"GNOT","base":"ugnot","decimals":6},"params":[{"name":"message","label":"Message","example":"gm from Mugam","maxLen":280}]}]}
```

Format version 1. Keys always come in this order, and an optional field that is
empty (or zero, for `maxLen`) is left out:

```
{
  "version": 1,
  "funcs": [{
    "name", "label", "description",
    "send":   {"display", "base", "decimals"},
    "params": [{
      "name", "label", "description", "example",
      "unit":    {"display", "base", "decimals"},
      "choices": [{"value", "label"}],
      "min", "max", "maxLen"
    }]
  }]
}
```

- `name` is always present. `decimals` is always present inside a unit, since
  0 is a real value.
- `min` and `max` are strings holding integers in base units, so no client has
  to trust a float.
- Strings are escaped per RFC 8259. Every control character, U+2028 and U+2029
  are written as escapes, so the text is also safe inside JavaScript source.
  Each byte that is not valid UTF-8 becomes U+FFFD.
- The same input always gives the same bytes.
- A realm with no hints, or a zero `Hints`, gives `{"version":1,"funcs":[]}`.

## Rules New enforces

`New` panics on the first broken rule, naming the function, parameter or
choice at fault, for example
`hints: funcs[0] "Sign": params[0] "message": label is 81 runes, limit 80`.
Because realms build hints in a package variable, bad hints stop the deploy.

| What | Rule |
| --- | --- |
| Functions | at most 64; name is an exported Go identifier, unique |
| Parameters | at most 32 per function; name is a Go identifier, not a keyword, not `_`, unique in its function |
| Text | label up to 80 runes, description 280, example 120; no control characters |
| Units | `Display` and `Base` required, up to 16 runes each; `Decimals` 0 to 18 |
| Choices | at most 32 per parameter; value required, valid UTF-8, up to 120 runes, unique; label up to 80 runes |
| Bounds | `Min` and `Max` optional; digits with an optional leading minus, no plus, no leading zeros, no `-0`; `Min` not above `Max` |
| `MaxLen` | 0 to 65536 bytes; 0 means no limit |

`Decimals` counts decimal places rather than giving a factor, so the shown and
the sent amount always differ by a whole power of ten, from 10^0 to 10^18.

`New` keeps its own copy of everything it is given. Changing the caller's
slices or units afterwards does not change the hints.

## What hints do not do

- They change only what people see. A client still takes the realm, the
  function, the order of arguments and the coins sent from the chain, and
  matches hints to parameters by name. A hint cannot make a client send to a
  different function or move different coins.
- They are written by the realm's author, so they are only as honest as that
  author. A label can still say something misleading.
- Text may hold format characters such as bidi overrides or zero-width
  joiners, which emoji sequences need. Clients must treat all hint text as
  untrusted display text.

## Tests

```
gno test -v ./p/nym-mugam001/hints/v0/
```

The tests check every rule's panic message, golden JSON for the example above
and for an example that sets every field, the escaping of every control byte,
U+2028, U+2029, emoji and invalid UTF-8, that `New` keeps its own copy, and
that the output for 60 generated inputs parses with a strict JSON reader and
decodes back to the input.
