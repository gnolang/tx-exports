// Package visitor is a helper realm for the P2 guestbook project. The P2
// trial asks it to sign a player's guestbook, so the guestbook sees a second,
// different caller.
package visitor

// signer is the part of the P2 Guestbook interface the visitor needs.
type signer interface {
	Sign(cur realm, msg string) error
}

// Sign signs b as this realm.
func Sign(cur realm, b signer, msg string) error {
	return b.Sign(cross(cur), msg)
}
