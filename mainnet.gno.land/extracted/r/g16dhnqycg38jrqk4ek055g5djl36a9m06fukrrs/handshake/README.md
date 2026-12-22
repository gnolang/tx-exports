# Handshake

Proof on Gno.land that two to eight people agreed on something.

Everyone signs the same short statement on their own device. Signing is free, and nobody needs an account or GNOT. Then one person sends all the signatures to the realm with `Seal`. The realm checks each signature and keeps the statement. After that, any other realm can call `Verified(id)` or `Get(id)`.

Emerge uses it for 1 v 1 results: both players sign the score after every kill and at the end, so nobody can claim a result the other did not see.

## Why it is useful beyond the game

- **No wallet for the signers.** A party is just an ed25519 key made in the browser. Only the person who seals pays gas.
- **No trusted server.** The realm checks the signatures itself with `crypto/ed25519`.
- **Usable from other realms.** `Verified(id)` is one call. A bounty, wager or tournament realm can pay out on a result both sides signed.
- **Updates in place.** Each statement has a `seq`. A later statement about the same topic replaces the earlier one, and an older one is refused. A live score can become the final score.
- **Survives a quitter.** If a player leaves while losing, the other still holds the last score they both signed.

## What gets signed

The parts are joined with newlines:

```
handshake/v1
<app>      1-24 chars: a-z 0-9 -
<topic>    1-64 printable ASCII, e.g. a room code plus a random id
<seq>      0 or more; a higher number replaces a lower one
<body>     1-280 printable ASCII, no backticks
<keys>     2-8 ed25519 public keys, lowercase hex, sorted, comma separated
```

The record id is the first 16 bytes of `sha256("handshake/v1\n<app>\n<topic>\n<keys>")`, written in hex. Nobody but the same keys can write to that id.

## Realm API

| Function | What it does |
|---|---|
| `Seal(app, topic, seq, body, keys, sigs) string` | Checks the signatures, given in key order and comma separated, then stores the statement and returns its id |
| `Verified(id) bool` | Whether that id is sealed |
| `Get(id) (Record, bool)` | The record: app, topic, seq, body, keys, height and who paid |
| `Count(app) int` | Topics sealed for an app |
| `Message(...)`, `RecordID(...)` | The exact text to sign, and the id it gets |
| `Link(key, sig)` / `OwnerOf(key)` | A key can be tied to one address, once, by signing that address |
| `ListJSON(app, limit)`, `GetJSON(id)` | JSON for apps to read |

`Render` shows a home page, `:app/<name>` for an app's results, and `:<id>` for one proof.

A record proves that the holders of those keys agreed. It does not prove the statement is true, and the app name is only a label. Check that the keys are the ones you expect.

## Using it from a web app

[`src/handshake.js`](../../../src/handshake.js) has no game code in it, so you can copy it into another project. It depends on `@noble/curves` and `@noble/hashes`.

```js
import { newKey, joinKeys, sign, check, sealArgs, recordId } from './handshake.js';
const me = newKey();                                  // keep me.secret on the device
const s = { app: 'chess', topic: 'game-42', seq: 1, body: 'White wins', keys: joinKeys([me.key, theirKey]) };
const mine = sign(s, me.secret);                      // send to the other side; they check(s, me.key, mine)
// with both signatures: call the realm's Seal with sealArgs(s, { [me.key]: mine, [theirKey]: theirs })
```

## Tests

```
node test/handshakevec.mjs     # writes handshake_test.gno with signatures made by src/handshake.js
gno test -v .                  # from a folder under gno-src/examples
node test/handshake.mjs        # two players in the game: signing, refusing, final result, a player quitting
```

The contract tests cover sealing, replacing, stale statements, many forgeries, linking and the pages. Two notes for this Gno version:

- It has no `encoding/hex`, so the realm has its own small hex helpers.
- `gno test` reports a type error as a "nil pointer" crash at line 0.

## Deploying

Not deployed yet. The game expects these paths:

- `gno.land/r/g16dhnqycg38jrqk4ek055g5djl36a9m06fukrrs/handshake` on gnoland-1
- `.../v3/handshake` on onyx-1

Until the realm is there, results are still signed by both players and kept on the device as "Signed by both". Once it is deployed, the winner's game seals them automatically. If the winner hasn't sealed after 25 seconds, the other player's game does it. The Seal button in Gno.land, under Recent matches, seals any result still waiting.
