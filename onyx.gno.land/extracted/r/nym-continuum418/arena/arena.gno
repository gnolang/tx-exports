package arena

import (
	"chain"
	"chain/banker"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-continuum418/walras"
	"gno.land/p/nym-hypercycle327/flow"
	"gno.land/p/nym-parallax804/guard"
	"gno.land/r/nt/grc20reg/v0"
	"gno.land/r/nym-continuum418/continuum"
)

const (
	continuumLink = "/r/nym-continuum418/continuum"
	arenaLink     = "/r/nym-continuum418/arena"
)

var (
	ErrUnauthorized          = errors.New("arena: caller is not admin")
	ErrInsufficientBootstrap = errors.New("arena: attach at least 300000 ugnot to BootstrapArena")

	adminAddr         address
	nextTokenID       seqid.ID
	Token             *grc20.Token
	TokenKey          string
	ledger            *grc20.PrivateLedger
	USDCToken         *grc20.Token
	USDCTokenKey      string
	usdcLedger        *grc20.PrivateLedger
	MarketID          uint64
	GRC20MarketID     uint64
	grc20Bootstrapped bool
	SeededVaults      []uint64
	GRC20SeededVaults []uint64
	FaucetClaims      int64
	USDCFaucetClaims  int64

	deskCredits  []flow.Edge
	nextEdgeID   uint64
	LastNetting  flow.Result
	NettingCount int64
)

func init(cur realm) {
	adminAddr = cur.Previous().Address()
	InitToken(cur)
}

func mustArenaCaller(_ int, rlm realm) address {
	caller, err := guard.VerifyLiveCaller(0, rlm)
	if err != nil {
		panic(err)
	}
	return caller
}

// AdminAddress returns the immutable deployer/admin address of the Arena realm.
func AdminAddress() address {
	return adminAddr
}

// IsGRC20Bootstrapped reports whether Market #2 (EMBR/gnUSDC) has been bootstrapped.
func IsGRC20Bootstrapped() bool {
	return grc20Bootstrapped
}

// InitToken idempotently initializes both EMBR and gnUSDC GRC20 tokens and registers them in grc20reg/v0.
func InitToken(cur realm) {
	if Token == nil {
		Token, ledger = grc20.NewToken("Continuum Ember", "EMBR", 6, nextTokenID.Next(), cur)
		TokenKey = grc20reg.Register(cross(cur), Token, "EMBR")
	}
	if USDCToken == nil {
		USDCToken, usdcLedger = grc20.NewToken("Continuum Synthetic USD", "gnUSDC", 6, nextTokenID.Next(), cur)
		USDCTokenKey = grc20reg.Register(cross(cur), USDCToken, "gnUSDC")
	}
}

// BalanceOf returns addr's EMBR token balance.
func BalanceOf(addr address) int64 {
	if Token == nil {
		return 0
	}
	return Token.BalanceOf(addr)
}

// BalanceOfUSDC returns addr's gnUSDC token balance.
func BalanceOfUSDC(addr address) int64 {
	if USDCToken == nil {
		return 0
	}
	return USDCToken.BalanceOf(addr)
}

// Approve sets spender's EMBR allowance on behalf of the transaction caller.
func Approve(cur realm, spender address, amount int64) {
	if Token == nil {
		InitToken(cur)
	}
	caller := mustArenaCaller(0, cur)
	if err := ledger.ImpersonateTeller(caller).Approve(0, cur, spender, amount); err != nil {
		panic(err)
	}
}

// ApproveUSDC sets spender's gnUSDC allowance on behalf of the transaction caller.
func ApproveUSDC(cur realm, spender address, amount int64) {
	if USDCToken == nil {
		InitToken(cur)
	}
	caller := mustArenaCaller(0, cur)
	if err := usdcLedger.ImpersonateTeller(caller).Approve(0, cur, spender, amount); err != nil {
		panic(err)
	}
}

// Transfer moves EMBR tokens from the transaction caller to recipient.
func Transfer(cur realm, to address, amount int64) {
	if Token == nil {
		InitToken(cur)
	}
	caller := mustArenaCaller(0, cur)
	if err := ledger.ImpersonateTeller(caller).Transfer(0, cur, to, amount); err != nil {
		panic(err)
	}
}

