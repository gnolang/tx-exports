# affinity, generation 2

The richer successor that never takes over. Generation 1 keeps running and owns every
edge; this realm writes base edges THROUGH it (generation 1's owner registers this realm
with `AllowExtension`), so every reader of generation 1 stays current, and it stores only
what generation 1 lacks: up to 5 tags per edge and a profile (interests, a 280-byte bio,
escaped when shown).

Callable only straight from a wallet: generation 1 attributes forwarded writes to the
signer, which is only guaranteed to be this realm's caller with nothing in between.
`Reader()` is a `rich.Reader` (`p/moul/affinity/rich`).

When generation 1 is paused or frozen, `Set`, `Remove`, `Propose` and `Unmatch` are
refused with the reason and the heir to write to; profiles (this realm's own rows) stay
writable, and reads continue, through generation 1's heir once it registered its reader.
Its own exit mirrors generation 1's: the owner (the deployer) may `Pause(heir)` (one way)
or `Freeze`; that heir may only `Migrate(n)` the tag and profile rows and register where
they went with `SetHeirExt`, after which `Reader()` shows them again. Map of the
chain: [`../README.md`](../README.md).
