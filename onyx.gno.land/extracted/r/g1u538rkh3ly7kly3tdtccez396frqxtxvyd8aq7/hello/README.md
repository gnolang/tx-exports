# hello — minimal Gno realm (deployment check)

A minimal "hello world" realm for verifying a deployment to the Gno.land
testnet. Original code written for the Gnome Tavern hackathon preparation;
syntax follows the patterns in the official repo's demo counter realm
(`examples/gno.land/r/demo/counter/`).

## What it does

- `Bump()` — increments a counter, returns the new value.
- `Greeting()` — returns the stored greeting string.
- `Render()` — renders the greeting + bump count (used by gnoweb).

State (`greeting`, `bumps`) is auto-persisted by the realm between calls.

## Status

**Tests PASS in the GnoVM (3/3)** — `gno test -v` 30 Nov 2026: TestBump,
TestGreeting, TestRender all pass. The toolchain is built (`gnokey`, `gno`,
`gnodev` in `~/.go/bin/`). NOT deployed: the test key
`g1u538rkh3ly7kly3tdtccez396frqxtxvyd8aq7` holds 0 testnet GNOT because the
Onyx faucet requires an hCaptcha solve or GitHub OAuth (both need a browser).
Once funded, deploy with the standard add-package flow to the Onyx testnet
and record the deployment link here.

## Files

- `hello.gno` — the realm (package `hello`).
- `gnomod.toml` — module `gno.land/r/hello`, gno `0.9`.
