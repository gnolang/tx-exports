package blindhat

import (
	"chain"
	"crypto/ed25519"
	"strings"
	"time"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/bhcrypto/v1"
)

// Invite adds invitations until "register by". wallets is one address per
// line; each is sent the starter amount while the gas pot covers it.
// linkKeys holds the 32-byte ed25519 public keys of single-use links.
func Invite(cur realm, id uint64, wallets string, linkKeys []byte) {
	r := mustRound(id)
	r.mustHost(cur)
	r.mustInviting()
	if len(linkKeys)%linkKeyLen != 0 {
		panic("Link keys must be 32 bytes each.")
	}
	for _, line := range strings.Split(wallets, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		who := address(line)
		if !who.IsValid() {
			panic("Not a wallet address: " + line)
		}
		if r.barred(who) {
			panic("That wallet was removed from this round: " + line)
		}
		if _, ok := r.invited[who.String()]; ok {
			continue
		}
		r.invited[who.String()] = "wallet"
		r.pay(cur, who, r.Starter)
		chain.Emit("Invite", "id", idStr(id), "who", who.String())
	}
	for at := 0; at < len(linkKeys); at += linkKeyLen {
		key := string(linkKeys[at : at+linkKeyLen])
		if _, ok := r.links[key]; ok {
			panic("That link key is already in this round.")
		}
		r.links[key] = "open"
	}
}

// Request files a join request through a link. Anyone may send it: the link
// signature over the address and name decides, not the caller. A caller
// other than the joiner is paid the relay fee from the gas pot.
func Request(cur realm, id uint64, who address, name string, linkKey, sig []byte) {
	r := mustRound(id)
	r.mustInviting()
	checkText(name, maxName, "name", false)
	if !who.IsValid() {
		panic("Not a wallet address.")
	}
	if len(linkKey) != linkKeyLen || len(sig) != linkSigLen {
		panic("The link key or signature has the wrong length.")
	}
	use, ok := r.links[string(linkKey)]
	if !ok {
		panic("This link is not part of the round.")
	}
	if use != "open" {
		panic("This link has been used.")
	}
	if r.barred(who) {
		panic("That wallet was removed from this round.")
	}
	_, invited := r.invited[who.String()]
	if _, asked := r.requests[who.String()]; invited || asked {
		panic("That wallet is already invited or has asked.")
	}
	msg := bhcrypto.RequestMessage(r.ref(cur), who.String(), name)
	if !ed25519.Verify(linkKey, msg, sig) {
		panic("The link signature does not hold.")
	}
	r.links[string(linkKey)] = "used"
	req := &request{Addr: who, Name: name, Link: string(linkKey), Status: "pending", At: time.Now().Unix()}
	relayer := cur.Previous().Address()
	if relayer != who && r.pay(cur, relayer, relayFee) {
		req.Relayer = relayer
	}
	r.setRequest(req)
	chain.Emit("Request", "id", idStr(id), "who", who.String())
}

// Approve lets a link joiner register, and sends them the starter amount.
func Approve(cur realm, id uint64, who address) {
	r := mustRound(id)
	req := r.answer(cur, who)
	req.Status = "approved"
	r.setRequest(req)
	r.invited[who.String()] = "link"
	r.pay(cur, who, r.Starter)
	chain.Emit("Approve", "id", idStr(id), "who", who.String())
}

// Decline turns a request down. The link stays used.
func Decline(cur realm, id uint64, who address) {
	r := mustRound(id)
	req := r.answer(cur, who)
	req.Status = "declined"
	r.setRequest(req)
	chain.Emit("Decline", "id", idStr(id), "who", who.String())
}

func (r *round) answer(cur realm, who address) *request {
	r.mustHost(cur)
	r.mustInviting()
	q := r.request(who)
	if q == nil || q.Status != "pending" {
		panic("There is no pending request from that wallet.")
	}
	return q
}

func (r *round) mustInviting() {
	r.mustLive()
	r.mustNotStarted()
	if time.Now().Unix() > r.RegisterBy {
		panic("Registration has closed.")
	}
}
