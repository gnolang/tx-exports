package continuum

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/aeddi/panictoerr/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-continuum001/laws"
	"gno.land/p/nym-continuum001/walras"
	"gno.land/p/nym-parallax001/guard"
)

const homeLink = "/r/nym-continuum001/continuum"

// Render serves a multi-route gnoweb interface with live Base64 SVG Walrasian Equilibrium Charts,
// plus a lightweight machine-readable `:agent` feed (< 1800 bytes) for gnomcp AI agents.
// Routes:
//   ""             -> Global dashboard + live Market #1 SVG Supply/Demand surface
//   "agent"        -> Compact (< 1800B) gnomcp state & command feed (no Base64 SVG)
//   "market/<id>"  -> Market detail, SVG curves, isolated sub-realm vaults, and batch history
//   "vault/<id>"   -> Individual vault telemetry & functional pricing law inspection
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path == "" {
		return renderHome()
	}
	if path == "agent" {
		return renderAgent()
	}
	if strings.HasPrefix(path, "market/") {
		idStr := strings.TrimPrefix(path, "market/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# Continuum\n\nInvalid market ID. Return to [Home](" + homeLink + ").\n"
		}
		return renderMarket(id)
	}
	if strings.HasPrefix(path, "vault/") {
		idStr := strings.TrimPrefix(path, "vault/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# Continuum\n\nInvalid vault ID. Return to [Home](" + homeLink + ").\n"
		}
		return renderVault(id)
	}
	return "# Continuum\n\nUnknown route. Return to [Home](" + homeLink + ").\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Continuum - Walrasian Functional Liquidity Engine\n\n")
	b.WriteString("Executable liquidity manifolds on GnoVM v1.8: live functional pricing laws, ")
	b.WriteString("MEV-proof uniform Walrasian batch clearing, `cur.Sub(\"v/<id>\")` isolated sub-realm vaults, ")
	b.WriteString("and lexical-closure `MsgRun` flash liquidity.\n\n")
	b.WriteString("[Agent / gnomcp Feed (:agent)](" + homeLink + ":agent) | [Arena & EMBR Faucet](/r/nym-continuum001/arena)\n\n")

	b.WriteString(ufmt.Sprintf("**Block Height:** `%d` | **Markets:** `%d` | **Protocol Fees:** `%d ugnot` | **Escrowed Intents:** `%d ugnot`\n\n",
		runtime.ChainHeight(), len(marketOrder), totalProtocolFees, totalIntentQuoteEscrow))

	if len(marketOrder) == 0 {
		b.WriteString("> No markets deployed yet. Call `CreateMarket` or bootstrap via `/r/nym-continuum001/arena`.\n")
		return b.String()
	}

	// Render live Walrasian Equilibrium SVG chart for the primary market.
	primary := markets[marketOrder[0]]
	b.WriteString(renderEquilibriumSVG(primary))
	b.WriteString("\n\n")

	b.WriteString("## Active Functional Markets\n\n")
	b.WriteString("| ID | Pair | Last p\\* | Preview p\\* | Vaults | Orders | Vol | Batches |\n")
	b.WriteString("|---:|------|---------:|------------:|-------:|-------:|----:|--------:|\n")
	for _, id := range marketOrder {
		m := markets[id]
		prevP, prevMatch, _ := PreviewEquilibrium(id)
		b.WriteString(ufmt.Sprintf("| [#%d](%s:market/%d) | **%s/ugnot** | `%s` | `%s` (%d) | %d | %d | %d | %d |\n",
			m.ID, homeLink, m.ID, m.Symbol, fmtPrice(m.LastPrice), fmtPrice(prevP), prevMatch,
			len(m.VaultIDs), len(m.PendingIntents), m.TotalVolumeBase, m.TotalBatches))
	}
	b.WriteString("\n")
	return b.String()
}

