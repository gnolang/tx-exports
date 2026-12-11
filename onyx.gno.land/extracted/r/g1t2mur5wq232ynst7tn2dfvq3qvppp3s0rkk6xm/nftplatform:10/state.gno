package nftplatform

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"

	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/ufmt/v0"
)

// --- Immutable configuration ---

const (
	maxSupply       uint64 = 10000
	mintPrice       uint64 = 7000000 // 7 GNOT
	maxPerWallet    uint64 = 5
	instantPrize    uint64 = 5000000 // 5 GNOT fixed prize per mint win
	raffleWinnerCnt uint64 = 3

	treasuryPct uint64 = 20
	instantPct  uint64 = 25
	rarityPct   uint64 = 25
	grandPct    uint64 = 30
)

var goldenTicketIDs = []uint64{7, 42, 88}

// --- Persistent state ---

var (
	token  *grc721.Token
	ledger *grc721.PrivateLedger

	deployer      address
	mintingClosed bool

	// Commit-reveal state.
	commitHash   []byte
	revealedSeed []byte
	revealed     bool

	// Prize pools are accounting buckets backed by the realm's ugnot balance.
	instantPool     uint64
	rarityPool      uint64
	grandRafflePool uint64

	// Ownership index. Kept in sync with the GRC721 ledger on every movement
	// that the realm controls (mint, list, cancel, buy).
	walletMintCount map[address]uint64
	walletTokens    map[address][]uint64
	allTokenIDs     []uint64

	// Marketplace state.
	listings       map[uint64]uint64 // token ID -> price in ugnot
	listingSellers map[uint64]address

	// Claim state.
	goldenSetClaimed      bool
	claimedInstantWins    map[uint64]bool
	claimedRaffleTickets  map[uint64]bool
	raffleClaimedCount    uint64
	winningTicketIDs      []uint64
	raffleDrawn           bool
)

func init(cur realm) {
	// During deployment the previous realm is the publisher (deployer EOA).
	deployer = cur.Previous().Address()

	walletMintCount = make(map[address]uint64)
	walletTokens = make(map[address][]uint64)
	listings = make(map[uint64]uint64)
	listingSellers = make(map[uint64]address)
	claimedInstantWins = make(map[uint64]bool)
	claimedRaffleTickets = make(map[uint64]bool)

	token, ledger = grc721.NewToken("Gno NFT Gambling", "GNFT", 0, cur)
}

// --- Small helpers ---

func tokenIDString(id uint64) string {
	return ufmt.Sprintf("%d", id)
}

func grcTokenID(id uint64) grc721.TokenID {
	return grc721.TokenID(tokenIDString(id))
}

func boolString(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

func bytesEqual(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func hashToUint64(h []byte) uint64 {
	var v uint64
	limit := 8
	if len(h) < limit {
		limit = len(h)
	}
	for i := 0; i < limit; i++ {
		v = v<<8 | uint64(h[i])
	}
	return v
}

func concatBytes(parts ...[]byte) []byte {
	out := []byte{}
	for _, p := range parts {
		out = append(out, p...)
	}
	return out
}

func deriveHash(tokenID uint64, label string) [32]byte {
	payload := concatBytes(
		revealedSeed,
		[]byte(":"),
		[]byte(tokenIDString(tokenID)),
		[]byte(":"),
		[]byte(label),
	)
	return sha256.Sum256(payload)
}



// addWalletToken records a token for an address exactly once.
func addWalletToken(owner address, id uint64) {
	for _, existing := range walletTokens[owner] {
		if existing == id {
			return
		}
	}
	walletTokens[owner] = append(walletTokens[owner], id)
}

// removeWalletToken drops a token from an address index.
func removeWalletToken(owner address, id uint64) {
	current := walletTokens[owner]
	next := []uint64{}
	for _, existing := range current {
		if existing != id {
			next = append(next, existing)
		}
	}
	walletTokens[owner] = next
}

func isGoldenTicketID(id uint64) bool {
	for _, golden := range goldenTicketIDs {
		if id == golden {
			return true
		}
	}
	return false
}

func hasWalletToken(owner address, id uint64) bool {
	for _, existing := range walletTokens[owner] {
		if existing == id {
			return true
		}
	}
	return false
}

// registerMintedToken records a freshly minted token in every index.
func registerMintedToken(owner address, id uint64) {
	addWalletToken(owner, id)
	walletMintCount[owner]++
	allTokenIDs = append(allTokenIDs, id)
}

func tokenExists(id uint64) bool {
	_, ok := ownerOfID(id)
	return ok
}

func containsUint64(ids []uint64, target uint64) bool {
	for _, id := range ids {
		if id == target {
			return true
		}
	}
	return false
}

func mintedCount() uint64 {
	return uint64(token.TotalSupply())
}

func mintingIsClosed() bool {
	return mintingClosed || mintedCount() >= maxSupply
}

func revealPhase() string {
	if raffleDrawn {
		return "RaffleDrawn"
	}
	if revealed {
		return "Revealed"
	}
	if len(commitHash) == 32 {
		return "SeedCommitted"
	}
	return "AwaitingCommit"
}

func ownerOfID(id uint64) (address, bool) {
	owner, err := token.OwnerOf(grcTokenID(id))
	if err != nil {
		return address(""), false
	}
	return owner, true
}

func requireTokenOwner(id uint64, caller address) {
	owner, ok := ownerOfID(id)
	if !ok {
		panic("token does not exist")
	}
	if owner != caller {
		panic("caller does not own this token")
	}
}

func assertDeployer(cur realm) {
	if cur.Previous().Address() != deployer {
		panic("only the deployer can perform this action")
	}
}

func ugnotSent() uint64 {
	amount := uint64(0)
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent > 0 {
		amount = uint64(sent)
	}
	return amount
}

func sendUgnot(cur realm, to address, amount uint64) {
	if amount == 0 {
		return
	}
	if to == address("") {
		panic("recipient is not configured")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: int64(amount)}})
}

// sortedUint64 returns an ascending copy (insertion sort; lists are small).
func sortedUint64(ids []uint64) []uint64 {
	out := make([]uint64, len(ids))
	copy(out, ids)
	for i := 1; i < len(out); i++ {
		value := out[i]
		j := i - 1
		for j >= 0 && out[j] > value {
			out[j+1] = out[j]
			j--
		}
		out[j+1] = value
	}
	return out
}

func uint64SliceJSON(ids []uint64) string {
	if len(ids) == 0 {
		return "[]"
	}
	out := "["
	for i, id := range ids {
		if i > 0 {
			out += ","
		}
		out += strconv.FormatUint(id, 10)
	}
	out += "]"
	return out
}
