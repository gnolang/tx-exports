package mintmark

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"math"
	"strconv"
	"strings"

	"gno.land/p/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/banknote/v2"
	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

func initRouter() {
	baseURL, _, _ = strings.Cut(txlink.NewLink("Render").URL(), "$")

	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("s/{symbol}", renderSeriesDetail)
	router.HandleFunc("sim/{symbol}/{units}/{delta}", renderSimulator)
	router.HandleFunc("api/state", renderAPIState)
}

// Render serves the multi-page Gnoweb UI and deterministic :api/state JSON endpoint.
func Render(path string) string {
	return router.Render(path)
}

func routeURL(route string) string {
	if route == "" {
		return baseURL
	}
	return baseURL + ":" + route
}

// kioskBaseURL maps ".../mintmark" to ".../mintmark_kiosk" and
// ".../mintmark/v2" to ".../mintmark_kiosk/v2".
func kioskBaseURL() string {
	i := strings.LastIndex(baseURL, "/")
	if i >= 0 && isVersionElem(baseURL[i+1:]) {
		return baseURL[:i] + "_kiosk" + baseURL[i:]
	}
	return baseURL + "_kiosk"
}

func isVersionElem(s string) bool {
	if len(s) < 2 || s[0] != 'v' {
		return false
	}
	for i := 1; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

func minInt64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}

func clampPresetUnits(maxSupply int64, targets ...int64) []int64 {
	if maxSupply <= 0 {
		return nil
	}
	var out []int64
	for _, t := range targets {
		u := minInt64(t, maxSupply)
		if u <= 0 {
			continue
		}
		dup := false
		for _, prev := range out {
			if prev == u {
				dup = true
				break
			}
		}
		if !dup {
			out = append(out, u)
		}
	}
	return out
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 16 {
		return s
	}
	return s[:10] + "..." + s[len(s)-6:]
}

