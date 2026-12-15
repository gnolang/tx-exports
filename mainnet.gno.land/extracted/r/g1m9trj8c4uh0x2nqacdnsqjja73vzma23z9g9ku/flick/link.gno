package flick

import (
	"chain"
	"chain/runtime"
	"crypto/ed25519"
	"encoding/hex"
	"strconv"
)

// CreateLink locks the attached ugnot under a one-time link key. The secret
// half of the key lives only in the link the sender shares, together with the
// returned envelope id. The attached amount minus relayFee goes to the
// recipient; relayFee pays whoever submits the claim, so the recipient needs
// no GNOT. expiryHours 0 means the default. Returns the envelope id.
func CreateLink(cur realm, pubKeyHex string, relayFee int64, expiryHours int64, memo string) int64 {
	assertOpen()
	sent := receiveUgnot(cur)
	pubKeyHex = mustPubKey(pubKeyHex)
	amount := splitFee(sent, relayFee)
	env := newEnvelope(kindLink, cur.Previous().Address(), amount, relayFee, expiryHours, pubKeyHex, memo)
	return env.ID
}

// ClaimLink pays link envelope `id` to `to`. Anyone may submit it: the link
// key's signature over ClaimMessage binds the recipient, and the caller earns
// the relay fee. Works even while paused and after expiry (until refunded).
func ClaimLink(cur realm, id int64, to address, sigHex string) {
	env := getEnvelope(id)
	if env == nil || env.Kind != kindLink {
		panic("no such link envelope (already claimed, cancelled or refunded?)")
	}
	mustRecipient(cur, to)
	sig, err := hex.DecodeString(sigHex)
	if err != nil || len(sig) != 64 {
		panic("bad signature encoding")
	}
	pk, _ := hex.DecodeString(env.Key)
	if !ed25519.Verify(pk, []byte(claimMessage(env.ID, env.Key, to)), sig) {
		panic("invalid signature")
	}

	relayer := cur.Previous().Address()
	removeEnvelope(env)
	noteDelivery(env.Amount)
	send(cur, to, env.Amount)
	send(cur, relayer, env.Fee)
	chain.Emit("Claimed",
		"id", strconv.FormatInt(env.ID, 10),
		"to", to.String(),
		"amount", strconv.FormatInt(env.Amount, 10),
		"relayer", relayer.String(),
	)
}

// ClaimMessage returns the exact bytes the link key must sign to claim
// envelope `id` to `to`. Chain id and package path stop a signature from
// being replayed on another network or deployment; the envelope id stops
// it from being replayed on a later envelope that reuses the key.
func ClaimMessage(id int64, pubKeyHex string, to address) string {
	return claimMessage(id, pubKeyHex, to)
}

func claimMessage(id int64, pubKeyHex string, to address) string {
	return "flick-claim:" + runtime.ChainID() + ":" + selfPath + ":" +
		strconv.FormatInt(id, 10) + ":" + pubKeyHex + ":" + to.String()
}
