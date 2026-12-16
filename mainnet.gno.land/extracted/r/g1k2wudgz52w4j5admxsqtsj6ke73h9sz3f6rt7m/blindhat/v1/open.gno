package blindhat

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/bhcrypto/v1"
)

// Open publishes the caller's pieces for every card and reveals their salt.
// The realm stores only the hash of the pieces; readers take the pieces from
// the transaction, and a bad one is caught by FlagOpen. After the last Open,
// the round seed is the hash of every member's salt, in registration order.
func Open(cur realm, id uint64, salt, pieces []byte) {
	r := mustRound(id)
	defer r.save()
	r.mustLive()
	if r.StartedAt == 0 {
		panic("The round has not started.")
	}
	who := cur.Previous().Address()
	m := r.member(who)
	if m == nil || m.Out != "" {
		panic("You are not a member of this round.")
	}
	if m.Opened {
		panic("You have opened already.")
	}
	sh := sha256.Sum256(salt)
	if len(salt) != hashBytes || string(sh[:]) != m.SaltHash {
		panic("The salt does not match the one you committed to.")
	}
	n, ok := bhcrypto.PiecesSize(pieces)
	hatN, _ := bhcrypto.HatSize(r.hat)
	if !ok || n != hatN {
		panic("Send one piece for every card.")
	}
	ph := sha256.Sum256(pieces)
	m.Pieces, m.Salt, m.Opened, m.OpenedAt = string(ph[:]), string(salt), true, runtime.ChainHeight()
	r.opened++
	chain.Emit("Open", "id", idStr(id), "who", who.String())

	// Start made sure the hat holds one card per member, so only the last
	// Open needs to unpack every member.
	if r.opened < hatN {
		return
	}
	var all []byte
	for _, a := range r.active() {
		all = append(all, a.Salt...)
	}
	seed := sha256.Sum256(all)
	r.RoundSeed = string(seed[:])
	chain.Emit("Drawn", "id", idStr(id))
}
