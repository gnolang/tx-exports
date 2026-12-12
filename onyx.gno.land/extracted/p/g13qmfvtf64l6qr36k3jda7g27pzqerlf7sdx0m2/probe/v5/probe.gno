package probe

// Escrow returns the sub-address "task/<id>" of rlm.
func Escrow(_ int, rlm realm, id string) address { return rlm.Sub("task/" + id).Address() }