// TransferUSDC moves gnUSDC tokens from the transaction caller to recipient.
func TransferUSDC(cur realm, to address, amount int64) {
	if USDCToken == nil {
		InitToken(cur)
	}
	caller := mustArenaCaller(0, cur)
	if err := usdcLedger.ImpersonateTeller(caller).Transfer(0, cur, to, amount); err != nil {
		panic(err)
	}
}

// Faucet mints 10,000 test EMBR to any caller so judges and users can trade immediately.
func Faucet(cur realm) int64 {
	if Token == nil {
		InitToken(cur)
	}
	caller := mustArenaCaller(0, cur)
	const drip = 10_000
	if err := ledger.Mint(caller, drip); err != nil {
		panic(err)
	}
	FaucetClaims++
	return drip
}

// FaucetUSDC mints 10,000 test gnUSDC to any caller for pure GRC20/GRC20 trading on Market #2.
func FaucetUSDC(cur realm) int64 {
	if USDCToken == nil {
		InitToken(cur)
	}
	caller := mustArenaCaller(0, cur)
	const drip = 10_000
	if err := usdcLedger.Mint(caller, drip); err != nil {
		panic(err)
	}
	USDCFaucetClaims++
	return drip
}

// BootstrapArena creates Market #1 (EMBR/ugnot) on r/continuum and seeds 3 competing functional vaults:
//  1. Avellaneda-Stoikov inventory-skewed MM
//  2. Concentrated-Band LP [1.20 .. 3.20]
//  3. Zero-keeper Dutch-TWAMM auction
//
// Attach >= 300,000 ugnot when calling on onyx-1 to fund the 3 vaults' quote reserves with zero dust.
func BootstrapArena(cur realm) uint64 {
	caller := mustArenaCaller(0, cur)
	if adminAddr == "" {
		adminAddr = caller
	}
	if Token == nil || USDCToken == nil {
		InitToken(cur)
	}
	if MarketID != 0 {
		return MarketID
	}

	arenaAddr := cur.Address()
	// Observe MsgCall send-envelope for Gno v1.8 UnobservedSendError compliance.
	if cur.Previous().IsUserCall() {
		ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
		ob.SendCoins(arenaAddr, arenaAddr, chain.Coins{})
	}
	ro := banker.NewReadonlyBanker()
	availQuote := ro.GetCoin(arenaAddr, "ugnot")
	if availQuote < 300_000 {
		panic(ErrInsufficientBootstrap)
	}

	MarketID = continuum.CreateMarket(cross(cur), "EMBR", Token, 20, 500_000, 5_000_000, 2_000_000)

	// Mint base inventory to this arena realm to seed the 3 vaults.
	if err := ledger.Mint(arenaAddr, 30_000); err != nil {
		panic(err)
	}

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
	hubAddr := chain.PackageAddress("gno.land/r/nym-continuum418/continuum")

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

// BootstrapGRC20Market opens Market #2 ("EMBR/gnUSDC") via continuum.CreateGRC20Market and seeds
// Vault #4 (AvellanedaStoikov) and Vault #5 (ConcentratedBand) with EMBR + gnUSDC liquidity.
// Non-payable, admin-only, and idempotent via grc20Bootstrapped.
func BootstrapGRC20Market(cur realm) uint64 {
	caller := mustArenaCaller(0, cur)
	if adminAddr == "" {
		adminAddr = caller
	}
	if caller != adminAddr {
		panic(ErrUnauthorized)
	}
	if grc20Bootstrapped {
		return GRC20MarketID
	}
	if Token == nil || USDCToken == nil {
		InitToken(cur)
	}

	GRC20MarketID = continuum.CreateGRC20Market(cross(cur), "EMBR", Token, USDCToken, 20, 500_000, 5_000_000, 2_000_000)

	arenaAddr := cur.Address()
	const perVaultBase int64 = 10_000
	const perVaultQuote int64 = 30_000

	if err := ledger.Mint(arenaAddr, 2*perVaultBase); err != nil {
		panic(err)
	}
	if err := usdcLedger.Mint(arenaAddr, 2*perVaultQuote); err != nil {
		panic(err)
	}

	v4 := continuum.CreateAvellanedaVault(cross(cur), GRC20MarketID, 2_000_000, 50, 600, 10_000, 500, 3_000)
	v5 := continuum.CreateBandVault(cross(cur), GRC20MarketID, 1_200_000, 3_200_000, 20_000)

	GRC20SeededVaults = []uint64{v4, v5}
	for _, vid := range GRC20SeededVaults {
		_, subAddr, _, _, _, _ := continuum.GetVaultSnapshot(vid)
		if err := ledger.Approve(arenaAddr, subAddr, perVaultBase); err != nil {
			panic(err)
		}
		if err := usdcLedger.Approve(arenaAddr, subAddr, perVaultQuote); err != nil {
			panic(err)
		}
		continuum.DepositVaultBase(cross(cur), vid, perVaultBase)
		continuum.DepositVaultQuoteGRC20(cross(cur), vid, perVaultQuote)
	}

	grc20Bootstrapped = true

	chain.Emit("GRC20MarketBootstrapped",
		"market_id", strconv.FormatUint(GRC20MarketID, 10),
		"vault_4", strconv.FormatUint(v4, 10),
		"vault_5", strconv.FormatUint(v5, 10),
	)
	return GRC20MarketID
}

// NetLPDeskCredits compresses cyclic inter-desk EMBR rebalance obligations across the 3 LP desks
// via gno.land/p/nym-hypercycle327/flow.CancelCycles prior to Walrasian batch clearing.
func NetLPDeskCredits(cur realm) flow.Result {
	_ = mustArenaCaller(0, cur)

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
	b.WriteString(ufmt.Sprintf("- **Registered Tokens (`grc20reg/v0`):** `%s` (6 dec) | `%s` (6 dec)\n\n", TokenKey, USDCTokenKey))

	if MarketID == 0 && !grc20Bootstrapped {
		b.WriteString("Arena not bootstrapped yet. Call `BootstrapArena` (>= 300,000 `ugnot`) and `BootstrapGRC20Market`.\n")
		return b.String()
	}

	if MarketID != 0 {
		sym, lastP, volB, _, fees, batches, vCnt, iCnt := continuum.GetMarketSnapshot(MarketID)
		b.WriteString(ufmt.Sprintf("- **Market #1 (Native Quote):** [#%d (%s/ugnot)](%s:market/%d) | **GRC20 Key:** `%s`\n",
			MarketID, sym, continuumLink, MarketID, TokenKey))
		b.WriteString(ufmt.Sprintf("- **Last Clearing p\\*:** `%s` | **Volume (Base):** `%d` | **Batches:** `%d` | **Fees:** `%d ugnot`\n",
			fmtArenaPrice(lastP), volB, batches, fees))
		b.WriteString(ufmt.Sprintf("- **Active Vaults:** `%d` | **Pending Intents:** `%d` | **EMBR Faucet Claims:** `%d` | **gnUSDC Faucet Claims:** `%d`\n",
			vCnt, iCnt, FaucetClaims, USDCFaucetClaims))
	}

	if grc20Bootstrapped {
		sym2, lastP2, volB2, _, fees2, batches2, vCnt2, iCnt2 := continuum.GetMarketSnapshot(GRC20MarketID)
		b.WriteString(ufmt.Sprintf("- **Market #2 (GRC20/GRC20):** [#%d (%s/gnUSDC)](%s:market/%d) | **Quote Key:** `%s`\n",
			GRC20MarketID, sym2, continuumLink, GRC20MarketID, USDCTokenKey))
		b.WriteString(ufmt.Sprintf("- **Market #2 Last p\\*:** `%s` | **Volume:** `%d` | **Batches:** `%d` | **Fees:** `%d gnUSDC` | **Vaults:** `%d` | **Intents:** `%d`\n",
			fmtArenaPrice(lastP2), volB2, batches2, fees2, vCnt2, iCnt2))
	}

	b.WriteString(ufmt.Sprintf("- **Hypercycle LP Desk Netting:** `%d` runs (`%d EMBR` cleared, `%d bps` compression)\n\n",
		NettingCount, LastNetting.TotalCleared, LastNetting.CompressionBps))

	b.WriteString("## Seeded Functional Vaults\n\n")
	b.WriteString("| Vault | Market | Manifold | Sub-Realm | Base (EMBR) | Quote |\n")
	b.WriteString("|------:|-------:|----------|-----------|------------:|------:|\n")
	for _, vid := range SeededVaults {
		_, subAddr, kind, bBal, qBal, _ := continuum.GetVaultSnapshot(vid)
		b.WriteString(ufmt.Sprintf("| [#%d](%s:vault/%d) | #%d | `%s` | `%s` | %d | %d ugnot |\n",
			vid, continuumLink, vid, MarketID, kind, subAddr.String(), bBal, qBal))
	}
	for _, vid := range GRC20SeededVaults {
		_, subAddr, kind, bBal, qBal, _ := continuum.GetVaultSnapshot(vid)
		b.WriteString(ufmt.Sprintf("| [#%d](%s:vault/%d) | #%d | `%s` | `%s` | %d | %d gnUSDC |\n",
			vid, continuumLink, vid, GRC20MarketID, kind, subAddr.String(), bBal, qBal))
	}
	return b.String()
}

func renderArenaAgent() string {
	var b strings.Builder
	b.WriteString("# Continuum Arena Agent Feed (gnomcp)\n")
	b.WriteString("pkg: gno.land/r/nym-continuum418/arena\n")
	b.WriteString(ufmt.Sprintf("mkt1_id: %d | mkt2_id: %d | embr_key: %s | usdc_key: %s\n",
		MarketID, GRC20MarketID, TokenKey, USDCTokenKey))
	b.WriteString(ufmt.Sprintf("faucet_embr: %d | faucet_usdc: %d | netting_runs: %d | last_cleared_embr: %d\n\n",
		FaucetClaims, USDCFaucetClaims, NettingCount, LastNetting.TotalCleared))
	if MarketID != 0 {
		sym, lastP, volB, _, _, batches, vCnt, iCnt := continuum.GetMarketSnapshot(MarketID)
		b.WriteString(ufmt.Sprintf("mkt1: %s/ugnot last_p=%s(%d) vol=%d batches=%d vaults=%d intents=%d\n",
			sym, fmtArenaPrice(lastP), lastP, volB, batches, vCnt, iCnt))
	}
	if grc20Bootstrapped {
		sym2, lastP2, volB2, _, _, batches2, vCnt2, iCnt2 := continuum.GetMarketSnapshot(GRC20MarketID)
		b.WriteString(ufmt.Sprintf("mkt2: %s/gnUSDC last_p=%s(%d) vol=%d batches=%d vaults=%d intents=%d\n",
			sym2, fmtArenaPrice(lastP2), lastP2, volB2, batches2, vCnt2, iCnt2))
	}
	b.WriteString("\n## gnomcp Read & Write\n")
	b.WriteString("- eval: gno_eval(pkg_path=\"gno.land/r/nym-continuum418/arena\", expr=\"BalanceOfUSDC(\\\"g1...\\\")\")\n")
	b.WriteString("- auth: gno_auth_status() -> required before any gno_call\n")
	b.WriteString("- drip: gno_call(pkg_path=\"gno.land/r/nym-continuum418/arena\", fnc=\"Faucet\", args=[])\n")
	b.WriteString("- usdc: gno_call(pkg_path=\"gno.land/r/nym-continuum418/arena\", fnc=\"FaucetUSDC\", args=[])\n")
	b.WriteString("- appr: gno_call(pkg_path=\"gno.land/r/nym-continuum418/arena\", fnc=\"ApproveUSDC\", args=[\"<continuum-addr>\",\"1200\"])\n")
	b.WriteString("- net:  gno_call(pkg_path=\"gno.land/r/nym-continuum418/arena\", fnc=\"NetLPDeskCredits\", args=[])\n")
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
