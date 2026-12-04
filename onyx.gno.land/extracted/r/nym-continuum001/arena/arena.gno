package arena

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-continuum001/walras"
	"gno.land/p/nym-hypercycle001/flow"
	"gno.land/r/nt/grc20reg/v0"
	"gno.land/r/nym-continuum001/continuum"
)

const (
	continuumLink = "/r/nym-continuum001/continuum"
	arenaLink     = "/r/nym-continuum001/arena"
)

var (
	Token        *grc20.Token
	TokenKey     string
	ledger       *grc20.PrivateLedger
	MarketID     uint64
	SeededVaults []uint64
	FaucetClaims int64

	deskCredits  []flow.Edge
	nextEdgeID   uint64
	LastNetting  flow.Result
	NettingCount int64
)

// InitToken initializes the EMBR GRC20 token bound to this realm and registers it in grc20reg.
func InitToken(cur realm) {
	if Token != nil {
		return
	}
	Token, ledger = grc20.NewToken("Ember", "EMBR", 0, 0, cur)
	TokenKey = grc20reg.Register(cross(cur), Token, "embr")
}

// BalanceOf returns addr's EMBR token balance.
func BalanceOf(addr address) int64 {
	if Token == nil {
		return 0
	}
	return Token.BalanceOf(addr)
}

// Approve sets spender's EMBR allowance on behalf of the transaction caller.
func Approve(cur realm, spender address, amount int64) {
	if Token == nil {
		InitToken(cur)
	}
	caller := cur.Previous().Address()
	if err := ledger.ImpersonateTeller(caller).Approve(0, cur, spender, amount); err != nil {
		panic(err)
	}
}

// Transfer moves EMBR tokens from the transaction caller to recipient.
func Transfer(cur realm, to address, amount int64) {
	if Token == nil {
		InitToken(cur)
	}
	caller := cur.Previous().Address()
	if err := ledger.ImpersonateTeller(caller).Transfer(0, cur, to, amount); err != nil {
		panic(err)
	}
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
// Attach >= 300,000 ugnot when calling on onyx-1 to fund the 3 vaults' quote reserves with zero dust.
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
	vaultQuotes := []int64{
		perVaultQuote,
		perVaultQuote,
		availQuote - 2*perVaultQuote, // Remainder goes to Vault #3 so 0 ugnot dust is stranded
	}

	// 1. Avellaneda-Stoikov MM vault (mid=2.00, 1% spread, 6% max skew)
	v1 := continuum.CreateAvellanedaVault(cross(cur), MarketID, 2_000_000, 50, 600, 10_000, 500, 3_000)
	// 2. Concentrated-Band vault [1.20 .. 3.20]
	v2 := continuum.CreateBandVault(cross(cur), MarketID, 1_200_000, 3_200_000, 20_000)
	// 3. Zero-keeper Dutch-TWAMM selling vault decaying from 2.60 -> 1.60 over 500 blocks
	h := continuum.CurrentHeight()
	v3 := continuum.CreateTWAMMVault(cross(cur), MarketID, h, h+500, 2_600_000, 1_600_000, 10_000, false)

	SeededVaults = []uint64{v1, v2, v3}
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	hubAddr := chain.PackageAddress("gno.land/r/nym-continuum001/continuum")

	for i, vid := range SeededVaults {
		_, subAddr, _, _, _, _ := continuum.GetVaultSnapshot(vid)
		if err := ledger.Approve(arenaAddr, subAddr, 10_000); err != nil {
			panic(err)
		}
		continuum.DepositVaultBase(cross(cur), vid, 10_000)
		qAmt := vaultQuotes[i]
		if qAmt > 0 {
			rb.SendCoins(arenaAddr, hubAddr, chain.Coins{{Denom: "ugnot", Amount: qAmt}})
			continuum.DepositVaultQuote(cross(cur), vid)
		}
	}

	// Seed initial inter-desk EMBR rebalance credit ring across the 3 LP desks.
	deskCredits = []flow.Edge{
		{ID: 1, From: "desk-1:avellaneda", To: "desk-2:band", Amount: 1_500},
		{ID: 2, From: "desk-2:band", To: "desk-3:twamm", Amount: 1_200},
		{ID: 3, From: "desk-3:twamm", To: "desk-1:avellaneda", Amount: 900},
	}
	nextEdgeID = 3

	return MarketID
}

// NetLPDeskCredits compresses cyclic inter-desk EMBR rebalance obligations across the 3 LP desks
// via gno.land/p/nym-hypercycle001/flow.CancelCycles prior to Walrasian batch clearing.
func NetLPDeskCredits(cur realm) flow.Result {
	_ = cur.Previous().Address()

	// Append live inventory-skew rebalance obligations across the 3 seeded desks if present.
	if len(SeededVaults) == 3 {
		_, _, _, b1, _, _ := continuum.GetVaultSnapshot(SeededVaults[0])
		_, _, _, b2, _, _ := continuum.GetVaultSnapshot(SeededVaults[1])
		_, _, _, b3, _, _ := continuum.GetVaultSnapshot(SeededVaults[2])
		if b1 > b2+200 {
			nextEdgeID++
			deskCredits = append(deskCredits, flow.Edge{ID: nextEdgeID, From: "desk-1:avellaneda", To: "desk-2:band", Amount: (b1 - b2) / 4})
		}
		if b2 > b3+200 {
			nextEdgeID++
			deskCredits = append(deskCredits, flow.Edge{ID: nextEdgeID, From: "desk-2:band", To: "desk-3:twamm", Amount: (b2 - b3) / 4})
		}
		if b3 > b1+200 {
			nextEdgeID++
			deskCredits = append(deskCredits, flow.Edge{ID: nextEdgeID, From: "desk-3:twamm", To: "desk-1:avellaneda", Amount: (b3 - b1) / 4})
		}
	}

	res := flow.CancelCycles(deskCredits)
	deskCredits = res.ResidualEdges
	LastNetting = res
	NettingCount++

	chain.Emit("LPDeskCreditsNetted",
		"gross_before", strconv.FormatInt(res.GrossBefore, 10),
		"total_cleared", strconv.FormatInt(res.TotalCleared, 10),
		"residual_after", strconv.FormatInt(res.ResidualAfter, 10),
		"compression_bps", strconv.FormatInt(res.CompressionBps, 10),
	)
	return res
}

