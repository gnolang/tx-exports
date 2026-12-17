package security_bounties

import (
	"chain"
	"errors"

	bt "gno.land/p/howl/security_bounties/v1"
	"gno.land/p/moul/authz/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/gov/dao"
)

// AddModerator adds addr to the moderator set. Only the current owner may call
// it; addr is validated and normalized to canonical lowercase Bech32.
func AddModerator(cur realm, addr address) {
	if err := addModeratorDispatch(0, cur, moderatorAddress(addr)); err != nil {
		panic(err.Error())
	}
}

func addModeratorDispatch(_ int, rlm realm, addr address) error {
	return auth.DoByPrevious(0, rlm, "add_moderator", func() error {
		if moderators.Has(addr) {
			return errors.New("address is already a moderator")
		}
		if upgraded != nil {
			if err := upgraded.AddModerator(0, rlm, addr); err != nil {
				return err
			}
		}
		moderators.Add(addr)
		chain.Emit("ModeratorAdded", "address", addr.String())
		return nil
	})
}

// RemoveModerator removes addr from the moderator set. Only the current owner
// may call it; addr is validated and normalized to canonical lowercase Bech32.
func RemoveModerator(cur realm, addr address) {
	if err := removeModeratorDispatch(0, cur, moderatorAddress(addr)); err != nil {
		panic(err.Error())
	}
}

func removeModeratorDispatch(_ int, rlm realm, addr address) error {
	return auth.DoByPrevious(0, rlm, "remove_moderator", func() error {
		if !moderators.Has(addr) {
			return errors.New("address is not a moderator")
		}
		if upgraded != nil {
			if err := upgraded.RemoveModerator(0, rlm, addr); err != nil {
				return err
			}
		}
		moderators.Remove(addr)
		chain.Emit("ModeratorRemoved", "address", addr.String())
		return nil
	})
}

// NewAddModeratorProposal builds a GovDAO proposal to add the canonical
// moderator address addr.
//
// This GovDAO proposal executes only while the realm's owner authority is
// still gno.land/r/gov/dao; after an ownership transfer, GovDAO is no longer
// authorized to execute it.
func NewAddModeratorProposal(cur realm, addr address) dao.ProposalRequest {
	addr = moderatorAddress(addr)
	cb := func(cur realm) error {
		return addModeratorDispatch(0, cur, addr)
	}
	desc := "This proposal adds " + sanitize.InlineCode(addr.String()) +
		" as a moderator of the security bounty realm (" + realmPkgPath + ")."
	e := dao.NewSimpleExecutor(0, cur, cb, "Add security bounty moderator")
	return dao.NewProposalRequest("Add Security Bounties Moderator", desc, e)
}

// NewRemoveModeratorProposal builds a GovDAO proposal to remove the canonical
// moderator address addr.
//
// This GovDAO proposal executes only while the realm's owner authority is
// still gno.land/r/gov/dao; after an ownership transfer, GovDAO is no longer
// authorized to execute it.
func NewRemoveModeratorProposal(cur realm, addr address) dao.ProposalRequest {
	addr = moderatorAddress(addr)
	cb := func(cur realm) error {
		return removeModeratorDispatch(0, cur, addr)
	}
	desc := "This proposal removes " + sanitize.InlineCode(addr.String()) +
		" from the moderators of the security bounty realm (" + realmPkgPath + ")."
	e := dao.NewSimpleExecutor(0, cur, cb, "Remove security bounty moderator")
	return dao.NewProposalRequest("Remove Security Bounties Moderator", desc, e)
}

// TransferOwnership replaces the realm's owner authority.  The caller must be
// the current owner (for GovDAO this is normally executed through a GovDAO
// proposal).  When an upgraded implementation is set, the transfer is also
// applied to it so both layers stay owned by the same authority.
func TransferOwnership(cur realm, newAuthority authz.Authority) {
	validateAuthority(newAuthority)
	if err := transferOwnershipDispatch(0, cur, newAuthority); err != nil {
		panic(err.Error())
	}
}

// TransferOwnershipToRealm transfers ownership to a fully qualified realm path.
// The current owner authorizes the call and newOwnerPath is validated before a
// ContractAuthority is installed.
func TransferOwnershipToRealm(cur realm, newOwnerPath string) {
	requireOwnerPath(newOwnerPath)
	newAuthority := authz.NewContractAuthority(newOwnerPath, authPassThrough)
	if err := transferOwnershipDispatch(0, cur, newAuthority); err != nil {
		panic(err.Error())
	}
}

// TransferOwnershipToAddress transfers ownership to a single account address.
// The current owner authorizes the call and newOwner is normalized to
// canonical lowercase Bech32.
func TransferOwnershipToAddress(cur realm, newOwner address) {
	newOwner = ownerAddress(newOwner)
	newAuthority := authz.NewMemberAuthority(newOwner)
	if err := transferOwnershipDispatch(0, cur, newAuthority); err != nil {
		panic(err.Error())
	}
}

