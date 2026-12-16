package equipment

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/akkadia/beta/admin"
)

var testAdmin = testutils.TestAddress("betaAdmin")
var testOwner = testutils.TestAddress("betaOwner")
var testOther = testutils.TestAddress("betaOther")

func setupAdmin(cur realm) {
	testing.SetOriginSend(chain.Coins{})
	if admin.GetAdmin() != testAdmin {
		testing.SetOriginCaller(admin.GetAdmin())
		testing.SetRealm(testing.NewUserRealm(admin.GetAdmin()))
		admin.TransferAdmin(cross(cur), testAdmin)
		testing.SetOriginCaller(testAdmin)
		testing.SetRealm(testing.NewUserRealm(testAdmin))
		admin.AcceptAdmin(cross(cur))
	}
	testing.SetOriginCaller(testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
}
