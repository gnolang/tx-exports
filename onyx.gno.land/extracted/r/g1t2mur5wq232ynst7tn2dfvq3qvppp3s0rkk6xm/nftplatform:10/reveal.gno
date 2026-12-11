package nftplatform

import (
	"chain"
	"crypto/sha256"
	"encoding/hex"
)

// CommitSeed stores the hash of the secret that will later derive all traits,
// instant wins, and raffle winners. Deployer-only, once.
func CommitSeed(cur realm, hashHex string) {
	assertDeployer(cur)

	if len(commitHash) > 0 {
		panic("seed has already been committed")
	}

	hash, err := hex.DecodeString(hashHex)
	if err != nil {
		panic("invalid hex seed hash")
	}
	if len(hash) != sha256.Size {
		panic("seed hash must be 32 bytes")
	}

	commitHash = hash

	chain.Emit("CommitSeed", "hash", hashHex)
}

// RevealSeed verifies the secret against the committed hash, marks the
// collection revealed, derives all per-token outcomes, and draws the raffle.
// Deployer-only, once, and only after minting is closed.
func RevealSeed(cur realm, seedHex string) {
	assertDeployer(cur)

	if len(commitHash) != sha256.Size {
		panic("seed has not been committed")
	}
	if revealed {
		panic("seed has already been revealed")
	}
	if !mintingIsClosed() {
		panic("minting must be closed before reveal")
	}

	seed, err := hex.DecodeString(seedHex)
	if err != nil {
		panic("invalid hex seed")
	}

	sum := sha256.Sum256(seed)
	if !bytesEqual(sum[:], commitHash) {
		panic("seed does not match committed hash")
	}
	if len(seed) == 0 {
		panic("seed must not be empty")
	}

	revealedSeed = seed
	revealed = true

	drawRaffle()

	chain.Emit(
		"RevealSeed",
		"seed", seedHex,
		"phase", revealPhase(),
	)
}

// RevealAndDraw is kept as an explicit alias for the combined reveal+draw step.
func RevealAndDraw(cur realm, seedHex string) {
	RevealSeed(cur, seedHex)
}

// --- Getters ---

func IsRevealed() bool { return revealed }

func IsTokenRevealed(tokenID uint64) bool {
	return revealed && tokenExists(tokenID)
}

func RevealedSeed() bool { return revealed }

// CommittedHash returns the committed hash as hex, or an empty string.
func CommittedHash() string {
	if len(commitHash) == 0 {
		return ""
	}
	return hex.EncodeToString(commitHash)
}

func RevealPhase() string { return revealPhase() }

func GetRevealStatusJSON() string {
	return "{" +
		"\"phase\":\"" + revealPhase() + "\"," +
		"\"committed\":" + boolString(len(commitHash) == sha256.Size) + "," +
		"\"revealed\":" + boolString(revealed) +
		"}"
}
