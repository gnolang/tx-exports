# Tavern Pledge Board

A public, on-chain commitment board built as a Gno.land realm for the
**Gnome Tavern Hackathon** (DoraHacks).

Make a pledge in public, keep it, mark it done — and cheer on everyone
else's pledges. All state lives in the realm; the board you see on
gnoweb is rendered by the realm itself.

## What it does

- **Make a pledge** — post a commitment (up to 280 characters) with a
  deadline in blocks: `MakePledge(text, deadlineBlocks)`.
- **Keep it** — when you have done what you promised, mark it done:
  `CompletePledge(id)`. Only the author can complete their own pledge.
- **Support others** — publicly attest support for someone else's
  pledge: `SupportPledge(id)`. One support per address per pledge;
  authors cannot support their own pledge.
- **Browse the board** — `Render()` draws the board (newest first,
  with OPEN / OVERDUE / KEPT status and supporter counts), and
  `Render("pledge/<id>")` shows a single pledge with its supporters.

## Realm path

```
gno.land/r/g13v845f4t4wsgqj5skqst9sj2tyucd2zsql935y/pledgeboard
```

(deployer address is a testnet-only project key; the realm targets the
Onyx testnet, chain-id `onyx-1`.)

## Local development

Toolchain: Gno **v1.8.0** (`gno`, `gnokey`, `gnodev`).

```sh
# unit tests
gno test -v .

# local dev chain + gnoweb on http://127.0.0.1:8888
gnodev local <dir-of-this-package>
```

## License

MIT
