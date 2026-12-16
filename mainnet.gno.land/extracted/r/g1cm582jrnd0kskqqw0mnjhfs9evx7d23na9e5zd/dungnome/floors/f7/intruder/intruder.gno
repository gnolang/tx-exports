// Package intruder is a helper realm for floor F7. The F7 checker asks it to
// change a player's motto, so the player's keeper sees a caller that is not
// its owner.
package intruder

// mottoSetter is the part of the F7 Keeper interface the intruder needs.
type mottoSetter interface {
	SetMotto(cur realm, motto string) error
}

// Try changes the motto as this realm. A correct keeper refuses.
func Try(cur realm, k mottoSetter) error {
	return k.SetMotto(cross(cur), "the intruder was here")
}
