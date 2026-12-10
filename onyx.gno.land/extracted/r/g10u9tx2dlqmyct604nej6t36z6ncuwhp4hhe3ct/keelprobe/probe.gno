package keelprobe

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	ufmt "gno.land/p/nt/ufmt/v0"
	"gno.land/r/gnoland/wugnot"
	"gno.land/r/gnoswap/gns"
	pl "gno.land/r/gnoswap/pool"
	pos "gno.land/r/gnoswap/position"
	rt "gno.land/r/gnoswap/router"
)

const (
	wugnotKey = "gno.land/r/gnoland/wugnot.wugnot"
	gnsKey    = "gno.land/r/gnoswap/gns.GNS"
	poolKey   = "gno.land/r/gnoland/wugnot.wugnot:gno.land/r/gnoswap/gns.GNS:3000"
	feeTier   = uint32(3000)
)

var (
	owner      address
	lastPosID  uint64
	lastLiq    string
	lastReport string
)

func init(cur realm) {
	owner = cur.Previous().Address()
}

func ApproveGnoSwap(cur realm, amt int64) {
	poolAddr := chain.PackageAddress("gno.land/r/gnoswap/pool")
	routerAddr := chain.PackageAddress("gno.land/r/gnoswap/router")

	wugnot.Approve(cross, poolAddr, amt)
	wugnot.Approve(cross, routerAddr, amt)
	gns.Approve(cross, poolAddr, amt)
	gns.Approve(cross, routerAddr, amt)
}

func StepSwapAndMint(cur realm, amountWugnot int64, tickLower, tickUpper int32) (uint64, string, string, string) {
	realmAddr := runtime.CurrentRealm().Address()
	caller := cur.Previous().Address()
	if caller != owner {
		panic("probe: owner only")
	}

	// Pull wugnot from caller (caller must have approved realmAddr)
	wugnot.TransferFrom(cross, caller, realmAddr, amountWugnot)

	half := amountWugnot / 2
	deadline := time.Now().Unix() + 600

	_, outStr := rt.ExactInSingleSwapRoute(
		cross,
		wugnotKey,
		gnsKey,
		strconv.FormatInt(half, 10),
		poolKey,
		"1",
		"0",
		deadline,
		"",
	)

	bal0 := wugnot.BalanceOf(realmAddr)
	bal1 := gns.BalanceOf(realmAddr)

	posID, liq, used0, used1 := pos.Mint(
		cross,
		wugnotKey,
		gnsKey,
		feeTier,
		tickLower,
		tickUpper,
		strconv.FormatInt(bal0, 10),
		strconv.FormatInt(bal1, 10),
		"0",
		"0",
		deadline,
		realmAddr,
		"",
	)

	lastPosID = posID
	lastLiq = liq
	lastReport = ufmt.Sprintf(
		"MINTED posID=%d liq=%s swapOut=%s used0=%s used1=%s rem0=%d rem1=%d",
		posID, liq, outStr, used0, used1, wugnot.BalanceOf(realmAddr), gns.BalanceOf(realmAddr),
	)
	return posID, liq, used0, used1
}

func StepReposition(cur realm, newLower, newUpper int32) (uint64, string, string, string) {
	realmAddr := runtime.CurrentRealm().Address()
	if cur.Previous().Address() != owner {
		panic("probe: owner only")
	}
	if lastPosID == 0 || lastLiq == "" {
		panic("probe: no position")
	}

	deadline := time.Now().Unix() + 600
	_, _, fee0, fee1, amt0, amt1, _ := pos.DecreaseLiquidity(
		cross,
		lastPosID,
		lastLiq,
		"0",
		"0",
		deadline,
	)

	bal0 := wugnot.BalanceOf(realmAddr)
	bal1 := gns.BalanceOf(realmAddr)

	posID, newLiq, _, _, used0, used1 := pos.Reposition(
		cross,
		lastPosID,
		newLower,
		newUpper,
		strconv.FormatInt(bal0, 10),
		strconv.FormatInt(bal1, 10),
		"0",
		"0",
		deadline,
	)

	lastLiq = newLiq
	lastReport = ufmt.Sprintf(
		"REPOSITIONED posID=%d newLiq=%s decAmt0=%s decAmt1=%s fee0=%s fee1=%s used0=%s used1=%s",
		posID, newLiq, amt0, amt1, fee0, fee1, used0, used1,
	)
	return posID, newLiq, used0, used1
}

func ReadTwap(windowSec uint32) (int32, int32) {
	spotTick, err := pl.GetSlot0Tick(poolKey)
	if err != nil {
		panic(err)
	}
	cums, _, err := pl.Observe(poolKey, []uint32{windowSec, 0})
	if err != nil {
		panic(err)
	}
	delta := cums[1] - cums[0]
	w := int64(windowSec)
	twap := delta / w
	if delta < 0 && (delta%w) != 0 {
		twap--
	}
	return spotTick, int32(twap)
}

func Render(_ string) string {
	realmAddr := runtime.CurrentRealm().Address()
	spot, twap := ReadTwap(300)
	return ufmt.Sprintf(
		"# Keel Probe\n\nRealm: `%s`\nLastPosID: %d\nLastLiq: `%s`\nSpotTick: %d | TWAP(300s): %d\n\nReport: `%s`\n",
		realmAddr.String(), lastPosID, lastLiq, spot, twap, lastReport,
	)
}
