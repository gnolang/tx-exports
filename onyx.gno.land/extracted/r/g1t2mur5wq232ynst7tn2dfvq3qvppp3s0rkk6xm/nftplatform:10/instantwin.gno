package nftplatform

import (
	"chain"

	"gno.land/p/nt/ufmt/v0"
)

const instantWinModulus uint64 = 20 // 1-in-20 chance

// isInstantWinToken deterministically flags a mint win from the revealed seed.
func isInstantWinToken(tokenID uint64) bool {
	if !tokenExists(tokenID) {
		return false
	}
	h := deriveHash(tokenID, "instantwin")
	return hashToUint64(h[:])%instantWinModulus == 0
}

// ClaimInstantWin pays the fixed instant prize once, to the token owner.
func ClaimInstantWin(cur realm, tokenID uint64) {
	caller := cur.Previous().Address()

	if !revealed {
		panic("seed has not been revealed")
	}
	if !tokenExists(tokenID) {
		panic("token does not exist")
	}
	if !isInstantWinToken(tokenID) {
		panic("token is not an instant win")
	}
	if claimedInstantWins[tokenID] {
		panic("instant win already claimed")
	}

	owner, _ := ownerOfID(tokenID)
	if owner != caller {
		panic("caller does not own this token")
	}
	if instantPool < instantPrize {
		panic("instant win pool is underfunded")
	}

	claimedInstantWins[tokenID] = true
	instantPool -= instantPrize

	sendUgnot(cur, caller, instantPrize)

	chain.Emit(
		"ClaimInstantWin",
		"caller", caller.String(),
		"tokenID", tokenIDString(tokenID),
		"amount", ufmt.Sprintf("%d", instantPrize),
	)
}

// --- Getters ---

func GetIsInstantWin(tokenID uint64) bool {
	if !revealed {
		return false
	}
	return isInstantWinToken(tokenID)
}

// IsInstantWin is an alias kept for the frontend adapter.
func IsInstantWin(tokenID uint64) bool { return GetIsInstantWin(tokenID) }

func IsInstantWinClaimed(tokenID uint64) bool { return claimedInstantWins[tokenID] }

// GetUserWinsJSON lists the caller's tokens that are instant winners.
func GetUserWinsJSON(owner address) string {
	ids := []uint64{}
	if revealed {
		for _, id := range walletTokens[owner] {
			if isInstantWinToken(id) {
				ids = append(ids, id)
			}
		}
	}
	return uint64SliceJSON(sortedUint64(ids))
}