func escapeJSON(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(ufmt.Sprintf(`\u%04x`, int(c)))
			} else {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	ro := banker.NewReadonlyBanker()
	pkgPath := realmPkgPath
	now := runtime.ChainHeight()

	var totalVault, totalCommons, totalSettled int64
	activeCount := 0
	for _, sym := range seriesOrder {
		s := getSeries(sym)
		totalVault += ro.GetCoin(s.SubAddr, nativeDenom)
		totalCommons += s.TotalCommonsPaid
		totalSettled += s.TotalKioskSettled
		if !s.Reclaimed && !s.Spec.IsExpired(now) {
			activeCount++
		}
	}

	var out strings.Builder
	out.WriteString("# MintMark\n\n")
	out.WriteString("Community money for a tavern, a DAO or a hackathon: stipends that expire, money that loses value if you sit on it, and vouchers a sponsor pays half of. Each note is a real coin in the chain's bank (it shows up in `bank/balances` and moves with a plain send), every note is backed by ugnot locked in that series' own vault, and a shop takes notes in one transaction with no approve step.\n\n")
	out.WriteString("Built on four gno.land features: realm-issued coins (`BankerTypeRealmIssue`), one sub-account vault per series (`cur.Sub`), the per-transaction `BankerTypeOriginSend` banker, and reserve checks with `NewReadonlyBanker`.\n\n")

	out.WriteString(ufmt.Sprintf(
		`<gno-button href="%s" label="Open Tavern Kiosk (1-Tx Pay)" variant="success" /> <gno-button href="%s" label="Live JSON (:api/state)" variant="outline" />`,
		kioskBaseURL(),
		routeURL("api/state"),
	))
	out.WriteString("\n\n")

	// 3 KPI columns via p/moul/md/v0 (emits v1.8.1 <gno-columns-sep>).
	cols := []string{
		ufmt.Sprintf("### Isolated Vault Reserves\n**%s ugnot**\n\nHeld across %d independent `cur.Sub` accounts", banknote.FormatInt(totalVault), len(seriesOrder)),
		ufmt.Sprintf("### Active Note Series\n**%d active** / %d total\n\nBlock height `#%s` on `%s`", activeCount, len(seriesOrder), banknote.FormatInt(now), runtime.ChainID()),
		ufmt.Sprintf("### Settlement & Commons\n**%s ugnot** kiosk 1-Tx\n\n**%s ugnot** flowed to Commons Vaults", banknote.FormatInt(totalSettled), banknote.FormatInt(totalCommons)),
	}
	out.WriteString(md.Columns(cols, false))
	out.WriteString("\n")

	out.WriteString("## Live Banknote Series\n\n")
	if len(seriesOrder) == 0 {
		out.WriteString("No banknote series registered yet. Use `CreateSeries` below to register the first native series.\n\n")
	} else {
		limit := len(seriesOrder)
		if limit > renderListLimit {
			limit = renderListLimit
		}
		for i := 0; i < limit; i++ {
			sym := seriesOrder[i]
			s := getSeries(sym)
			denom := chain.CoinDenom(pkgPath, sym)
			vault := ro.GetCoin(s.SubAddr, nativeDenom)
			supply := ro.TotalCoin(denom)

			out.WriteString(ufmt.Sprintf("### %s (`%s`)\n\n", sanitize.InlineText(s.Spec.Title), sym))
			out.WriteString(banknote.RenderNoteSVG(s.Spec, denom, vault, supply, now))
			out.WriteString("\n\n")

			detailHref := routeURL("s/" + sym)
			actionRow := ufmt.Sprintf(`<gno-button href="%s" label="Inspect &amp; Audit %s" variant="tip" />`, detailHref, sym)
			if !s.Reclaimed && !s.Spec.IsExpired(now) {
				preset := minInt64(10, s.Spec.MaxSupply)
				if s.Spec.Mode == banknote.ModeCoFunded {
					unitUser, _, _, err := banknote.CoFundSplit(s.Spec, preset)
					if err == nil {
						mintHref := txlink.NewLink("CoFundMint").AddArgs("symbol", sym, "recipient", "").SetSend(ufmt.Sprintf("%dugnot", unitUser)).URL()
						actionRow += ufmt.Sprintf(` <gno-button href="%s" label="Co-Fund Mint %s %s (%s ugnot)" variant="success" />`, mintHref, banknote.FormatInt(preset), sym, banknote.FormatInt(unitUser))
					}
				} else {
					cost := mintCostNow(s, preset, now)
					mintHref := txlink.NewLink("Mint").AddArgs("symbol", sym, "recipient", "", "units", strconv.FormatInt(preset, 10)).SetSend(ufmt.Sprintf("%dugnot", cost)).URL()
					actionRow += ufmt.Sprintf(` <gno-button href="%s" label="Mint %s %s (%s ugnot)" variant="success" />`, mintHref, banknote.FormatInt(preset), sym, banknote.FormatInt(cost))
				}
			} else if s.Spec.IsClosed(now) && !s.Reclaimed {
				reclaimHref := txlink.NewLink("ReclaimExpired").AddArgs("symbol", sym).URL()
				actionRow += ufmt.Sprintf(` <gno-button href="%s" label="Reclaim Expired Vault" variant="warning" />`, reclaimHref)
			}
			if s.Spec.Mode == banknote.ModeDemurrage {
				simUnits := minInt64(100, s.Spec.MaxSupply)
				simHref := routeURL(ufmt.Sprintf("sim/%s/%d/2500", sym, simUnits))
				actionRow += ufmt.Sprintf(` <gno-button href="%s" label="Simulate +2,500 Blocks" variant="outline" />`, simHref)
			}
			out.WriteString(actionRow + "\n\n")
		}
	}

	if len(recentActivity) > 0 {
		out.WriteString("## Recent On-Chain Activity\n\n")
		out.WriteString("| Block | Event | Series | Actor | Units | Amount (ugnot) |\n")
		out.WriteString("| --- | --- | --- | --- | ---: | ---: |\n")
		for i := len(recentActivity) - 1; i >= 0; i-- {
			ev := recentActivity[i]
			out.WriteString(ufmt.Sprintf("| #%s | %s | `%s` | `%s` | %s | %s |\n",
				banknote.FormatInt(ev.Height),
				sanitize.TableCell(ev.Kind),
				ev.Symbol,
				shortAddr(ev.Actor),
				banknote.FormatInt(ev.Units),
				banknote.FormatInt(ev.Ugnot),
			))
		}
		out.WriteString("\n")
	}

	out.WriteString("## Create a New Banknote Series\n\n")
	out.WriteString("**Mode values**: `1` = Expiring Grant (`expiryBlocks > 0`, `floorBps = 0`, `matchBps = 0`), `2` = Demurrage (`expiryBlocks > 0`, `floorBps` in `0..9999`, commons address required), `3` = Co-Funded Merchant (`matchBps` in `1..9000`, `merchantOnly = true`; top up sponsor pool after creation via `TopUpMatchPool`).\n\n")
	out.WriteString("<gno-form exec=\"CreateSeries\">\n")
	out.WriteString("<gno-input name=\"symbol\" placeholder=\"3-16 lowercase letters/digits (e.g. mead)\" required=\"true\" />\n")
	out.WriteString("<gno-input name=\"title\" placeholder=\"Display title (e.g. Tavern Mead Stipend)\" required=\"true\" />\n")
	out.WriteString("<gno-select name=\"mode\" value=\"1\" selected=\"true\" />\n")
	out.WriteString("<gno-select name=\"mode\" value=\"2\" />\n")
	out.WriteString("<gno-select name=\"mode\" value=\"3\" />\n")
	out.WriteString("<gno-input name=\"backingPerUnit\" type=\"number\" placeholder=\"ugnot per unit (e.g. 1000)\" value=\"1000\" required=\"true\" />\n")
	out.WriteString("<gno-input name=\"expiryBlocks\" type=\"number\" placeholder=\"blocks until expiry (e.g. 50000; 0 for cofunded)\" value=\"50000\" />\n")
	out.WriteString("<gno-input name=\"floorBps\" type=\"number\" placeholder=\"demurrage floor bps (e.g. 6000 for mode 2, else 0)\" value=\"0\" />\n")
	out.WriteString("<gno-input name=\"matchBps\" type=\"number\" placeholder=\"sponsor match bps (e.g. 5000 for mode 3, else 0)\" value=\"0\" />\n")
	out.WriteString("<gno-input name=\"maxSupply\" type=\"number\" placeholder=\"max supply (e.g. 100000)\" value=\"100000\" required=\"true\" />\n")
	out.WriteString("<gno-input name=\"merchantOnly\" placeholder=\"true or false\" value=\"false\" />\n")
	out.WriteString("<gno-input name=\"commonsAddr\" placeholder=\"commons g1... address (blank = issuer; required for mode 2)\" value=\"\" />\n")
	out.WriteString("</gno-form>\n")

	res.Write(out.String())
}