func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path == "agent" {
		return renderArenaAgent()
	}

	var b strings.Builder
	b.WriteString("# Continuum Arena - Live Functional Liquidity Sandbox\n\n")
	b.WriteString("[Open Continuum Terminal](" + continuumLink + ") | [Agent / gnomcp Feed (:agent)](" + arenaLink + ":agent)\n\n")
	if MarketID == 0 {
		b.WriteString("Arena not bootstrapped yet. Call `BootstrapArena` with `ugnot` attached.\n")
		return b.String()
	}
	sym, lastP, volB, _, fees, batches, vCnt, iCnt := continuum.GetMarketSnapshot(MarketID)
	b.WriteString(ufmt.Sprintf("- **Live Market:** [#%d (%s/ugnot)](%s:market/%d) | **GRC20 Registry Key:** `%s`\n",
		MarketID, sym, continuumLink, MarketID, TokenKey))
	b.WriteString(ufmt.Sprintf("- **Last Clearing p\\*:** `%s` | **Volume (Base):** `%d` | **Batches:** `%d` | **Fees:** `%d ugnot`\n",
		fmtArenaPrice(lastP), volB, batches, fees))
	b.WriteString(ufmt.Sprintf("- **Active Vaults:** `%d` | **Pending Intents:** `%d` | **EMBR Faucet Claims:** `%d`\n",
		vCnt, iCnt, FaucetClaims))
	b.WriteString(ufmt.Sprintf("- **Hypercycle LP Desk Netting:** `%d` runs (`%d EMBR` cleared, `%d bps` compression)\n\n",
		NettingCount, LastNetting.TotalCleared, LastNetting.CompressionBps))

	b.WriteString("## Seeded Functional Vaults\n\n")
	b.WriteString("| Vault | Manifold | Sub-Realm | Base (EMBR) | Quote (ugnot) |\n")
	b.WriteString("|------:|----------|-----------|------------:|--------------:|\n")
	for _, vid := range SeededVaults {
		_, subAddr, kind, bBal, qBal, _ := continuum.GetVaultSnapshot(vid)
		b.WriteString(ufmt.Sprintf("| [#%d](%s:vault/%d) | `%s` | `%s` | %d | %d |\n",
			vid, continuumLink, vid, kind, subAddr.String(), bBal, qBal))
	}
	return b.String()
}

func renderArenaAgent() string {
	var b strings.Builder
	b.WriteString("# Continuum Arena Agent Feed (gnomcp)\n")
	b.WriteString("pkg: gno.land/r/nym-continuum001/arena\n")
	b.WriteString(ufmt.Sprintf("market_id: %d | token_key: %s | faucet_claims: %d | netting_runs: %d | last_cleared_embr: %d\n\n",
		MarketID, TokenKey, FaucetClaims, NettingCount, LastNetting.TotalCleared))
	if MarketID != 0 {
		sym, lastP, volB, _, _, batches, vCnt, iCnt := continuum.GetMarketSnapshot(MarketID)
		b.WriteString(ufmt.Sprintf("market: %s/ugnot last_p=%s(%d) vol=%d batches=%d vaults=%d intents=%d\n\n",
			sym, fmtArenaPrice(lastP), lastP, volB, batches, vCnt, iCnt))
	}
	b.WriteString("## gnomcp Read & Write\n")
	b.WriteString("- eval: gno_eval(pkg_path=\"gno.land/r/nym-continuum001/arena\", expr=\"BalanceOf(\\\"g1...\\\")\")\n")
	b.WriteString("- auth: gno_auth_status() -> required before any gno_call\n")
	b.WriteString("- drip: gno_call(pkg_path=\"gno.land/r/nym-continuum001/arena\", fnc=\"Faucet\", args=[])\n")
	b.WriteString("- appr: gno_call(pkg_path=\"gno.land/r/nym-continuum001/arena\", fnc=\"Approve\", args=[\"<continuum-addr>\",\"1000\"])\n")
	b.WriteString("- net:  gno_call(pkg_path=\"gno.land/r/nym-continuum001/arena\", fnc=\"NetLPDeskCredits\", args=[])\n")
	return b.String()
}

func fmtArenaPrice(p int64) string {
	whole := p / walras.PriceScale
	frac := p % walras.PriceScale
	if frac < 0 {
		frac = -frac
	}
	f4 := frac / 100
	s := strconv.FormatInt(f4, 10)
	for len(s) < 4 {
		s = "0" + s
	}
	return ufmt.Sprintf("%d.%s", whole, s)
}
