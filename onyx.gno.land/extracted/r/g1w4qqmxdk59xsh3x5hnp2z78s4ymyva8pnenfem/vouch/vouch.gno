package vouch

// Vouch — an invitation that can be redeemed exactly once, and not by its issuer.
//
// The object is a secret the issuer never puts on chain: the chain holds only
// sha256("vouch/v1|" + secret). Four choices decide whether that is worth
// anything, and each is a place where invite systems quietly leak:
//
//   * the whole digest must be compared, not a prefix. A check that compares the
//     first 8 hex characters accepts any secret that happens to share them, and
//     the entropy of the secret collapses to 32 bits.
//   * a failed attempt must not consume the invitation. Setting Redeemed before
//     the comparison turns a typo into a destroyed code.
//   * the issuer must not be able to redeem its own invitation; a vouch you
//     redeem yourself is a proof of nothing.
//   * the same secret must not be issued twice, or two invitations share one
//     proof and whoever holds it redeems whichever row they like.
//
// The secret must be long enough to survive being the only secret: the digest is
// public on chain, so a four-character code is a brute-force target, not a
// secret. Issue refuses anything shorter than MinSecret bytes.

import (
	"chain/runtime"
	"crypto/sha256"
	"strconv"
)

// MinSecret is the shortest code Issue accepts. The digest is public, so this is
// a brute-force floor, not a style rule.
const MinSecret = 16

// Vouch is one invitation.
type Vouch struct {
	Issuer   string
	Label    string
	Hash     string // hex sha256("vouch/v1|" + secret)
	To       string // redeemer; "" until redeemed
	H        int64  // height of the redemption
	Redeemed bool
	Revoked  bool
}

var vouches []Vouch

func mustVouch(id int) {
	if id < 0 || id >= len(vouches) {
		panic("vouch: no such invitation: " + strconv.Itoa(id))
	}
}

// Issue registers one invitation. The secret is not stored; only its digest is.
func Issue(cur realm, label, secret string) int {
	if label == "" {
		panic("vouch: empty label")
	}
	if len(secret) < MinSecret {
		panic("vouch: the code is shorter than " + strconv.Itoa(MinSecret) + " bytes")
	}
	h := CodeOf(secret)
	for i := 0; i < len(vouches); i++ {
		if vouches[i].Hash == h {
			panic("vouch: that code was already issued")
		}
	}
	vouches = append(vouches, Vouch{
		Issuer: cur.Previous().Address().String(), Label: label, Hash: h})
	return len(vouches) - 1
}

// CodeOf is the only accepted encoding of a secret, exposed so an issuer can
// compute it with the same code path that checks it.
func CodeOf(secret string) string {
	b := sha256.Sum256([]byte("vouch/v1|" + secret))
	return hexOf(b[:])
}

func hexOf(b []byte) string {
	const d = "0123456789abcdef"
	out := make([]byte, len(b)*2)
	for i, v := range b {
		out[i*2] = d[v>>4]
		out[i*2+1] = d[v&15]
	}
	return string(out)
}

// Redeem consumes an invitation with the secret. Every refusal happens before the
// flag is set, so a wrong code leaves the invitation intact.
func Redeem(cur realm, id int, secret string) {
	mustVouch(id)
	if vouches[id].Revoked {
		panic("vouch: the invitation was revoked")
	}
	if vouches[id].Redeemed {
		panic("vouch: the invitation was already redeemed")
	}
	who := cur.Previous().Address().String()
	if who == vouches[id].Issuer {
		panic("vouch: the issuer cannot redeem its own invitation")
	}
	if CodeOf(secret) != vouches[id].Hash {
		panic("vouch: wrong code")
	}
	vouches[id].To = who
	vouches[id].H = runtime.ChainHeight()
	vouches[id].Redeemed = true
}

// Revoke withdraws an unredeemed invitation. The row stays: ids never move, so a
// caller holding id 3 keeps meaning row 3.
func Revoke(cur realm, id int) {
	mustVouch(id)
	if cur.Previous().Address().String() != vouches[id].Issuer {
		panic("vouch: only the issuer can revoke")
	}
	if vouches[id].Redeemed {
		panic("vouch: the invitation was already redeemed")
	}
	if vouches[id].Revoked {
		panic("vouch: the invitation is already revoked")
	}
	vouches[id].Revoked = true
}

// ---- reads ----------------------------------------------------------------

func VouchCount() int { return len(vouches) }

func IssuerOf(id int) string {
	if id < 0 || id >= len(vouches) {
		return ""
	}
	return vouches[id].Issuer
}

func LabelOf(id int) string {
	if id < 0 || id >= len(vouches) {
		return ""
	}
	return vouches[id].Label
}

func HashOf(id int) string {
	if id < 0 || id >= len(vouches) {
		return ""
	}
	return vouches[id].Hash
}

func RedeemedOf(id int) bool {
	return id >= 0 && id < len(vouches) && vouches[id].Redeemed
}

func RedeemerOf(id int) string {
	if id < 0 || id >= len(vouches) {
		return ""
	}
	return vouches[id].To
}

func HeightOf(id int) int64 {
	if id < 0 || id >= len(vouches) {
		return -1
	}
	return vouches[id].H
}

func RevokedOf(id int) bool {
	return id >= 0 && id < len(vouches) && vouches[id].Revoked
}

// VouchedBy is how many invitations this issuer has had redeemed — the number a
// reader would use as a reputation count.
func VouchedBy(issuer string) int {
	n := 0
	for i := 0; i < len(vouches); i++ {
		if vouches[i].Issuer == issuer && vouches[i].Redeemed {
			n++
		}
	}
	return n
}

func Render(path string) string {
	s := "# Vouch\n\nAn invitation that can be redeemed exactly once, and not by its issuer.\n\n"
	if len(vouches) == 0 {
		return s + "No invitations yet.\n"
	}
	s += "| id | label | issuer | state | redeemer |\n|---|---|---|---|---|\n"
	for i := 0; i < len(vouches); i++ {
		v := vouches[i]
		state := "open"
		if v.Redeemed {
			state = "redeemed"
		} else if v.Revoked {
			state = "revoked"
		}
		s += "| " + strconv.Itoa(i) + " | " + v.Label + " | " + v.Issuer + " | " + state +
			" | " + v.To + " |\n"
	}
	return s
}