func renderSeriesDetail(res *mux.ResponseWriter, req *mux.Request) {
	sym := req.GetVar("symbol")
	if !seriesBySymbol.Has(sym) {
		res.Write(ufmt.Sprintf("# Series Not Found\n\nNo series registered for `%s`.\n\n<gno-button href=\"%s\" label=\"Back to MintMark\" variant=\"outline\" />\n", sanitize.InlineText(sym), routeURL("")))
		return
	}

	s := getSeries(sym)
	ro := banker.NewReadonlyBanker()
	pkgPath := realmPkgPath
	denom := chain.CoinDenom(pkgPath, sym)
	now := runtime.ChainHeight()
	vault := ro.GetCoin(s.SubAddr, nativeDenom)
	supply := ro.TotalCoin(denom)
	liability, _ := banknote.RequiredBacking(s.Spec, supply, now)
	required := liability + s.MatchPool

	sampleUnits := minInt64(100, s.Spec.MaxSupply)
	qSample, _ := banknote.Quote(s.Spec, sampleUnits, now)

	var out strings.Builder
	out.WriteString(ufmt.Sprintf("# %s (`%s`)\n\n", sanitize.InlineText(s.Spec.Title), sym))
	out.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="All Series" variant="outline" /> <gno-button href="%s" label="Tavern Kiosk" variant="tip" />`, routeURL(""), kioskBaseURL()))
	out.WriteString("\n\n")

	out.WriteString(banknote.RenderNoteSVG(s.Spec, denom, vault, supply, now))
	out.WriteString("\n\n")

	out.WriteString("## Consensus Proof of Reserves\n\n")
	out.WriteString(banknote.RenderSolvencyBarSVG(sym, vault, liability, 0, s.MatchPool))
	out.WriteString("\n\n")

	solvency := "SOLVENT (100%+)"
	if s.Reclaimed {
		solvency = "RECLAIMED (EXPIRED SETTLED)"
	} else if vault < required {
		solvency = "UNDERCOLLATERALIZED"
	} else if vault > required {
		solvency = ufmt.Sprintf("OVERCOLLATERALIZED (+%s ugnot)", banknote.FormatInt(vault-required))
	}

	out.WriteString("| Audit Field | Consensus Value |\n")
	out.WriteString("| --- | --- |\n")
	out.WriteString(ufmt.Sprintf("| Native Coin Denom | `%s` |\n", denom))
	out.WriteString(ufmt.Sprintf("| Isolated Sub-Realm Vault (`cur.Sub`) | `%s` |\n", s.SubAddr.String()))
	out.WriteString(ufmt.Sprintf("| Actual Bank Vault (`ro.GetCoin`) | **%s ugnot** |\n", banknote.FormatInt(vault)))
	out.WriteString(ufmt.Sprintf("| Circulating Supply (`ro.TotalCoin`) | **%s %s** (cap %s) |\n", banknote.FormatInt(supply), sym, banknote.FormatInt(s.Spec.MaxSupply)))
	out.WriteString(ufmt.Sprintf("| Owed to Holders Now | %s ugnot (face %s/unit at the current rate, rounded up) |\n", banknote.FormatInt(liability), banknote.FormatInt(s.Spec.BackingPerUnit)))
	if s.Spec.Mode == banknote.ModeCoFunded {
		out.WriteString(ufmt.Sprintf("| Sponsor Match Pool | %s ugnot (%s match) |\n", banknote.FormatInt(s.MatchPool), banknote.FormatBps(s.Spec.MatchBps)))
	}
	out.WriteString(ufmt.Sprintf("| Reserve Status | **%s** |\n", solvency))
	out.WriteString(ufmt.Sprintf("| Current Rate (block `#%s`) | **%s** (%s notes pay %s now; %s of their face value has already gone to the commons) |\n",
		banknote.FormatInt(now),
		banknote.FormatBps(qSample.RateBps),
		banknote.FormatInt(sampleUnits),
		banknote.FormatInt(qSample.HolderPayout),
		banknote.FormatInt(qSample.CommonsShare),
	))
	out.WriteString(ufmt.Sprintf("| Commons Vault Paid | %s ugnot -> `%s` |\n", banknote.FormatInt(s.TotalCommonsPaid), s.CommonsAddr.String()))
	out.WriteString(ufmt.Sprintf("| Kiosk 1-Tx Settled | %s ugnot |\n", banknote.FormatInt(s.TotalKioskSettled)))
	out.WriteString(ufmt.Sprintf("| Settlement Rule | %s |\n", settlementRuleText(s.Spec.MerchantOnly)))
	out.WriteString(ufmt.Sprintf("| Issuer | `%s` |\n\n", s.Issuer.String()))

	if s.Spec.Mode == banknote.ModeDemurrage {
		out.WriteString("## Demurrage Curve\n\n")
		out.WriteString("A note loses value block by block until the floor, then keeps the floor forever. Whoever holds a note during a stretch of blocks carries that stretch's loss: new notes are sold at today's value, and the vault's surplus over what holders are owed goes to the commons every time someone mints, redeems or calls `SweepCommons`.\n\n")
		out.WriteString(banknote.RenderDecayCurveSVG(s.Spec, now))
		out.WriteString("\n\n")
		out.WriteString(ufmt.Sprintf(
			`Simulate future block heights (zero gas): <gno-button href="%s" label="+500 blocks" variant="outline" /> <gno-button href="%s" label="+2,500 blocks" variant="outline" /> <gno-button href="%s" label="+10,000 blocks" variant="outline" />`,
			routeURL(ufmt.Sprintf("sim/%s/%d/500", sym, sampleUnits)),
			routeURL(ufmt.Sprintf("sim/%s/%d/2500", sym, sampleUnits)),
			routeURL(ufmt.Sprintf("sim/%s/%d/10000", sym, sampleUnits)),
		))
		out.WriteString("\n\n")
	}

	out.WriteString("## Interactive Actions\n\n")
	isExpired := s.Spec.IsClosed(now)
	presets := clampPresetUnits(s.Spec.MaxSupply, 1, 10, 100)
	cliUnits := minInt64(10, s.Spec.MaxSupply)

	if s.Reclaimed {
		out.WriteString(ufmt.Sprintf("This series has expired and been reclaimed (`%s ugnot` returned to issuer; `%s ugnot` total paid to Commons Vault).\n\n",
			banknote.FormatInt(s.ReclaimedUgnot),
			banknote.FormatInt(s.TotalCommonsPaid),
		))
	} else if isExpired {
		reclaimHref := txlink.NewLink("ReclaimExpired").AddArgs("symbol", sym).URL()
		out.WriteString("This series has reached `ExpiryHeight`. Minting and redemptions are closed; the issuer can take back the unspent backing now. That is the point of an expiring stipend: unused money returns to whoever granted it.\n\n")
		out.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Reclaim Expired Vault" variant="warning" />`, reclaimHref))
		out.WriteString("\n\n")
		out.WriteString("<gno-form exec=\"ReclaimExpired\">\n")
		out.WriteString(ufmt.Sprintf("<gno-input name=\"symbol\" value=\"%s\" readonly=\"true\" />\n", sym))
		out.WriteString("</gno-form>\n\n")
	} else if s.Spec.Mode == banknote.ModeCoFunded {
		var btns []string
		for _, u := range presets {
			userCost, _, _, err := banknote.CoFundSplit(s.Spec, u)
			if err != nil {
				continue
			}
			coHref := txlink.NewLink("CoFundMint").AddArgs("symbol", sym, "recipient", "").SetSend(ufmt.Sprintf("%dugnot", userCost)).URL()
			btns = append(btns, ufmt.Sprintf(`<gno-button href="%s" label="Co-Fund %s %s (%s ugnot)" variant="success" />`, coHref, banknote.FormatInt(u), sym, banknote.FormatInt(userCost)))
		}
		btns = append(btns, ufmt.Sprintf(`<gno-button href="%s" label="Spend at Tavern Kiosk (1-Tx)" variant="tip" />`, kioskBaseURL()))
		out.WriteString("Choose a pre-filled `txlink` (`-send` included automatically) to co-fund notes with the sponsor match pool:\n\n")
		out.WriteString(strings.Join(btns, " ") + "\n\n")
	} else {
		var btns []string
		if !s.Spec.IsExpired(now) {
			for _, u := range presets {
				cost := mintCostNow(s, u, now)
				mintHref := txlink.NewLink("Mint").AddArgs("symbol", sym, "recipient", "", "units", strconv.FormatInt(u, 10)).SetSend(ufmt.Sprintf("%dugnot", cost)).URL()
				btns = append(btns, ufmt.Sprintf(`<gno-button href="%s" label="Mint %s %s (%s ugnot)" variant="success" />`, mintHref, banknote.FormatInt(u), sym, banknote.FormatInt(cost)))
			}
		}
		if !s.Spec.MerchantOnly {
			redeemUnits := minInt64(5, s.Spec.MaxSupply)
			redeemHref := txlink.NewLink("Redeem").AddArgs("symbol", sym).SetSend(ufmt.Sprintf("%d%s", redeemUnits, denom)).URL()
			btns = append(btns, ufmt.Sprintf(`<gno-button href="%s" label="Redeem %s %s" variant="warning" />`, redeemHref, banknote.FormatInt(redeemUnits), sym))
		}
		out.WriteString("Choose a pre-filled `txlink` (`-send` included automatically) to mint or redeem in 1 transaction:\n\n")
		out.WriteString(strings.Join(btns, " ") + "\n\n")
	}

	// Copy-pasteable gnokey CLI commands (always works even when browser wallets lack custom denom UI).
	out.WriteString("## CLI 1-Tx Commands (`gnokey`)\n\n")
	var cli strings.Builder
	if isExpired && !s.Reclaimed {
		cli.WriteString(ufmt.Sprintf("# Issuer: take back the unspent backing of expired series %s\n", sym))
		cli.WriteString(ufmt.Sprintf("gnokey maketx call -pkgpath %q -func ReclaimExpired -args %q -gas-fee 100000ugnot -gas-wanted 25000000 -broadcast -chainid %s -remote %s <issuer-key>\n", pkgPath, sym, runtime.ChainID(), RPCRemote()))
	} else if !s.Reclaimed {
		if s.Spec.Mode == banknote.ModeCoFunded {
			userCost, _, _, _ := banknote.CoFundSplit(s.Spec, cliUnits)
			cli.WriteString(ufmt.Sprintf("# Co-fund mint %d %s (pay %d ugnot, sponsor matches the rest)\n", cliUnits, sym, userCost))
			cli.WriteString(ufmt.Sprintf("gnokey maketx call -pkgpath %q -func CoFundMint -args %q -args \"\" -send %dugnot -gas-fee 100000ugnot -gas-wanted 25000000 -broadcast -chainid %s -remote %s <key>\n", pkgPath, sym, userCost, runtime.ChainID(), RPCRemote()))
		} else {
			if !s.Spec.IsExpired(now) {
				cli.WriteString(ufmt.Sprintf("# Mint %d %s at today's price (any overpayment is refunded in the same transaction)\n", cliUnits, sym))
				cli.WriteString(ufmt.Sprintf("gnokey maketx call -pkgpath %q -func Mint -args %q -args \"\" -args %d -send %dugnot -gas-fee 100000ugnot -gas-wanted 25000000 -broadcast -chainid %s -remote %s <key>\n\n", pkgPath, sym, cliUnits, mintCostNow(s, cliUnits, now), runtime.ChainID(), RPCRemote()))
			}
			if !s.Spec.MerchantOnly {
				redeemUnits := minInt64(5, s.Spec.MaxSupply)
				cli.WriteString(ufmt.Sprintf("# Direct 1-Tx redeem %d %s (no approve() needed)\n", redeemUnits, sym))
				cli.WriteString(ufmt.Sprintf("gnokey maketx call -pkgpath %q -func Redeem -args %q -send \"%d%s\" -gas-fee 100000ugnot -gas-wanted 25000000 -broadcast -chainid %s -remote %s <key>\n", pkgPath, sym, redeemUnits, denom, runtime.ChainID(), RPCRemote()))
			}
		}
	} else {
		cli.WriteString(ufmt.Sprintf("# Series %s has been reclaimed.\n", sym))
	}
	out.WriteString(md.LanguageCodeBlock("bash", strings.TrimSpace(cli.String())))
	out.WriteString("\n\n")

	// Allowlisted merchant realms + zero-send Issuer form for AddMerchant.
	out.WriteString("## Allowlisted Merchant Realms\n\n")
	if s.Merchants.Size() == 0 {
		out.WriteString("None registered yet.\n\n")
	} else {
		s.Merchants.Iterate("", "", func(k string, v any) bool {
			out.WriteString("- realm `" + sanitize.InlineText(k) + "` pays out to `" + v.(address).String() + "`\n")
			return false
		})
		out.WriteString("\n")
	}

	if !s.Reclaimed && !isExpired {
		out.WriteString("### Allowlist a Merchant Realm (Issuer Only)\n\n")
		out.WriteString("<gno-form exec=\"AddMerchant\">\n")
		out.WriteString(ufmt.Sprintf("<gno-input name=\"symbol\" value=\"%s\" readonly=\"true\" />\n", sym))
		out.WriteString("<gno-input name=\"merchantAddr\" placeholder=\"merchant realm g1... address\" required=\"true\" />\n")
		out.WriteString("<gno-input name=\"payoutAddr\" placeholder=\"where this merchant's sales are paid (g1...)\" required=\"true\" />\n")
		out.WriteString("</gno-form>\n")
	}

	res.Write(out.String())
}

