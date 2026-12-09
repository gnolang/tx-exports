# affinity, generation 2

The richer successor that never takes over. Generation 1 keeps running and owns every
edge; this realm writes base edges THROUGH it (generation 1's owner registers this realm
with `AllowExtension`), so every reader of generation 1 stays current, and it stores only
what generation 1 lacks: up to 5 tags per edge and a profile (interests, a 280-byte bio,
escaped when shown).

Callable only straight from a wallet: generation 1 attributes forwarded writes to the
signer, which is only guaranteed to be this realm's caller with nothing in between.
`Reader()` is an `affinity.Rich`. Map of the chain: [`../README.md`](../README.md).
