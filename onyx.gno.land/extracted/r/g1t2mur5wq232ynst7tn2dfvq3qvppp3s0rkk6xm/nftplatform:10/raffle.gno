package nftplatform

import (
	"chain"
	"crypto/sha256"
	"strconv"

	"gno.land/p/nt/ufmt/v0"
)

// drawRaffle selects up to raffleWinnerCnt unique token IDs from the minted set
// using the revealed seed. If fewer than raffleWinnerCnt tokens were minted, it
// draws only as many as exist so an early close cannot brick the reveal.
// It is called once, inside RevealSeed.
func drawRaffle() {
	if len(allTokenIDs) == 0 {
		panic("cannot draw a raffle with no minted tokens")
	}

	want := int(raffleWinnerCnt)
	if len(allTokenIDs) < want {
		want = len(allTokenIDs)
	}

	winners := []uint64{}
	nonce := uint64(0)
	for len(winners) < want {
		payload := concatBytes(
			revealedSeed,
			[]byte(":raffle:"),
			[]byte(strconv.FormatUint(nonce, 10)),
		)
		h := sha256.Sum256(payload)
		index := hashToUint64(h[:]) % uint64(len(allTokenIDs))
		candidate := allTokenIDs[index]
		if !containsUint64(winners, candidate) {
			winners = append(winners, candidate)
		}
		nonce++
	}

	winningTicketIDs = winners
	raffleDrawn = true
}

// ClaimGrandRaffle pays each winning token holder an equal share of the pool.
// The final claimant receives any rounding remainder.
func ClaimGrandRaffle(cur realm, tokenID uint64) {
	caller := cur.Previous().Address()

	if !raffleDrawn {
		panic("raffle has not been drawn")
	}
	if !containsUint64(winningTicketIDs, tokenID) {
		panic("token is not a winning raffle ticket")
	}
	if claimedRaffleTickets[tokenID] {
		panic("raffle prize already claimed")
	}

	owner, ok := ownerOfID(tokenID)
	if !ok || owner != caller {
		panic("caller does not own this winning token")
	}
	if raffleClaimedCount >= uint64(len(winningTicketIDs)) {
		panic("all raffle prizes have been claimed")
	}

	remainingWinners := uint64(len(winningTicketIDs)) - raffleClaimedCount
	payout := grandRafflePool / remainingWinners

	claimedRaffleTickets[tokenID] = true
	raffleClaimedCount++
	grandRafflePool -= payout

	sendUgnot(cur, caller, payout)

	chain.Emit(
		"ClaimGrandRaffle",
		"caller", caller.String(),
		"tokenID", tokenIDString(tokenID),
		"amount", ufmt.Sprintf("%d", payout),
	)
}

// --- Getters ---

func RaffleDrawn() bool { return raffleDrawn }

// WinningTicketIDs returns the winning token IDs as a JSON array string.
func WinningTicketIDs() string { return uint64SliceJSON(winningTicketIDs) }

func RaffleClaimedCount() uint64 { return raffleClaimedCount }

func GetRaffleStatusJSON() string {
	return "{" +
		"\"committed\":" + boolString(len(commitHash) == sha256.Size) + "," +
		"\"drawn\":" + boolString(raffleDrawn) + "," +
		"\"winningTicketIDs\":" + uint64SliceJSON(winningTicketIDs) + "," +
		"\"secretSeedRevealed\":" + boolString(revealed) + "," +
		"\"claimedCount\":" + ufmt.Sprintf("%d", raffleClaimedCount) +
		"}"
}
