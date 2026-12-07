// Package sealwax is a reusable commit–reveal engine for Gno realms.
//
// Commit–reveal is the standard way to let many parties choose something
// "at the same time" on a public ledger: sealed-bid auctions, secret
// ballots, rock-paper-scissors, and multi-party randomness all need it.
// Without it, whoever acts last can read everybody else's choice from the
// chain and react to it.
//
// A Round goes through three phases, decided purely by block height so that
// nobody (not even the realm that created it) can stretch or shorten them:
//
//	height <  CommitEnd                  PhaseCommit  - sealed commitments accepted
//	CommitEnd <= height < RevealEnd      PhaseReveal  - openings accepted
//	height >= RevealEnd                  PhaseClosed  - final, results can be read
//
// The reveal phase also ends early as soon as every commitment has been
// opened, because nothing can change any more.
//
// # The seal
//
// A commitment is the lowercase hex SHA-256 of a length-prefixed preimage
// that binds the value to the round and to the committer:
//
//	sealwax/v1|<roundID>|<committer address>|<len(value)>|<value>|<salt>
//
// Binding the round ID prevents replaying an opening in another round (or
// another realm), binding the committer address prevents "copy-cat"
// commitments: Mallory cannot copy Alice's seal and reveal Alice's value
// once Alice has opened hers, because the hash would not match Mallory's
// address. The length prefix keeps the encoding injective for arbitrary
// values. The salt must be 16-128 characters from [0-9A-Za-z_-] and should
// be random (e.g. `openssl rand -hex 16`); without a salt, small value spaces
// such as "yes"/"no" could simply be brute-forced from the hash.
//
// Compute a seal off-chain (recommended) with:
//
//	printf '%s' "sealwax/v1|$ROUND|$ADDR|${#VALUE}|$VALUE|$SALT" | shasum -a 256
//
// (run with LC_ALL=C so ${#VALUE} counts bytes), or with Commitment().
//
// # Who is the committer?
//
// Mutating methods take the calling realm's `cur` as `rlm`, following the
// grc20 teller convention (`_ int, rlm realm`). The committer is always
// rlm.Previous().Address() - i.e. whoever called the realm's crossing
// function - so a realm cannot accidentally let users commit or reveal in
// somebody else's name. In addition, a Round only accepts calls from the
// realm that created it (its "home" realm): if a realm ever leaks a *Round
// pointer, foreign realms still cannot commit, reveal or otherwise mutate it.
//
// # Randomness
//
// Once closed, Seed() mixes every opened (value, salt) pair into a 32-byte
// seed. As long as at least one participant chose their salt honestly at
// random and kept it secret until the commit phase ended, nobody could
// predict the seed. Draw() and Shuffle() turn the seed into unbiased
// numbers and permutations. Note the classic caveat ("selective abort"): a
// participant who reveals last can see the outcome and decide *not* to reveal;
// someone controlling k seats can choose among up to 2^k - 1 outcomes that
// way. Realms should either treat a round that is not Complete() as void
// (reduces the attack to a visible veto; see the dice demo) or require a
// deposit that is forfeited - not paid to an interested party - when a
// commitment is not opened (see the auction demo).
//
// # Seats are first come, first served
//
// MaxEntries bounds the cost of a round, but it also means anyone can fill
// the seats. Realms should gate Commit (allowlists, deposits, fees) when the
// seats matter; the ballot demo supports an optional voter allowlist.
//
// # Limits
//
// Every Round has a hard cap on entries (MaxEntries, default 128, at most
// 1000) and on the revealed value size (MaxValueLen, default 128 bytes,
// at most 4096), so a round cannot be grown into something too expensive
// to read or settle.
package sealwax
