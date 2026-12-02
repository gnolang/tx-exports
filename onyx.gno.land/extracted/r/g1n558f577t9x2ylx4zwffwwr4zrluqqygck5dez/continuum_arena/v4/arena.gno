package continuum_arena

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1n558f577t9x2ylx4zwffwwr4zrluqqygck5dez/continuum/v3"
)

var (
	Token        *grc20.Token
	ledger       *grc20.PrivateLedger
	MarketID     uint64
	SeededVaults []uint64
	FaucetClaims int64
)

func init() {
	// Realm init has cur available via init(cur realm) in Gno v1.8 — initialized lazily in BootstrapArena
	// or init(cur realm) below.
}

// InitToken initializes the EMBR demo GRC20 token bound to this realm.
func InitToken(cur realm) {
	if Token != nil {
		return
	}
	Token, ledger = grc20.NewToken("Ember", "EMBR", 0, 0, cur)
}

// Faucet mints 10,000 test EMBR to any caller on onyx-1 so judges/users can trade immediately.
func Faucet(cur realm) int64 {
	if Token == nil {
		InitToken(cur)
	}
	caller := cur.Previous().Address()
	const drip = 10_000
	if err := ledger.Mint(caller, drip); err != nil {
		panic(err)
	}
	FaucetClaims++
	return drip
}

// BootstrapArena creates Market #1 (EMBR/ugnot) on r/continuum and seeds 3 competing functional vaults:
//   1. Avellaneda-Stoikov inventory-skewed MM
//   2. Concentrated-Band LP [1.20 .. 3.20]
//   3. Zero-keeper Dutch-TWAMM auction
// Attach >= 300,000 ugnot when calling on onyx-1 to fund the 3 vaults' quote reserves.
func BootstrapArena(cur realm) uint64 {
	if Token == nil {
		InitToken(cur)
	}
	if MarketID != 0 {
		return MarketID
	}

	MarketID = continuum.CreateMarket(cross(cur), "EMBR", Token, 20, 500_000, 5_000_000, 2_000_000)

	// Mint base inventory to this arena realm to seed the 3 vaults.
	arenaAddr := cur.Address()
	if err := ledger.Mint(arenaAddr, 30_000); err != nil {
		panic(err)
	}

	// Observe MsgCall send-envelope for Gno v1.8 UnobservedSendError compliance.
	if cur.Previous().IsUserCall() {
		ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
		ob.SendCoins(arenaAddr, arenaAddr, chain.Coins{})
	}
	ro := banker.NewReadonlyBanker()
	availQuote := ro.GetCoin(arenaAddr, "ugnot")
	perVaultQuote := availQuote / 3

	// 1. Avellaneda-Stoikov MM vault (mid=2.00, 1% spread, 6% max skew)
	v1 := continuum.CreateAvellanedaVault(cross(cur), MarketID, 2_000_000, 50, 600, 10_000, 500, 3_000)
	// 2. Concentrated-Band vault [1.20 .. 3.20]
	v2 := continuum.CreateBandVault(cross(cur), MarketID, 1_200_000, 3_200_000, 20_000)
	// 3. Zero-keeper Dutch-TWAMM selling vault decaying from 2.60 -> 1.60 over 500 blocks
	h := continuum.CurrentHeight()
	v3 := continuum.CreateTWAMMVault(cross(cur), MarketID, h, h+500, 2_600_000, 1_600_000, 10_000, false)

	SeededVaults = []uint64{v1, v2, v3}
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	hubAddr := chain.PackageAddress("gno.land/r/g1n558f577t9x2ylx4zwffwwr4zrluqqygck5dez/continuum/v3")

	for _, vid := range SeededVaults {
		_, subAddr, _, _, _, _ := continuum.GetVaultSnapshot(vid)
		if err := ledger.Approve(arenaAddr, subAddr, 10_000); err != nil {
			panic(err)
		}
		continuum.DepositVaultBase(cross(cur), vid, 10_000)
		if perVaultQuote > 0 {
			rb.SendCoins(arenaAddr, hubAddr, chain.Coins{{Denom: "ugnot", Amount: perVaultQuote}})
			continuum.DepositVaultQuote(cross(cur), vid)
		}
	}

	return MarketID
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Continuum Arena — Live Functional Liquidity Sandbox\n\n")
	if MarketID == 0 {
		b.WriteString("Arena not bootstrapped yet. Call `BootstrapArena` with `ugnot` attached.\n")
		return b.String()
	}
	sym, lastP, volB, _, fees, batches, vCnt, iCnt := continuum.GetMarketSnapshot(MarketID)
	b.WriteString(ufmt.Sprintf("- **Live Market:** `#%d (%s / ugnot)` -> [Open Continuum Terminal](/r/g1n558f577t9x2ylx4zwffwwr4zrluqqygck5dez/continuum/v3:market/%d)\n", MarketID, sym, MarketID))
	b.WriteString(ufmt.Sprintf("- **Last Clearing p*:** `%d` | **Volume (Base):** `%d` | **Batches:** `%d` | **Fees:** `%d ugnot`\n", lastP, volB, batches, fees))
	b.WriteString(ufmt.Sprintf("- **Active Vaults:** `%d` | **Pending Intents:** `%d` | **EMBR Faucet Claims:** `%d`\n\n", vCnt, iCnt, FaucetClaims))
	b.WriteString("## Seeded Functional Vaults\n\n")
	for _, vid := range SeededVaults {
		_, subAddr, kind, bBal, qBal, _ := continuum.GetVaultSnapshot(vid)
		b.WriteString(ufmt.Sprintf("- Vault `#%s` (`%s`): `%s` — `%d EMBR`, `%d ugnot`\n",
			strconv.FormatUint(vid, 10), kind, subAddr.String(), bBal, qBal))
	}
	return b.String()
}