func transferOwnershipDispatch(_ int, rlm realm, newAuthority authz.Authority) error {
	if newAuthority == nil {
		return errors.New("new authority cannot be nil")
	}
	if err := requireLive(0, rlm); err != nil {
		return err
	}
	return auth.DoByPrevious(0, rlm, "transfer_ownership", func() error {
		if upgraded != nil {
			if err := upgraded.TransferOwnership(0, rlm, newAuthority); err != nil {
				return err
			}
		}
		if err := auth.Transfer(0, rlm, newAuthority); err != nil {
			// If the upgraded layer already changed its authority, panic so the
			// whole transaction reverts rather than leaving the two out of sync.
			panic(err.Error())
		}
		chain.Emit("OwnershipTransferred",
			"by", rlm.Previous().Address().String(),
		)
		return nil
	})
}

// NewTransferOwnershipToRealmProposal builds a GovDAO proposal to transfer
// ownership to the fully qualified realm path newOwnerPath.
//
// This GovDAO proposal executes only while the realm's owner authority is
// still gno.land/r/gov/dao; after an ownership transfer, GovDAO is no longer
// authorized to execute it.
func NewTransferOwnershipToRealmProposal(cur realm, newOwnerPath string) dao.ProposalRequest {
	requireOwnerPath(newOwnerPath)
	newAuthority := authz.NewContractAuthority(newOwnerPath, authPassThrough)
	desc := "This proposal transfers ownership of the security bounty realm to the realm " +
		sanitize.InlineCode(newOwnerPath) + "."
	cb := func(cur realm) error {
		return transferOwnershipDispatch(0, cur, newAuthority)
	}
	e := dao.NewSimpleExecutor(0, cur, cb, "Transfer security bounty ownership")
	return dao.NewProposalRequest("Transfer Security Bounties Ownership", desc, e)
}

// NewTransferOwnershipToAddressProposal builds a GovDAO proposal to transfer
// ownership to the canonical account address newOwner.
//
// This GovDAO proposal executes only while the realm's owner authority is
// still gno.land/r/gov/dao; after an ownership transfer, GovDAO is no longer
// authorized to execute it.
func NewTransferOwnershipToAddressProposal(cur realm, newOwner address) dao.ProposalRequest {
	newOwner = ownerAddress(newOwner)
	newAuthority := authz.NewMemberAuthority(newOwner)
	desc := "This proposal transfers ownership of the security bounty realm to " +
		sanitize.InlineCode(newOwner.String()) + "."
	cb := func(cur realm) error {
		return transferOwnershipDispatch(0, cur, newAuthority)
	}
	e := dao.NewSimpleExecutor(0, cur, cb, "Transfer security bounty ownership")
	return dao.NewProposalRequest("Transfer Security Bounties Ownership", desc, e)
}

// SetUpgrade installs impl as the replacement BountyProgram, or clears it when
// impl is nil. Only the current owner may call it. The owner can always clear a
// broken upgrade because successful mutations have already been recorded in
// v1, including payments made by the implementation.
func SetUpgrade(cur realm, impl bt.BountyProgram) {
	if err := setUpgrade(0, cur, impl, nil); err != nil {
		panic(err.Error())
	}
}

func setUpgrade(_ int, rlm realm, impl bt.BountyProgram, expected *bt.UpgradeInfo) error {
	return auth.DoByPrevious(0, rlm, "set_upgrade", func() error {
		if expected != nil && impl.UpgradeInfo(cross(rlm)) != *expected {
			return errors.New("upgrade configuration changed since proposal creation")
		}
		upgraded = impl
		if impl == nil {
			chain.Emit("UpgradeCleared", "by", rlm.Previous().Address().String())
		} else {
			chain.Emit("UpgradeSet", "by", rlm.Previous().Address().String())
		}
		return nil
	})
}

// NewSetUpgradeProposal builds a GovDAO proposal to install impl, or to clear
// the upgrade when impl is nil. The description captures the implementation
// realm, version and configuration snapshot and execution rechecks that
// snapshot before changing the router.
//
// This GovDAO proposal executes only while the realm's owner authority is
// still gno.land/r/gov/dao; after an ownership transfer, GovDAO is no longer
// authorized to execute it.
func NewSetUpgradeProposal(cur realm, impl bt.BountyProgram) dao.ProposalRequest {
	var expected *bt.UpgradeInfo
	desc := "Clear the security bounty upgrade and resume the built-in v1 implementation with its synchronized records."
	if impl != nil {
		info := impl.UpgradeInfo(cross(cur))
		path, version, config := info.Details(impl)
		expected = &info
		desc = "Route the security bounty realm to this implementation:\n\n" +
			"- Realm: " + sanitize.InlineCode(path) + "\n" +
			"- Version: " + sanitize.InlineCode(version) + "\n" +
			"- Configuration: " + sanitize.InlineCode(config) + "\n\n" +
			"The implementation will receive authority to spend the realm's funds. Execution requires the same upgrade details."
	}
	cb := func(cur realm) error {
		return setUpgrade(0, cur, impl, expected)
	}
	e := dao.NewSimpleExecutor(0, cur, cb, "Set security bounty upgrade implementation")
	return dao.NewProposalRequest("Upgrade Security Bounties Realm", desc, e)
}
