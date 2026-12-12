// Package core is the tiny, never-upgraded foundation: it only answers
// "who is admin?". Every other module asks it.
package core

import "gno.land/p/nt/ownable/v0"

// initialAdmin decides who is admin from the first block:
//   - "" (default): whoever deploys this package becomes admin.
//   - an address, e.g. a multisig: that address is admin, whoever deploys.
//
// Set it before deploying; the deployed code can't be changed afterwards.
// Admin can always be handed over later with TransferAdmin.
//
// If you decide to fork the project, and run your own instance, set initialAdmin
// to the address of your choice (e.g. a multisig or DAO realm) instead of "".
const initialAdmin address = ""

// NoDeployerAdmin is admin only when there is no deployer, which happens
// under `gno test` alone: on a real chain the previous realm during init is
// the key that deployed the package (gno repo:
// gno.land/pkg/integration/testdata/initctx.txtar). It is the bytes of
// "ostracon/no-deployer" used as an address, so nobody holds its private key:
// tests can act as it, but if it were ever used on a real chain, admin would
// be locked, never taken over.
const NoDeployerAdmin address = "g1daehgunpddhkutmwdukkgetsd3hhjetj7ndjnt"

var owner *ownable.Ownable

func init(cur realm) {
	owner = ownable.NewWithAddress(resolveInitialAdmin(cur.Previous()))
}

type AdminInitializer interface {
	IsUserCall() bool
	Address() address
}

// resolveInitialAdmin returns initialAdmin, or the deployer if it is empty.
// The deployer must be a user (a key that signed the deploy), not code.
func resolveInitialAdmin(deployer AdminInitializer) address {
	if initialAdmin != "" {
		if !initialAdmin.IsValid() {
			panic("core: initialAdmin is not a valid address")
		}
		return initialAdmin
	}
	if !deployer.IsUserCall() {
		panic("core: must be deployed by a user, or set initialAdmin")
	}
	if deployer.Address() == "" {
		return NoDeployerAdmin
	}
	return deployer.Address()
}

func Admin() address            { return owner.Owner() }
func IsAdmin(addr address) bool { return owner.OwnedBy(addr) }
func AssertAdmin(addr address)  { owner.AssertOwnedBy(addr) }

// TransferAdmin hands admin to another address, e.g. a multisig or a DAO
// realm. Only the current admin can call it. Double-check newAdmin: if it is
// an address nobody controls, admin is lost for good!
func TransferAdmin(cur realm, newAdmin address) {
	if err := owner.TransferOwnership(0, cur, newAdmin); err != nil {
		panic(err)
	}
}