// mintCostNow is the Mint price shown in links and commands. For demurrage
// series the price only falls as blocks pass, so a link rendered now never
// under-pays; Mint refunds the difference.
func mintCostNow(s *Series, units, now int64) int64 {
	cost, err := banknote.MintCost(s.Spec, units, now)
	if err != nil {
		return s.Spec.BackingPerUnit * units
	}
	return cost
}

func settlementRuleText(merchantOnly bool) string {
	if merchantOnly {
		return "Merchant-only: holders spend notes at an allowlisted shop realm; direct `Redeem` is blocked"
	}
	return "Open: holders can `Redeem` directly or spend at an allowlisted shop realm"
}

func renderSimulator(res *mux.ResponseWriter, req *mux.Request) {
	sym := req.GetVar("symbol")
	if !seriesBySymbol.Has(sym) {
		res.Write(ufmt.Sprintf("# Simulator: Series Not Found\n\nUnknown series `%s`.\n", sanitize.InlineText(sym)))
		return
	}
	s := getSeries(sym)
	units, err1 := strconv.ParseInt(req.GetVar("units"), 10, 64)
	delta, err2 := strconv.ParseInt(req.GetVar("delta"), 10, 64)
	if err1 != nil || units <= 0 {
		units = minInt64(100, s.Spec.MaxSupply)
	}
	if units > s.Spec.MaxSupply {
		units = s.Spec.MaxSupply
	}
	if err2 != nil || delta < 0 {
		delta = 0
	}

	ro := banker.NewReadonlyBanker()
	pkgPath := realmPkgPath
	denom := chain.CoinDenom(pkgPath, sym)
	now := runtime.ChainHeight()
	if delta > math.MaxInt64-now {
		delta = math.MaxInt64 - now
	}
	targetHeight := now + delta
	q, err := banknote.Quote(s.Spec, units, targetHeight)

	var out strings.Builder
	out.WriteString(ufmt.Sprintf("# Zero-Gas Simulator: %s (`+%s` blocks)\n\n", sanitize.InlineText(s.Spec.Title), banknote.FormatInt(delta)))
	out.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Back to %s" variant="outline" /> <gno-button href="%s" label="+1,000 blk" variant="outline" /> <gno-button href="%s" label="+5,000 blk" variant="outline" /> <gno-button href="%s" label="+25,000 blk" variant="outline" />`,
		routeURL("s/"+sym),
		sym,
		routeURL(ufmt.Sprintf("sim/%s/%d/1000", sym, units)),
		routeURL(ufmt.Sprintf("sim/%s/%d/5000", sym, units)),
		routeURL(ufmt.Sprintf("sim/%s/%d/25000", sym, units)),
	))
	out.WriteString("\n\n")

	vault := ro.GetCoin(s.SubAddr, nativeDenom)
	supply := ro.TotalCoin(denom)
	out.WriteString(banknote.RenderNoteSVG(s.Spec, denom, vault, supply, targetHeight))
	out.WriteString("\n\n")
	if s.Spec.Mode == banknote.ModeDemurrage {
		out.WriteString(banknote.RenderDecayCurveSVG(s.Spec, targetHeight))
		out.WriteString("\n\n")
	}

	if err != nil {
		out.WriteString("Simulation error: " + sanitize.InlineText(err.Error()) + "\n")
	} else {
		out.WriteString("| Metric | Simulated Value |\n")
		out.WriteString("| --- | --- |\n")
		out.WriteString(ufmt.Sprintf("| Current Block | `#%s` |\n", banknote.FormatInt(now)))
		out.WriteString(ufmt.Sprintf("| Simulated Block | `#%s` (`+%s`) |\n", banknote.FormatInt(targetHeight), banknote.FormatInt(delta)))
		out.WriteString(ufmt.Sprintf("| Units Redeemed | %s %s |\n", banknote.FormatInt(units), sym))
		out.WriteString(ufmt.Sprintf("| Gross Backing | %s ugnot |\n", banknote.FormatInt(q.GrossBacking)))
		out.WriteString(ufmt.Sprintf("| Effective Rate | **%s** |\n", banknote.FormatBps(q.RateBps)))
		out.WriteString(ufmt.Sprintf("| Holder Payout | **%s ugnot** |\n", banknote.FormatInt(q.HolderPayout)))
		out.WriteString(ufmt.Sprintf("| Already Decayed to Commons | **%s ugnot** |\n", banknote.FormatInt(q.CommonsShare)))
		out.WriteString(ufmt.Sprintf("| Holder + Commons == Face Value | `%t` |\n", q.Expired || (q.HolderPayout+q.CommonsShare == q.GrossBacking)))
	}

	res.Write(out.String())
}

