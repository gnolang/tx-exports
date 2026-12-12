// M2 tests: guardians. Table 2 of docs/TEST-PLAN.md (G1-G8).
//
// The invariant under test throughout: guardians move the clock, never the
// money. Every guardian test either proves an attestation advanced the vault
// correctly, or proves an overreach was refused.
package vault2

import (
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// reachGrace moves a vault into the grace window, where guardians may act.
func reachGrace(cur realm, id int, owner address) {
	advance(DefaultCheckIn + DefaultAging + time.Second)
	testing.SetRealm(testing.NewUserRealm(owner))
}

func TestGuardianAttestationRequiresQuorum(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("gowner1")
	g1 := testutils.TestAddress("guard1")
	g2 := testutils.TestAddress("guard2")
	g3 := testutils.TestAddress("guard3")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddGuardian(cross(cur), id, g1)
	AddGuardian(cross(cur), id, g2)
	AddGuardian(cross(cur), id, g3)

	v := mustVault(id)
	uassert.Equal(t, 2, v.Quorum(), "quorum of three guardians is two")

	reachGrace(cur, id, owner)

	// G1: a single attestation (of a possible two) changes nothing.
	testing.SetRealm(testing.NewUserRealm(g1))
	Attest(cross(cur), id)
	uassert.Equal(t, 1, Attestations(id), "G1: one attestation recorded")
	uassert.True(t, v.openedAt.IsZero(), "G1: below quorum, vault not opened")

	// G2: the second distinct guardian reaches quorum and opens the vault,
	// but only after the owner's veto window.
	testing.SetRealm(testing.NewUserRealm(g2))
	Attest(cross(cur), id)
	uassert.Equal(t, 2, Attestations(id), "G2: quorum reached")
	uassert.False(t, v.openedAt.IsZero(), "G2: vault opened early")
	uassert.Equal(t, time.Now().Add(GuardianVeto).String(), v.openedAt.String(),
		"G2: owner keeps the veto window ??? quorum can never cut to zero")

	// The early open is genuinely earlier than the timeout path.
	uassert.True(t, v.claimableAt().Before(v.graceDeadline()),
		"G2: guardian path only ever shortens the clock")
}

func TestSameGuardianCannotAttestTwice(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("gowner2")
	g1 := testutils.TestAddress("guard4")
	g2 := testutils.TestAddress("guard5")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddGuardian(cross(cur), id, g1)
	AddGuardian(cross(cur), id, g2)

	reachGrace(cur, id, owner)

	testing.SetRealm(testing.NewUserRealm(g1))
	Attest(cross(cur), id)

	// G3: the second attestation must come from someone else.
	uassert.AbortsWithMessage(t, cur, "guardian has already attested", func() {
		Attest(cross(cur), id)
	})
	uassert.Equal(t, 1, Attestations(id), "G3: double attestation counted once")
}

func TestOnlyGuardiansMayAttest(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("gowner3")
	guardian := testutils.TestAddress("guard6")
	stranger := testutils.TestAddress("gstranger")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddGuardian(cross(cur), id, guardian)

	reachGrace(cur, id, owner)

	// G6: a stranger's word carries nothing.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "only registered guardians may attest", func() {
		Attest(cross(cur), id)
	})
	uassert.Equal(t, 0, Attestations(id), "G6: stranger attestation discarded")
}

func TestGuardiansCannotEditTheVault(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("gowner4")
	guardian := testutils.TestAddress("guard7")
	heir := testutils.TestAddress("gheir")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddGuardian(cross(cur), id, guardian)
	AddHeir(cross(cur), id, heir, 5000)

	reachGrace(cur, id, owner)

	// G5: a guardian cannot rewrite the split, even while attesting.
	testing.SetRealm(testing.NewUserRealm(guardian))
	uassert.AbortsWithMessage(t, cur, "only the vault owner", func() {
		AddHeir(cross(cur), id, guardian, 10000)
	})
	uassert.Equal(t, int64(5000), ShareOf(id, heir), "G5: shares untouched")

	// And they cannot register themselves as guardians either.
	uassert.AbortsWithMessage(t, cur, "only the vault owner", func() {
		AddGuardian(cross(cur), id, testutils.TestAddress("guard8"))
	})
}

