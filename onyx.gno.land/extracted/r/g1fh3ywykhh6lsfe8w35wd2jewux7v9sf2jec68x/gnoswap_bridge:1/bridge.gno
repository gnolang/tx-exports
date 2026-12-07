// Package gnoswap_bridge connects AstroLock directly to Onyx-1's live GnoSwap realms:
//   - gno.land/r/gnoswap/gnft (GRC-721 Position NFT)
//   - gno.land/r/gnoswap/position (CollectFee & live Position metadata getters)
package gnoswap_bridge

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"

	types "gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolock_types"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolock"
	"gno.land/r/gnoswap/gnft"
	"gno.land/r/gnoswap/position"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	AdapterID     = "gnoswap"
	LockerPkgPath = "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolock"
)

type gnoSwapBridge struct{}

var (
	vaultAddr  address
	lockerAddr address
	instance   = &gnoSwapBridge{}
)

func init(cur realm) {
	vaultAddr = cur.Address()
	lockerAddr = chain.PackageAddress(LockerPkgPath)
	astrolock.ProposeAdapter(cross(cur), AdapterID, instance)
}

func GetVaultAddress() string {
	return vaultAddr.String()
}

func (b *gnoSwapBridge) DEXName() string        { return "GnoSwap (Onyx)" }
func (b *gnoSwapBridge) CollectionPath() string { return "gno.land/r/gnoswap/gnft" }
func (b *gnoSwapBridge) VaultAddress() address  { return vaultAddr }

func (b *gnoSwapBridge) OwnerOf(tokenID string) (address, error) {
	return gnft.OwnerOf(grc721.TokenID(tokenID))
}

func (b *gnoSwapBridge) TransferIn(cur realm, from address, tokenID string) error {
	if cur.Previous().Address() != lockerAddr {
		panic("unauthorized: only AstroLock locker realm can call TransferIn")
	}
	return gnft.TransferFrom(cross(cur), from, vaultAddr, grc721.TokenID(tokenID))
}

func (b *gnoSwapBridge) TransferOut(cur realm, to address, tokenID string) error {
	if cur.Previous().Address() != lockerAddr {
		panic("unauthorized: only AstroLock locker realm can call TransferOut")
	}
	return gnft.TransferFrom(cross(cur), vaultAddr, to, grc721.TokenID(tokenID))
}

func (b *gnoSwapBridge) CollectFees(cur realm, tokenID string, recipient address) (string, error) {
	if cur.Previous().Address() != lockerAddr {
		panic("unauthorized: only AstroLock locker realm can call CollectFees")
	}
	posID, err := strconv.ParseUint(tokenID, 10, 64)
	if err != nil {
		return "", err
	}

	_, collected0, collected1, poolKey, _, _ := position.CollectFee(cross(cur), posID)

	// Forward collected fee tokens from vaultAddr to recipient
	parts := strings.Split(poolKey, ":")
	if len(parts) >= 2 {
		forwardToken(cur, parts[0], collected0, recipient)
		forwardToken(cur, parts[1], collected1, recipient)
	}

	return ufmt.Sprintf("fee0=%s + fee1=%s (pool=%s)", collected0, collected1, poolKey), nil
}

func forwardToken(cur realm, tokenPath string, amountStr string, recipient address) {
	amt, err := strconv.ParseInt(amountStr, 10, 64)
	if err != nil || amt <= 0 {
		return
	}
	if tokenPath == "ugnot" {
		bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bk.SendCoins(cur.Address(), recipient, chain.Coins{{Denom: "ugnot", Amount: amt}})
		return
	}
	if tok := grc20reg.Get(tokenPath); tok != nil {
		_ = tok.RealmTeller(0, cur).Transfer(0, cur, recipient, amt)
	}
}

func (b *gnoSwapBridge) PositionInfo(tokenID string) types.PositionMeta {
	posID, err := strconv.ParseUint(tokenID, 10, 64)
	if err != nil {
		return types.PositionMeta{DEXName: b.DEXName()}
	}
	poolKey, _ := position.GetPositionPoolKey(posID)
	tl, tu, _ := position.GetPositionTicks(posID)
	liq, _ := position.GetPositionLiquidity(posID)
	u0, u1, _ := position.GetUnclaimedFee(posID)

	return types.PositionMeta{
		DEXName:    b.DEXName(),
		PoolName:   "GnoSwap LP #" + tokenID,
		PoolKey:    poolKey,
		TickLower:  int64(tl),
		TickUpper:  int64(tu),
		Liquidity:  liq,
		Unclaimed0: u0,
		Unclaimed1: u1,
	}
}

func Render(_ string) string {
	return "# AstroLock ↔ GnoSwap Bridge (Onyx)\n\n- **Collection:** `gno.land/r/gnoswap/gnft`\n- **Vault Address:** `" + vaultAddr.String() + "`\n"
}
