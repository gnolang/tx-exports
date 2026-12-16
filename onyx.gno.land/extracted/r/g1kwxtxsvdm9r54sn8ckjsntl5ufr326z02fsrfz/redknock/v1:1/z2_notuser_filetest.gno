// PKGPATH: gno.land/r/test/redknockrelay
package redknockrelay

import "gno.land/r/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/v1"

// Another realm may not submit for a player: the caller must be a user
// account signing its own transaction. Realm spec 4.10.
func main(cur realm) {
	redknock.SubmitRun(cross(cur), redknock.Today(), "a", 0)
}

// Error:
// redknock: submit from a user account
