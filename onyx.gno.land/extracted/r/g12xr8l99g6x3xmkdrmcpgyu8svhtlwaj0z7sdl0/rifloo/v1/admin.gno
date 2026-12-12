package rifloo

import "chain"

// The admin (the deployer, captured in init) has exactly two powers:
// pausing writes in an emergency and handing the role to another address.
// The admin cannot edit content, change canon or move funds.

// SetPaused pauses or resumes write functions. Reads and Claim always work.
func SetPaused(cur realm, p bool) {
	if cur.Previous().Address() != admin {
		panic(ErrNotAdmin)
	}
	paused = p
	if p {
		chain.Emit("Paused")
	} else {
		chain.Emit("Resumed")
	}
}

// TransferAdmin hands the admin role to another address.
func TransferAdmin(cur realm, to address) {
	if cur.Previous().Address() != admin {
		panic(ErrNotAdmin)
	}
	if !to.IsValid() {
		panic(ErrInvalidAddress)
	}
	admin = to
	chain.Emit("AdminTransferred", "to", to.String())
}

// Admin returns the current admin address.
func Admin() address { return admin }

// IsPaused reports whether writes are paused.
func IsPaused() bool { return paused }