// renderAgent returns a compact (< 1800 bytes, zero Base64 SVG) machine-readable snapshot
// and ready-to-run gnomcp tool invocations.
func renderAgent() string {
	var b strings.Builder
	b.WriteString("# Continuum Agent Feed (gnomcp)\n")
	b.WriteString(ufmt.Sprintf("pkg: gno.land/r/nym-continuum001/continuum\nheight: %d | markets: %d | fees_ugnot: %d | escrow_ugnot: %d\n",
		runtime.ChainHeight(), len(marketOrder), totalProtocolFees, totalIntentQuoteEscrow))
	b.WriteString(ufmt.Sprintf("min_buy_quote: %d | min_sell_base: %d\n\n", MinIntentQuote, MinIntentBase))

	if len(marketOrder) == 0 {
		b.WriteString("markets: none (call BootstrapArena on gno.land/r/nym-continuum001/arena)\n\n")
	} else {
		b.WriteString("## Markets\n")
		for idx, id := range marketOrder {
			if idx >= 3 || b.Len() > 900 {
				break
			}
			m := markets[id]
			prevP, prevMatch, prevZ := PreviewEquilibrium(id)
			b.WriteString(ufmt.Sprintf("- mkt=%d sym=%s/ugnot last_p=%s(%d) preview_p=%s(%d) match=%d z=%d vaults=%d intents=%d batches=%d\n",
				m.ID, m.Symbol, fmtPrice(m.LastPrice), m.LastPrice, fmtPrice(prevP), prevP,
				prevMatch, prevZ, len(m.VaultIDs), len(m.PendingIntents), m.TotalBatches))
			for vIdx, vid := range m.VaultIDs {
				if vIdx >= 4 || b.Len() > 1150 {
					break
				}
				v := vaults[vid]
				if v == nil {
					continue
				}
				b.WriteString(ufmt.Sprintf("  - vault=%d law=%s sub=%s base=%d quote=%d active=%v\n",
					v.ID, v.Law.Kind(), v.SubAddr.String(), v.BaseBal, v.QuoteBal, v.Active))
			}
		}
		b.WriteString("\n")
	}

	b.WriteString("## gnomcp Read & Write\n")
	b.WriteString("- eval: gno_eval(pkg_path=\"gno.land/r/nym-continuum001/continuum\", expr=\"PreviewEquilibrium(1)\")\n")
	b.WriteString("- auth: gno_auth_status() -> required before any gno_call\n")
	b.WriteString("- buy:  gno_call(pkg_path=\"gno.land/r/nym-continuum001/continuum\", fnc=\"SubmitBuyIntent\", args=[\"1\",\"500\",\"2400000\"], send=\"1200ugnot\")\n")
	b.WriteString("- clr:  gno_call(pkg_path=\"gno.land/r/nym-continuum001/continuum\", fnc=\"ClearBatch\", args=[\"1\"])\n")
	return b.String()
}