func TestGuardiansOnlyActDuringGrace(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("gowner5")
	g1 := testutils.TestAddress("guard9")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddGuardian(cross(cur), id, g1)

	// Healthy vault: too early to attest.
	testing.SetRealm(testing.NewUserRealm(g1))
	uassert.AbortsWithMessage(t, cur, "guardians may attest only during the grace window", func() {
		Attest(cross(cur), id)
	})

	// Aging (amber) is still a warning, not a death sentence.
	advance(DefaultCheckIn + time.Second)
	uassert.Equal(t, "aging", mustVault(id).Status(time.Now()).String(), "setup: aging")
	uassert.AbortsWithMessage(t, cur, "guardians may attest only during the grace window", func() {
		Attest(cross(cur), id)
	})

	// Grace (red) is where their one power lives.
	advance(DefaultAging)
	uassert.Equal(t, "grace", mustVault(id).Status(time.Now()).String(), "setup: grace")
	Attest(cross(cur), id)
	uassert.Equal(t, 1, Attestations(id), "attestation accepted in grace")
}

func TestOwnerVetoRetiresTheGuardianPath(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("gowner6")
	g1 := testutils.TestAddress("guardA")
	g2 := testutils.TestAddress("guardB")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddGuardian(cross(cur), id, g1)
	AddGuardian(cross(cur), id, g2)
	v := mustVault(id)

	reachGrace(cur, id, owner)

	// Reach quorum.
	testing.SetRealm(testing.NewUserRealm(g1))
	Attest(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(g2))
	Attest(cross(cur), id)
	uassert.False(t, v.openedAt.IsZero(), "setup: quorum opened the vault")

	// G8: the owner overrules it while still in grace.
	testing.SetRealm(testing.NewUserRealm(owner))
	Veto(cross(cur), id)
	uassert.True(t, v.openedAt.IsZero(), "G8: early open withdrawn")
	uassert.True(t, v.vetoed, "G8: guardian path retired")

	// G7-style: further attestations are refused outright.
	testing.SetRealm(testing.NewUserRealm(g1))
	uassert.AbortsWithMessage(t, cur, "guardians were vetoed by the owner", func() {
		Attest(cross(cur), id)
	})

	// The vault then follows the timeout to its end.
	advance(DefaultGrace)
	uassert.Equal(t, "claimable", mustVault(id).Status(time.Now()).String(),
		"G8: timeout path still opens the vault")
}

func TestOwnerMaintainsGuardiansWhileHealthy(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("gowner7")
	g1 := testutils.TestAddress("guardC")
	g2 := testutils.TestAddress("guardD")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddGuardian(cross(cur), id, g1)
	AddGuardian(cross(cur), id, g2)

	v := mustVault(id)
	uassert.Equal(t, 2, v.Quorum(), "two guardians need both")

	// G7: revocation while healthy recalculates what quorum means ??? one
	// remaining guardian of one is a strict majority of one.
	RemoveGuardian(cross(cur), id, g1)
	uassert.Equal(t, 1, v.Quorum(), "G7: quorum recomputed after revocation")

	// That remaining guardian can now open the clock on their own, still
	// behind the owner's veto window.
	reachGrace(cur, id, owner)
	testing.SetRealm(testing.NewUserRealm(g2))
	Attest(cross(cur), id)
	uassert.False(t, v.openedAt.IsZero(), "G7: sole survivor reaches their quorum")

	// The set is frozen the moment the vault is unhealthy: during grace the
	// owner's escape is Veto, not registry edits.
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "guardians can only be edited while the vault is healthy", func() {
		RemoveGuardian(cross(cur), id, g2)
	})
	uassert.AbortsWithMessage(t, cur, "guardians can only be edited while the vault is healthy", func() {
		AddGuardian(cross(cur), id, testutils.TestAddress("guardG"))
	})
}

func TestGuardianEditingIsOwnerOnlyAndHealthyOnly(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("gowner8")
	g1 := testutils.TestAddress("guardE")
	stranger := testutils.TestAddress("gstranger2")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")

	// The owner cannot nominate themselves as their own attestor.
	uassert.AbortsWithMessage(t, cur, "the owner cannot be their own guardian", func() {
		AddGuardian(cross(cur), id, owner)
	})
	// Nor the same person twice.
	AddGuardian(cross(cur), id, g1)
	uassert.AbortsWithMessage(t, cur, "guardian already registered", func() {
		AddGuardian(cross(cur), id, g1)
	})

	// A stranger cannot appoint guardians.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "only the vault owner", func() {
		AddGuardian(cross(cur), id, stranger)
	})

	// After the vault ages, the guardian set is frozen.
	advance(DefaultCheckIn + time.Second)
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "guardians can only be edited while the vault is healthy", func() {
		AddGuardian(cross(cur), id, testutils.TestAddress("guardF"))
	})
}
