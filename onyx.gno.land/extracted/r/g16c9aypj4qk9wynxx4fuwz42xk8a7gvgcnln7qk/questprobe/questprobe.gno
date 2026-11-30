// Quest Probe — Phase 0 verification realm for Tavern Quests.
//
// PROBE ONLY, testnet Onyx only. Never deploy to mainnet; never use with
// real funds. Its only job is to prove, end to end, that a realm can
// cross-call the GnoSwap realms and the native banker, and that it can
// record a first-seen time — the three load-bearing patterns the quest
// registry (quests/REGISTRY-SPEC.md) depends on.
//
// Every function here is a read except MarkSeen (one state write).
// Check functions were already verified directly via qeval on mainnet
// before this realm was written; this realm proves the IN-REALM calling
// pattern (realm -> realm getter) on testnet, which qeval alone cannot.
//
// Written against Gno v1.8.0 (Onyx testnet). Notes on the API surface:
//   - the old `std` package no longer exists in v1.8.0; realms use
//     `chain/banker` (banker.NewReadonlyBanker().GetCoin) and
//     `chain/runtime` (runtime.ChainID/ChainHeight).
//   - block time is `time.Now().Unix()` (stdlib time package; returns the
//     block time). There is NO block-time function in chain/runtime —
//     it exposes only AssertOriginCall, ChainID, ChainDomain,
//     ChainHeight, GetSessionInfo.
//   - the caller of a crossing function is `cur.Previous().Address()`
//     (see taverntraderv2 ClaimOwner for the same pattern).
package questprobe

import (
	"time"

	"chain/banker"
	"chain/runtime"

	"gno.land/r/gnoland/wugnot"
	"gno.land/r/gnoswap/gnft"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/staker"
)

// ---------------------------------------------------------------------------
// Read probes — cross-realm getters
// ---------------------------------------------------------------------------

// CheckNFTs returns how many GnoSwap position NFTs (GNFT) an address holds.
func CheckNFTs(owner address) (int64, error) {
	return gnft.BalanceOf(owner)
}

// CheckGNS returns an address's GNS (GRC20) balance, base units (6dp).
func CheckGNS(owner address) int64 {
	return gns.BalanceOf(owner)
}

// CheckWugnot returns an address's wugnot (GRC20) balance, base units (6dp).
func CheckWugnot(owner address) int64 {
	return wugnot.BalanceOf(owner)
}

// CheckNative returns an address's native ugnot balance (1 GNOT = 1e6 ugnot).
func CheckNative(owner address) int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoin(owner, "ugnot")
}

// CheckPosition returns a GnoSwap LP position's owner, stored liquidity,
// pool key and burned flag. Owner is the NFT holder — for a STAKED position
// that is the staker realm itself; use CheckStake for the human depositor.
func CheckPosition(id uint64) (address, string, string, bool, error) {
	owner, err := position.GetPositionOwner(id)
	if err != nil {
		return "", "", "", false, err
	}
	liq, err := position.GetPositionLiquidity(id)
	if err != nil {
		return "", "", "", false, err
	}
	key, err := position.GetPositionPoolKey(id)
	if err != nil {
		return "", "", "", false, err
	}
	burned, err := position.IsBurned(id)
	if err != nil {
		return "", "", "", false, err
	}
	return owner, liq, key, burned, nil
}

// CheckStake returns a staked position's human depositor and the Unix time
// it was staked. Reads staker.GetDeposit(id) and its exported Owner() /
// StakeTime() methods. (There is no GetDepositOwner getter on the staker;
// the depositor comes from the Deposit struct.)
func CheckStake(id uint64) (address, int64, error) {
	dep, err := staker.GetDeposit(id)
	if err != nil {
		return "", 0, err
	}
	return dep.Owner(), dep.StakeTime(), nil
}

// CheckChain returns chain id, block height and block time (Unix seconds).
func CheckChain() (string, int64, int64) {
	return runtime.ChainID(), runtime.ChainHeight(), time.Now().Unix()
}

// ---------------------------------------------------------------------------
// First-seen tracking — the pattern the LP>=7d and Hold-GNOT quests need.
// GnoSwap stores NO position creation timestamp, so the registry must
// record first-seen itself and complete the quest only after the delay.
// ---------------------------------------------------------------------------

// Seen is one first-seen record: who proved what, and when.
type Seen struct {
	Addr       address
	PositionID uint64
	FirstSeen  int64 // Unix seconds, from time.Now()
}

var seen []Seen

// MarkSeen records the first time the CALLER proved a position, and returns
// the stored first-seen Unix time. Idempotent: a repeat call returns the
// original timestamp, it never refreshes it. The caller is derived from
// cur (not an argument), so nobody can mark a first-seen for someone else.
func MarkSeen(cur realm, positionID uint64) int64 {
	caller := cur.Previous().Address()
	for _, s := range seen {
		if s.Addr == caller && s.PositionID == positionID {
			return s.FirstSeen
		}
	}
	now := time.Now().Unix()
	seen = append(seen, Seen{Addr: caller, PositionID: positionID, FirstSeen: now})
	return now
}

// GetSeen returns the stored first-seen Unix time for an address+position,
// or 0 if it was never marked.
func GetSeen(addr address, positionID uint64) int64 {
	for _, s := range seen {
		if s.Addr == addr && s.PositionID == positionID {
			return s.FirstSeen
		}
	}
	return 0
}

// Render renders the probe's purpose.
func Render(path string) string {
	return "# Quest Probe\n\nPhase 0 verification realm for Tavern Quests (testnet only).\n\nRead probes: CheckNFTs / CheckGNS / CheckWugnot / CheckNative /\nCheckPosition / CheckStake / CheckChain.\n\nFirst-seen tracking: MarkSeen / GetSeen.\n"
}
