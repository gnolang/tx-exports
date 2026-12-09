package tavern_offers

import (
	"gno.land/p/nt/grc721/v0"
	"gno.land/r/g1j4ehkkrqcr53a233wamtvqggt3skr86c6777xd/tavern_v2/foo721"
	"gno.land/r/g1j4ehkkrqcr53a233wamtvqggt3skr86c6777xd/tavern_v1/guardians"
	"gno.land/r/g1j4ehkkrqcr53a233wamtvqggt3skr86c6777xd/tavern_v2/eventix"
	stamps "gno.land/r/g1j4ehkkrqcr53a233wamtvqggt3skr86c6777xd/tavern_v2/tavern_stamps"
)

// Only reviewed NFT entry points may participate in settlement.
func ownerOf(collection, id string) address {
	switch collection {
	case "foo721":
		requirePartner(partnerPath)
		return foo721.OwnerOf(grc721.TokenID(id))
	case "eventix":
		requirePartner(eventixPath)
		return eventix.OwnerOf(id)
	case "guardians":
		return guardians.OwnerOf(id)
	case "stamps":
		return stamps.OwnerOf(id)
	default:
		panic("unsupported collection")
	}
}

func deliver(cur realm, collection, id string, to address) {
	switch collection {
	case "foo721":
		requirePartner(partnerPath)
		foo721.TransferFrom(cross(cur), Address(), to, grc721.TokenID(id))
	case "eventix":
		requirePartner(eventixPath)
		eventix.TransferFrom(cross(cur), Address(), to, id)
	case "guardians":
		guardians.TransferFrom(cross(cur), Address(), to, id)
	case "stamps":
		stamps.TransferFrom(cross(cur), Address(), to, id)
	default:
		panic("unsupported collection")
	}
}

func royalty(collection, id string, gross int64) (address, int64) {
	if collection == "guardians" {
		return guardians.RoyaltyInfo(id, gross)
	}
	if collection == "foo721" {
		requirePartner(partnerPath)
		return address(""), 0
	}
	if collection == "eventix" {
		requirePartner(eventixPath)
		return address(""), 0
	}
	if collection == "stamps" {
		return address(""), 0
	}
	panic("unsupported collection")
}
