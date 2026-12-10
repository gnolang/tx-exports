package lastcall

import (
	"chain/runtime"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

var router = newRouter()

func newRouter() *mux.Router {
	r := mux.NewRouter()
	r.HandleFunc("", page(renderPit))
	r.HandleFunc("series/{id}", page(renderSeries))
	r.HandleFunc("trader/{addr}", page(renderTrader))
	r.HandleFunc("house", page(renderHouse))
	r.HandleFunc("leaderboard", page(renderLeaderboard))
	r.HandleFunc("verify", page(renderVerify))
	r.HandleFunc("verify/{tick}", page(renderVerifyTick))
	r.HandleFunc("learn", page(renderLearn))
	r.HandleFunc("about", page(renderAbout))
	r.SetNotFoundHandler(func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write(header() + "## Nothing on tap here\n\n[Back to the Pit](" + link("") + ")\n" + footer())
	})
	return r
}

// Render serves every page of the pit in gnoweb.
func Render(path string) string {
	return router.Render(path)
}

// page wraps a handler with the navigation header and the footer.
func page(body func(*mux.Request) string) mux.HandlerFunc {
	return func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write(header() + body(req) + footer())
	}
}

func header() string {
	nav := []string{
		"**[🍺 Last Call](" + link("") + ")**",
		"[Portfolio](" + link("trader/<your-address>") + ")",
		"[Be the house](" + link("house") + ")",
		"[Leaderboard](" + link("leaderboard") + ")",
		"[Learn](" + link("learn") + ")",
		"[Verify](" + link("verify") + ")",
		"[About](" + link("about") + ")",
	}
	return strings.Join(nav, " · ") + "\n\n" + statusLine() + "\n\n"
}

func footer() string {
	return "\n\n---\n\n<gno-columns>\n*Testnet only · prices are simulated · [verify everything](" + link("verify") + ")*\n<gno-columns-sep />\n*[How it works](" + link("about") + ") · [Options 101](" + link("learn") + ")*\n</gno-columns>\n"
}

func runtimeHeight() int64 {
	return runtime.ChainHeight()
}

// statusLine says whether the bar is open, at last call, halted or closed.
func statusLine() string {
	h := runtime.ChainHeight()
	switch {
	case abandoned:
		return "> [!CAUTION]\n> 🛑 **Closed for good.** The keeper went missing and the market was abandoned: claim your refunds from your portfolio."
	case isHalted():
		return "> [!WARNING]\n> ⚠️ **Halted.** The bell has not rung for " + itoa(haltAfterTicksMissed) + " ticks. Anyone can now call [Abandon](" + txlink.Call("Abandon") + ") to refund every open position."
	case h >= nextTickHeight():
		return "🔔 **Bell rung** · trading resumes as soon as the barkeep reveals tick " + itoa(currentTick+1) + " · ALE " + fmtALE(priceMicro)
	default:
		left := nextTickHeight() - h
		return "🟢 **Bar open** · last call for tick " + itoa(currentTick+1) + " in " + approxTime(left) + " · ALE " + fmtALE(priceMicro)
	}
}

// link builds a gnoweb link to a page of this realm.
func link(path string) string {
	if path == "" {
		return webPath
	}
	return webPath + ":" + path
}

func seriesLink(s *Series) string {
	return link("series/" + s.ID)
}

// buyLink is a one-click Buy with the exact cost attached. Quotes only change
// at ticks, so the amount stays exact until the bell.
func buyLink(s *Series, qty int64) string {
	ask, _ := quote(s)
	cost := itoa(ask * qty)
	return txlink.Call("Buy", "seriesID", s.ID, "qty", itoa(qty), "maxCost", cost, ".send", cost+"ugnot")
}

func sellLink(s *Series, qty int64) string {
	_, bid := quote(s)
	return txlink.Call("Sell", "seriesID", s.ID, "qty", itoa(qty), "minProceeds", itoa(bid*qty))
}

// label is the plain-English name of a series.
func label(s *Series) string {
	if s.IsFly {
		return ufmt.Sprintf("ALE near %d", s.K)
	}
	if s.IsCall {
		return ufmt.Sprintf("ALE above %d", s.K)
	}
	return ufmt.Sprintf("ALE below %d", s.K)
}

// explain says exactly what a contract pays.
func explain(s *Series) string {
	if s.IsFly {
		w := s.L - s.K
		return ufmt.Sprintf("Pays %s GNOT for every point ALE ends closer than %d to %d at tick %d: the full %s GNOT at exactly %d, nothing below %d or above %d.",
			fmtGNOT(pointValue), w, s.K, s.Expiry, fmtGNOT(s.MaxPayout()), s.K, s.K-w, s.L)
	}
	if s.IsCall {
		return ufmt.Sprintf("Pays %s GNOT for every point ALE ends above %d at tick %d, up to %s GNOT (reached at %d).",
			fmtGNOT(pointValue), s.K, s.Expiry, fmtGNOT(s.MaxPayout()), s.L)
	}
	return ufmt.Sprintf("Pays %s GNOT for every point ALE ends below %d at tick %d, up to %s GNOT (reached at %d).",
		fmtGNOT(pointValue), s.K, s.Expiry, fmtGNOT(s.MaxPayout()), s.L)
}

func expiryText(expiry int64) string {
	if expiry <= currentTick {
		return "expired at tick " + itoa(expiry)
	}
	return "tick " + itoa(expiry) + ", " + expiryETA(expiry)
}

func approxTime(blocks int64) string {
	secs := int64(float64(blocks) * blockSeconds)
	switch {
	case secs < 90:
		return "~" + itoa(secs) + " s"
	case secs < 5400:
		return "~" + itoa((secs+30)/60) + " min"
	default:
		return "~" + itoa(secs/3600) + " h " + itoa((secs%3600)/60) + " min"
	}
}

// fmtGNOT shows ugnot as GNOT with 4 decimals.
func fmtGNOT(u int64) string {
	sign := ""
	if u < 0 {
		sign, u = "-", -u
	}
	return ufmt.Sprintf("%s%d.%s", sign, u/1_000_000, padN((u%1_000_000)/100, 4))
}

// fmtSignedGNOT adds an explicit + for gains.
func fmtSignedGNOT(u int64) string {
	if u > 0 {
		return "+" + fmtGNOT(u)
	}
	return fmtGNOT(u)
}

// fmtALE shows micro-ALE with 2 decimals.
func fmtALE(micro int64) string {
	c := (micro + 5_000) / 10_000
	return ufmt.Sprintf("%d.%s", c/100, padN(c%100, 2))
}

func fmtPct(num, den int64) string {
	if den == 0 {
		return "–"
	}
	bp := num * 10_000 / den
	sign := "+"
	if bp < 0 {
		sign, bp = "-", -bp
	}
	return ufmt.Sprintf("%s%d.%s%%", sign, bp/100, padN(bp%100, 2))
}

// isAddress accepts only well-formed g1 bech32 addresses, so nothing the
// visitor types is echoed into markdown unchecked.
func isAddress(s string) bool {
	if len(s) != 40 || !strings.HasPrefix(s, "g1") {
		return false
	}
	for _, c := range s[2:] {
		if !strings.ContainsRune("qpzry9x8gf2tvdw0s3jn54khce6mua7l", c) {
			return false
		}
	}
	return true
}

func shortAddr(a address) string {
	s := a.String()
	if a == botAddr {
		return "🤖 Barnaby (demo bot)"
	}
	if len(s) < 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
