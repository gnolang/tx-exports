package nftplatform

import (
	"chain"

	"gno.land/p/nt/ufmt/v0"
)

// Trait weights mirror the player-facing rarity table. The sum is 99.
var traitNames = []string{"Earth", "Water", "Fire", "Ice", "Void", "Lightning", "Shadow", "Wind"}
var traitWeights = []uint64{35, 25, 12, 12, 8, 4, 2, 1}

const traitWeightTotal uint64 = 99

// tokenTrait deterministically derives a single trait from the revealed seed.
func tokenTrait(tokenID uint64) string {
	h := deriveHash(tokenID, "trait")
	roll := hashToUint64(h[:]) % traitWeightTotal
	for i, weight := range traitWeights {
		if roll < weight {
			return traitNames[i]
		}
		roll -= weight
	}
	return traitNames[0]
}

func rarityForTrait(trait string) string {
	switch trait {
	case "Shadow", "Wind":
		return "legendary"
	case "Void", "Lightning":
		return "rare"
	case "Fire", "Ice":
		return "uncommon"
	default:
		return "common"
	}
}

func tokenMechanic(tokenID uint64) string {
	h := deriveHash(tokenID, "mechanic")
	switch hashToUint64(h[:]) % 3 {
	case 0:
		return "instant"
	case 1:
		return "rarity"
	default:
		return "grandRaffle"
	}
}

// --- Getters ---

// GetTokenTraits returns the token's trait, or an empty string before reveal.
func GetTokenTraits(tokenID uint64) string {
	if !revealed {
		return ""
	}
	if !tokenExists(tokenID) {
		return ""
	}
	return tokenTrait(tokenID)
}

// GetTokenRarity returns common/uncommon/rare/legendary, or empty before reveal.
func GetTokenRarity(tokenID uint64) string {
	if !revealed || !tokenExists(tokenID) {
		return ""
	}
	return rarityForTrait(tokenTrait(tokenID))
}

// GetTokenMechanic returns the token's game mechanic, or empty before reveal.
func GetTokenMechanic(tokenID uint64) string {
	if !revealed || !tokenExists(tokenID) {
		return ""
	}
	return tokenMechanic(tokenID)
}

// GetTokenURI returns a blind URI before reveal and a metadata URI after.
func GetTokenURI(tokenID uint64) string {
	if !tokenExists(tokenID) {
		return ""
	}
	if !revealed {
		return "blind://token/" + tokenIDString(tokenID)
	}
	return "gno://nftplatform/token/" + tokenIDString(tokenID)
}

func IsGoldenTicket(tokenID uint64) bool {
	return isGoldenTicketID(tokenID)
}

// GetGoldenTicketStatusJSON reports which golden-ticket IDs the owner holds.
func GetGoldenTicketStatusJSON(owner address) string {
	out := "{\"tokenIDs\":[7,42,88],\"owned\":["
	for i, id := range goldenTicketIDs {
		if i > 0 {
			out += ","
		}
		tokenOwner, ok := ownerOfID(id)
		out += boolString(ok && tokenOwner == owner)
	}
	out += "],\"claimed\":" + boolString(goldenSetClaimed)
	out += ",\"complete\":" + boolString(ownsGoldenSet(owner)) + "}"
	return out
}

func ownsGoldenSet(owner address) bool {
	for _, id := range goldenTicketIDs {
		tokenOwner, ok := ownerOfID(id)
		if !ok || tokenOwner != owner {
			return false
		}
	}
	return true
}

// ClaimSetPrize pays the full rarity pool to the holder of tokens #7, #42 and #88.
func ClaimSetPrize(cur realm) {
	caller := cur.Previous().Address()

	if goldenSetClaimed {
		panic("golden ticket set already claimed")
	}
	if !ownsGoldenSet(caller) {
		panic("caller must own tokens #7, #42 and #88")
	}
	if rarityPool == 0 {
		panic("rarity pool is empty")
	}

	prize := rarityPool
	goldenSetClaimed = true
	rarityPool = 0

	sendUgnot(cur, caller, prize)

	chain.Emit(
		"ClaimSetPrize",
		"caller", caller.String(),
		"amount", ufmt.Sprintf("%d", prize),
	)
}