func renderAPIState(res *mux.ResponseWriter, req *mux.Request) {
	ro := banker.NewReadonlyBanker()
	pkgPath := realmPkgPath
	now := runtime.ChainHeight()

	var totalVault, totalCommons, totalSettled int64
	var sb strings.Builder
	sb.WriteString(`{"chainId":"` + escapeJSON(runtime.ChainID()) + `"`)
	sb.WriteString(`,"height":` + strconv.FormatInt(now, 10))
	sb.WriteString(`,"pkgPath":"` + escapeJSON(pkgPath) + `"`)
	sb.WriteString(`,"baseUrl":"` + escapeJSON(baseURL) + `"`)
	sb.WriteString(`,"kioskBaseUrl":"` + escapeJSON(kioskBaseURL()) + `"`)
	sb.WriteString(`,"series":[`)

	for i, sym := range seriesOrder {
		if i > 0 {
			sb.WriteByte(',')
		}
		s := getSeries(sym)
		denom := chain.CoinDenom(pkgPath, sym)
		vault := ro.GetCoin(s.SubAddr, nativeDenom)
		supply := ro.TotalCoin(denom)
		liability, _ := banknote.RequiredBacking(s.Spec, supply, now)
		q1, _ := banknote.Quote(s.Spec, 1, now)

		totalVault += vault
		totalCommons += s.TotalCommonsPaid
		totalSettled += s.TotalKioskSettled

		sb.WriteString(`{"symbol":"` + escapeJSON(sym) + `"`)
		sb.WriteString(`,"title":"` + escapeJSON(s.Spec.Title) + `"`)
		sb.WriteString(`,"mode":` + strconv.Itoa(int(s.Spec.Mode)))
		sb.WriteString(`,"modeName":"` + escapeJSON(s.Spec.Mode.String()) + `"`)
		sb.WriteString(`,"modeLabel":"` + escapeJSON(s.Spec.Mode.Label()) + `"`)
		sb.WriteString(`,"denom":"` + escapeJSON(denom) + `"`)
		sb.WriteString(`,"issuer":"` + escapeJSON(s.Issuer.String()) + `"`)
		sb.WriteString(`,"subAddr":"` + escapeJSON(s.SubAddr.String()) + `"`)
		sb.WriteString(`,"commonsAddr":"` + escapeJSON(s.CommonsAddr.String()) + `"`)
		sb.WriteString(`,"backingPerUnit":` + strconv.FormatInt(s.Spec.BackingPerUnit, 10))
		sb.WriteString(`,"startHeight":` + strconv.FormatInt(s.Spec.StartHeight, 10))
		sb.WriteString(`,"expiryHeight":` + strconv.FormatInt(s.Spec.ExpiryHeight, 10))
		sb.WriteString(`,"floorBps":` + strconv.FormatInt(s.Spec.FloorBps, 10))
		sb.WriteString(`,"matchBps":` + strconv.FormatInt(s.Spec.MatchBps, 10))
		sb.WriteString(`,"merchantOnly":` + strconv.FormatBool(s.Spec.MerchantOnly))
		sb.WriteString(`,"maxSupply":` + strconv.FormatInt(s.Spec.MaxSupply, 10))
		sb.WriteString(`,"liveSupply":` + strconv.FormatInt(supply, 10))
		sb.WriteString(`,"vaultUgnot":` + strconv.FormatInt(vault, 10))
		sb.WriteString(`,"liabilityUgnot":` + strconv.FormatInt(liability, 10))
		sb.WriteString(`,"matchPoolUgnot":` + strconv.FormatInt(s.MatchPool, 10))
		sb.WriteString(`,"currentRateBps":` + strconv.FormatInt(q1.RateBps, 10))
		sb.WriteString(`,"expired":` + strconv.FormatBool(q1.Expired))
		sb.WriteString(`,"reclaimed":` + strconv.FormatBool(s.Reclaimed))
		sb.WriteString(`,"closed":` + strconv.FormatBool(s.Spec.IsClosed(now)))
		sb.WriteString(`,"totalMinted":` + strconv.FormatInt(s.TotalMinted, 10))
		sb.WriteString(`,"totalRedeemed":` + strconv.FormatInt(s.TotalRedeemed, 10))
		sb.WriteString(`,"totalKioskSettled":` + strconv.FormatInt(s.TotalKioskSettled, 10))
		sb.WriteString(`,"totalCommonsPaid":` + strconv.FormatInt(s.TotalCommonsPaid, 10))
		sb.WriteString(`,"solvent":` + strconv.FormatBool(s.Reclaimed || vault >= liability+s.MatchPool))
		sb.WriteString(`,"merchants":[`)
		mi := 0
		s.Merchants.Iterate("", "", func(k string, _ any) bool {
			if mi > 0 {
				sb.WriteByte(',')
			}
			sb.WriteString(`"` + escapeJSON(k) + `"`)
			mi++
			return false
		})
		sb.WriteString(`]}`)
	}

	sb.WriteString(`],"totals":{"vaultUgnot":` + strconv.FormatInt(totalVault, 10))
	sb.WriteString(`,"commonsPaidUgnot":` + strconv.FormatInt(totalCommons, 10))
	sb.WriteString(`,"kioskSettledUgnot":` + strconv.FormatInt(totalSettled, 10))
	sb.WriteString(`},"activities":[`)
	for i, ev := range recentActivity {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(`{"kind":"` + escapeJSON(ev.Kind) + `"`)
		sb.WriteString(`,"symbol":"` + escapeJSON(ev.Symbol) + `"`)
		sb.WriteString(`,"actor":"` + escapeJSON(ev.Actor.String()) + `"`)
		sb.WriteString(`,"units":` + strconv.FormatInt(ev.Units, 10))
		sb.WriteString(`,"ugnot":` + strconv.FormatInt(ev.Ugnot, 10))
		sb.WriteString(`,"height":` + strconv.FormatInt(ev.Height, 10) + `}`)
	}
	sb.WriteString(`]}`)

	res.Write(sb.String())
}

// RPCRemote returns the public RPC endpoint of the chain this realm runs on,
// for the copy-pasteable gnokey commands here and in the kiosk.
func RPCRemote() string {
	return rpcRemoteFor(runtime.ChainID())
}

func rpcRemoteFor(chainID string) string {
	if chainID == "gnoland-1" {
		return "https://rpc.gno.land:443"
	}
	return "https://rpc.onyx.testnets.gno.land:443"
}