func renderMarket(id uint64) string {
	m, ok := markets[id]
	if !ok {
		return "# Market Not Found\n\n[Back to Continuum](" + homeLink + ")\n"
	}
	prevP, prevMatch, prevZ := PreviewEquilibrium(id)

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Market #%d - %s / ugnot\n\n", m.ID, m.Symbol))
	b.WriteString("[<- Back to All Markets](" + homeLink + ") | [Agent Feed (:agent)](" + homeLink + ":agent)\n\n")
	b.WriteString(ufmt.Sprintf("**Last Clearing Price:** `%s` | **Live Preview Price:** `%s` (match `%d`, Z=`%d`) | **Fee:** `%d bps` | **Batches:** `%d`\n\n",
		fmtPrice(m.LastPrice), fmtPrice(prevP), prevMatch, prevZ, m.FeeBps, m.TotalBatches))

	b.WriteString(renderEquilibriumSVG(m))
	b.WriteString("\n\n## Isolated Sub-Realm Vaults (`cur.Sub`)\n\n")
	b.WriteString("| Vault | Manifold | Sub-Realm | Base | Quote | Fills | State |\n")
	b.WriteString("|------:|----------|-----------|-----:|------:|------:|-------|\n")
	for _, vid := range m.VaultIDs {
		v := vaults[vid]
		status := "Active"
		if !v.Active {
			status = "Paused"
		}
		b.WriteString(ufmt.Sprintf("| [#%d](%s:vault/%d) | `%s` | `%s` | %d | %d | %d | %s |\n",
			v.ID, homeLink, v.ID, v.Law.Kind(), v.SubAddr.String(), v.BaseBal, v.QuoteBal, v.FillsCount, status))
	}

	b.WriteString("\n## Pending CoW Trader Intents\n\n")
	if len(m.PendingIntents) == 0 {
		b.WriteString("_No pending intents in queue._\n\n")
	} else {
		b.WriteString("| Intent | Side | Base | Limit | Escrow |\n")
		b.WriteString("|-------:|------|-----:|------:|-------:|\n")
		for _, it := range m.PendingIntents {
			side := "SELL"
			escrow := ufmt.Sprintf("%d base", it.BaseEscrow)
			if it.IsBuy {
				side = "BUY"
				escrow = ufmt.Sprintf("%d ugnot", it.QuoteEscrow)
			}
			b.WriteString(ufmt.Sprintf("| #%d | %s | %d | `%s` | %s |\n",
				it.ID, side, it.AmountBase, fmtPrice(it.LimitPrice), escrow))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Recent Walrasian Batches\n\n")
	if len(m.History) == 0 {
		b.WriteString("_No batches cleared yet._\n")
	} else {
		b.WriteString("| Batch | Height | Uniform p\\* | Matched | Gross | Fee | Vaults | Orders |\n")
		b.WriteString("|------:|-------:|------------:|--------:|------:|----:|-------:|-------:|\n")
		for i := len(m.History) - 1; i >= 0; i-- {
			r := m.History[i]
			b.WriteString(ufmt.Sprintf("| #%d | %d | `%s` | %d | %d | %d | %d | %d |\n",
				r.BatchNum, r.BlockHeight, fmtPrice(r.ClearingPrice), r.MatchedBase, r.GrossQuote, r.ProtocolFee, r.ActiveVaults, r.ClearedOrders))
		}
	}
	return b.String()
}

func renderVault(id uint64) string {
	v, ok := vaults[id]
	if !ok {
		return "# Vault Not Found\n\n[Back to Continuum](" + homeLink + ")\n"
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Vault #%d (`%s`)\n\n", v.ID, v.Law.Kind()))
	b.WriteString(ufmt.Sprintf("[<- Back to Market #%d](%s:market/%d)\n\n", v.MarketID, homeLink, v.MarketID))
	b.WriteString(ufmt.Sprintf("- **Owner:** `%s`\n", v.Owner.String()))
	b.WriteString(ufmt.Sprintf("- **Isolated Sub-Realm Path:** `#%s`\n", v.Subpath))
	b.WriteString(ufmt.Sprintf("- **Dedicated Sub-Realm Address:** `%s`\n", v.SubAddr.String()))
	b.WriteString(ufmt.Sprintf("- **Pricing Manifold:** `%s`\n", v.Law.Describe()))
	b.WriteString(ufmt.Sprintf("- **Base Inventory:** `%d`\n", v.BaseBal))
	b.WriteString(ufmt.Sprintf("- **Quote Inventory:** `%d ugnot`\n", v.QuoteBal))
	b.WriteString(ufmt.Sprintf("- **Fills / Volume:** `%d` fills / `%d` base\n", v.FillsCount, v.VolumeBase))
	return b.String()
}

// renderEquilibriumSVG builds a live Base64 SVG chart via p/nt/svg/v0 plotting Aggregate Buy Demand D(p),
// Aggregate Sell Supply S(p), and the exact Walrasian Equilibrium crosshair p*.
func renderEquilibriumSVG(m *Market) string {
	const (
		w, h       = 680, 290
		padL, padR = 64, 24
		padT, padB = 42, 42
		samples    = 24
	)
	plotW := w - padL - padR
	plotH := h - padT - padB

	height := runtime.ChainHeight()
	participants := make([]walras.Participant, 0, len(m.VaultIDs)+len(m.PendingIntents))
	for _, vid := range m.VaultIDs {
		v := vaults[vid]
		if v == nil || !v.Active || (v.BaseBal == 0 && v.QuoteBal == 0) {
			continue
		}
		vault := v
		ctx := laws.MarketContext{
			BlockHeight:      height,
			LastPrice:        m.LastPrice,
			VaultBase:        vault.BaseBal,
			VaultQuote:       vault.QuoteBal,
			CumulativeFilled: vault.VolumeBase,
		}
		participants = append(participants, walras.Participant{
			ID:          "v",
			MaxBuy:      -1,
			MaxSell:     vault.BaseBal,
			QuoteBudget: vault.QuoteBal,
			Demand: func(p int64) int64 {
				var out int64
				if err := panictoerr.PanicToError(func() {
					out = vault.Law.Demand(p, ctx)
				}); err != nil {
					return 0
				}
				return out
			},
		})
	}
	for _, it := range m.PendingIntents {
		intent := it
		if intent.IsBuy {
			participants = append(participants, walras.Participant{
				ID:          "i",
				MaxBuy:      intent.AmountBase,
				QuoteBudget: intent.QuoteEscrow,
				Demand: func(p int64) int64 {
					if p <= intent.LimitPrice {
						return intent.AmountBase
					}
					return 0
				},
			})
		} else {
			participants = append(participants, walras.Participant{
				ID:      "i",
				MaxSell: intent.BaseEscrow,
				Demand: func(p int64) int64 {
					if p >= intent.LimitPrice {
						return -intent.AmountBase
					}
					return 0
				},
			})
		}
	}

	buys := make([]int64, samples+1)
	sells := make([]int64, samples+1)
	var maxQty int64 = 1
	pSpan := m.PriceMax - m.PriceMin
	if pSpan < 1 {
		pSpan = 1
	}
	for i := 0; i <= samples; i++ {
		p := m.PriceMin + (pSpan*int64(i))/int64(samples)
		tb, ts, _ := walras.EvaluateAggregate(participants, p)
		buys[i] = tb
		sells[i] = ts
		if tb > maxQty {
			maxQty = tb
		}
		if ts > maxQty {
			maxQty = ts
		}
	}

	pStar, matched, _ := PreviewEquilibrium(m.ID)
	if pStar < m.PriceMin || pStar > m.PriceMax {
		pStar = m.LastPrice
	}

	c := svg.NewCanvas(w, h).WithViewBox(0, 0, w, h)
	// Dark institutional terminal surface.
	bg := svg.NewRectangle(0, 0, w, h, "#0b0f14")
	bg.RX, bg.RY = 10, 10
	bg.Attr.Stroke = "#1e293b"
	bg.Attr.StrokeWidth = "1"
	c.Append(bg)

	// Header title & legend (XML-escaped via parallax/guard).
	title := svg.NewText(padL, 24, guard.EscapeXML(ufmt.Sprintf("WALRASIAN EQUILIBRIUM SURFACE · %s/ugnot · p* = %s", m.Symbol, fmtPrice(pStar))), "#e2e8f0")
	title.Attr.Style = "font-family:monospace;font-size:12px;font-weight:bold"
	c.Append(title)

	// Horizontal grid lines.
	for g := 0; g <= 4; g++ {
		y := padT + (plotH*g)/4
		gridLine := svg.NewPath(ufmt.Sprintf("M %d %d L %d %d", padL, y, padL+plotW, y), "none")
		gridLine.Attr.Stroke = "#1e293b"
		gridLine.Attr.StrokeWidth = "1"
		c.Append(gridLine)
	}

	// Build Buy Demand (green) and Sell Supply (coral-red) polylines.
	var buyPts, sellPts strings.Builder
	for i := 0; i <= samples; i++ {
		x := padL + (plotW*i)/samples
		yB := padT + plotH - int((buys[i]*int64(plotH))/maxQty)
		yS := padT + plotH - int((sells[i]*int64(plotH))/maxQty)
		if i > 0 {
			buyPts.WriteString(" ")
			sellPts.WriteString(" ")
		}
		buyPts.WriteString(ufmt.Sprintf("%d,%d", x, yB))
		sellPts.WriteString(ufmt.Sprintf("%d,%d", x, yS))
	}

	buyLine := svg.NewPolyline(buyPts.String(), "none")
	buyLine.Attr.Stroke = "#10b981"
	buyLine.Attr.StrokeWidth = "2.5"
	c.Append(buyLine)

	sellLine := svg.NewPolyline(sellPts.String(), "none")
	sellLine.Attr.Stroke = "#f43f5e"
	sellLine.Attr.StrokeWidth = "2.5"
	c.Append(sellLine)

	// Equilibrium p* vertical crosshair + intersection dot.
	xStar := padL + int(((pStar-m.PriceMin)*int64(plotW))/pSpan)
	yStar := padT + plotH - int((matched*int64(plotH))/maxQty)
	crosshair := svg.NewPath(ufmt.Sprintf("M %d %d L %d %d", xStar, padT, xStar, padT+plotH), "none")
	crosshair.Attr.Stroke = "#38bdf8"
	crosshair.Attr.StrokeWidth = "1.5"
	crosshair.Attr.Style = "stroke-dasharray:4 4"
	c.Append(crosshair)

	dot := svg.NewCircle(xStar, yStar, 5, "#38bdf8")
	dot.Attr.Stroke = "#0b0f14"
	dot.Attr.StrokeWidth = "2"
	c.Append(dot)

	// Footer axes & legend labels.
	lblMin := svg.NewText(padL, h-14, "pMin "+fmtPrice(m.PriceMin), "#94a3b8")
	lblMin.Attr.Style = "font-family:monospace;font-size:10px"
	lblMax := svg.NewText(padL+plotW-95, h-14, "pMax "+fmtPrice(m.PriceMax), "#94a3b8")
	lblMax.Attr.Style = "font-family:monospace;font-size:10px"
	lblLeg := svg.NewText(padL+180, h-14, "GREEN=Buy Demand  RED=Sell Supply  CYAN=Equilibrium p*", "#94a3b8")
	lblLeg.Attr.Style = "font-family:monospace;font-size:10px"
	c.Append(lblMin, lblMax, lblLeg)

	return c.Render("Walrasian Supply-Demand Equilibrium Chart")
}

func fmtPrice(p int64) string {
	whole := p / walras.PriceScale
	frac := p % walras.PriceScale
	if frac < 0 {
		frac = -frac
	}
	// Format 4 decimal places cleanly.
	f4 := frac / 100
	s := strconv.FormatInt(f4, 10)
	for len(s) < 4 {
		s = "0" + s
	}
	return ufmt.Sprintf("%d.%s", whole, s)
}
