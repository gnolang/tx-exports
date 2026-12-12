// Guardians: a quorum that can declare the owner's death ??? and nothing else.
//
// A guardian holds one power: attesting during the grace window. Attainment of
// quorum opens the vault early, but only to GuardianVeto after the last
// attestation, which always leaves the owner a window to prove they are alive.
// Guardians are not heirs, cannot be heirs, cannot move coins, cannot edit the
// split and cannot claim. Their attestation moves the clock; it never steers.
//
// The owner can revoke guardians at any time while the vault is healthy, and a
// single Veto retires the guardian path permanently ??? the vault then follows
// the timeout, as if no guardian had ever spoken.
package vault2

import "time"

// AddGuardian registers guardian as an attestor. Only while the vault is
// healthy, so the set is frozen before any attestation can matter.
func AddGuardian(cur realm, id int, guardian address) {
	v := mustOwnedVault(cur, id)

	require(v.Status(time.Now()) == StatePing, "guardians can only be edited while the vault is healthy")
	require(guardian.IsValid(), "invalid guardian address")
	require(guardian != v.owner, "the owner cannot be their own guardian")
	require(!v.guardians.Has(string(guardian)), "guardian already registered")

	v.guardians.Set(string(guardian), &Guardian{addr: guardian})
}

// RemoveGuardian revokes a guardian and drops any attestation they made.
func RemoveGuardian(cur realm, id int, guardian address) {
	v := mustOwnedVault(cur, id)

	require(v.Status(time.Now()) == StatePing, "guardians can only be edited while the vault is healthy")
	raw, ok := v.guardians.Remove(string(guardian))
	require(ok, "guardian not registered")
	if raw.(*Guardian).attested {
		v.attestations--
	}
}

// Attest declares the owner dead. Callable by a registered guardian while the
// vault is in grace; reaching quorum opens the vault after the owner's veto
// window. Attestations are one per guardian per ping cycle.
func Attest(cur realm, id int) {
	v := mustVault(id)

	require(cur.Previous().IsUserCall(), "only direct user calls are accepted")
	caller := cur.Previous().Address()
	require(!v.vetoed, "guardians were vetoed by the owner")

	raw := v.guardians.Get(string(caller))
	require(raw != nil, "only registered guardians may attest")
	g := raw.(*Guardian)

	now := time.Now()
	require(v.Status(now) == StateGrace, "guardians may attest only during the grace window")
	require(!g.attested, "guardian has already attested")

	g.attested = true
	v.attestations++

	if v.attestations >= v.Quorum() && v.openedAt.IsZero() {
		v.openedAt = now.Add(GuardianVeto)
	}
}

// Veto overrules an attestation while still in grace: the openedAt marker is
// withdrawn, attestations reset, and the guardian path retired. The vault then
// runs the timeout to its end, where the owner has no further recourse and the
// heirs are safe.
func Veto(cur realm, id int) {
	v := mustOwnedVault(cur, id)
	now := time.Now()

	require(v.Status(now) == StateGrace, "only a vault in grace can be vetoed")
	require(!v.openedAt.IsZero(), "no guardian attestation to veto")

	v.clearAttestation()
	v.vetoed = true
}

// Attestations reports how many guardians have attested in the current cycle.
func Attestations(id int) int {
	return mustVault(id).attestations
}
