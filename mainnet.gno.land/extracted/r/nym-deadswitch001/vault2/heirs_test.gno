// M2 tests: heir registration. Table 4 of docs/TEST-PLAN.md, the registration
// half (H5, H6, O5). The claim tests (H1-H4, H7) arrive with funds custody.
package vault2

import (
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestSharesCannotExceedTheVault(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("howner1")
	h1 := testutils.TestAddress("heir1")
	h2 := testutils.TestAddress("heir2")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")

	// H5: an over-allocation is refused at registration, not at claim time.
	AddHeir(cross(cur), id, h1, 6000)
	uassert.Equal(t, int64(6000), ShareOf(id, h1), "first share registered")
	uassert.AbortsWithMessage(t, cur, "heir shares would exceed 100%", func() {
		AddHeir(cross(cur), id, h2, 5000)
	})
	uassert.False(t, IsHeir(id, h2), "H5: rejected share was not stored")

	// The exact total is allowed: shares may sum to precisely 100%.
	AddHeir(cross(cur), id, h2, 4000)
	uassert.Equal(t, int64(10000), mustVault(id).shareSum(), "H5: sums to exactly 100%")
}

func TestHeirRegistrationRules(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("howner2")
	h1 := testutils.TestAddress("heir3")
	stranger := testutils.TestAddress("hstranger")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")

	// The owner cannot be an heir of their own vault.
	uassert.AbortsWithMessage(t, cur, "the owner cannot be their own heir", func() {
		AddHeir(cross(cur), id, owner, 1000)
	})
	// Shares must be positive and whole-vault-bounded.
	uassert.AbortsWithMessage(t, cur, "share must be positive", func() {
		AddHeir(cross(cur), id, h1, 0)
	})
	uassert.AbortsWithMessage(t, cur, "share exceeds the whole vault", func() {
		AddHeir(cross(cur), id, h1, 10001)
	})
	// H6: the same heir twice would silently double their claim.
	AddHeir(cross(cur), id, h1, 5000)
	uassert.AbortsWithMessage(t, cur, "heir already registered", func() {
		AddHeir(cross(cur), id, h1, 5000)
	})
	// A stranger cannot name heirs.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "only the vault owner", func() {
		AddHeir(cross(cur), id, stranger, 10000)
	})
}

func TestHeirsFreezeWhenTheVaultAges(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("howner3")
	h1 := testutils.TestAddress("heir4")
	h2 := testutils.TestAddress("heir5")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddHeir(cross(cur), id, h1, 5000)

	// O5: once the check-in has lapsed the split is frozen ??? nobody may
	// rewrite heirs while guardians are deciding, and the owner cannot
	// shuffle beneficiaries late.
	advance(DefaultCheckIn + DefaultAging + time.Second)
	uassert.Equal(t, "grace", mustVault(id).Status(time.Now()).String(), "setup: grace")
	uassert.AbortsWithMessage(t, cur, "heirs can only be edited while the vault is healthy", func() {
		AddHeir(cross(cur), id, h2, 5000)
	})
	uassert.AbortsWithMessage(t, cur, "heirs can only be edited while the vault is healthy", func() {
		RemoveHeir(cross(cur), id, h1)
	})
	uassert.Equal(t, int64(5000), ShareOf(id, h1), "O5: existing shares survive the freeze")

	// While healthy, removal releases the share for reassignment.
	resetState()
	id = createAs(cur, owner)
	AddHeir(cross(cur), id, h1, 5000)
	RemoveHeir(cross(cur), id, h1)
	uassert.False(t, IsHeir(id, h1), "removed heir is gone")
	uassert.Equal(t, int64(0), mustVault(id).shareSum(), "removed share returned to the pool")
}
