package streampay

import (
	"strconv"
	"strings"
	"time"

	sp "gno.land/p/g1n7vcwx7wgyydxtwwzwey78naquv4gj7cswqdh9/streampay"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

var router *mux.Router

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("stream/{id}", renderStreamDetail)
	router.HandleFunc("addr/{address}", renderAccount)
	router.HandleFunc("api/state", renderAPIState)
}

// Render serves StreamPay's multi-view gnoweb dashboard and JSON state endpoint.
func Render(path string) string {
	return router.Render(path)
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func fmtUTC(ts int64) string {
	return time.Unix(ts, 0).UTC().Format("2006-01-02 15:04:05 UTC")
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	filter := strings.ToUpper(strings.TrimSpace(req.Query.Get("status")))
	now := nowUnix()

	var activeCount, completedCount, canceledCount int
	var list []*Stream
	streams.ReverseIterate("", "", func(_ string, v any) bool {
		s := v.(*Stream)
		switch s.Status {
		case StatusStreaming:
			activeCount++
		case StatusCompleted:
			completedCount++
		case StatusCanceled:
			canceledCount++
		}
		if filter == "" || string(s.Status) == filter || s.DisplayPhase(now) == filter {
			list = append(list, s)
		}
		return false
	})

	var b strings.Builder
	b.WriteString(sp.RenderBannerSVG(activeCount, completedCount, canceledCount, totalLocked, totalStreamed))
	b.WriteString("\n\n")
	b.WriteString("# StreamPay — Continuous Payroll, Cliff Vesting & Split Streaming\n\n")
	b.WriteString("Trustless per-second `ugnot` streaming protocol built with pure/realm separation, overflow-safe integer math, atomic multi-recipient splits, top-ups, and exact balance conservation.\n\n")
	b.WriteString("**Views:** [All Streams](?) | [Streaming](?status=streaming) | [Cliff Locked](?status=cliff_locked) | [Completed](?status=completed) | [Canceled](?status=canceled) | [JSON State](:api/state)\n\n")

	if len(list) == 0 {
		b.WriteString("> No streams match this filter yet. Launch the first stream via `CreateStream` or `CreateSplitStreams`.\n\n")
	} else {
		b.WriteString("## Live Stream Ledger\n\n")
		b.WriteString("| ID | Title | Phase | Total | Vested | Claimable | Recipient |\n")
		b.WriteString("| :--- | :--- | :---: | ---: | ---: | ---: | :--- |\n")
		for _, s := range list {
			vested := s.VestedAt(now)
			claimable := s.ClaimableAt(now)
			b.WriteString(ufmt.Sprintf(
				"| `%s` | [%s](:stream/%s) | **%s** | %s | %s (%d%%) | %s | [%s](:addr/%s) |\n",
				s.ID,
				sanitize.TableCell(s.Title),
				s.ID,
				s.DisplayPhase(now),
				sp.FormatGNOT(s.TotalAmount),
				sp.FormatGNOT(vested),
				sp.ProgressPercent(vested, s.TotalAmount),
				sp.FormatGNOT(claimable),
				shortAddr(s.Recipient),
				s.Recipient.String(),
			))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Quick CLI Examples (`onyx-1`)\n\n")
	b.WriteString("```bash\n")
	b.WriteString("# Create a 1-hour continuous stream of 1 GNOT with a 10-minute cliff\n")
	b.WriteString("gnokey maketx call <key> \\\n")
	b.WriteString("  -pkgpath \"gno.land/r/g1n7vcwx7wgyydxtwwzwey78naquv4gj7cswqdh9/streampay\" \\\n")
	b.WriteString("  -func \"CreateStream\" \\\n")
	b.WriteString("  -args \"<recipient_g1_addr>\" -args \"Core Contributor Payroll\" \\\n")
	b.WriteString("  -args \"0\" -args \"600\" -args \"3600\" -args \"true\" \\\n")
	b.WriteString("  -send \"1000000ugnot\" -gas-fee \"1000000ugnot\" -gas-wanted \"5000000\" \\\n")
	b.WriteString("  -chainid \"onyx-1\" -remote \"https://rpc.onyx.testnets.gno.land:443\"\n")
	b.WriteString("```\n")
	res.Write(b.String())
}

func renderStreamDetail(res *mux.ResponseWriter, req *mux.Request) {
	rawID := req.GetVar("id")
	id, err := seqid.FromString(rawID)
	if err != nil {
		res.Write("# 404 — Invalid Stream ID\n\n[← Back to StreamPay](:)\n")
		return
	}
	raw := streams.Get(id.String())
	if raw == nil {
		res.Write("# 404 — Stream Not Found\n\n[← Back to StreamPay](:)\n")
		return
	}
	s := raw.(*Stream)
	now := nowUnix()
	vested := s.VestedAt(now)
	claimable := s.ClaimableAt(now)
	phase := s.DisplayPhase(now)

	var b strings.Builder
	b.WriteString("[← Back to Stream Ledger](:) | [JSON State](:api/state)\n\n")
	b.WriteString(ufmt.Sprintf("# Stream `%s`: %s\n\n", s.ID, sanitize.InlineText(s.Title)))
	b.WriteString(sp.RenderStreamTimelineSVG(vested, s.Withdrawn, s.TotalAmount, s.StartTime, s.CliffTime, s.EndTime, phase))
	b.WriteString("\n\n")
	b.WriteString(ufmt.Sprintf("- **Phase:** `%s` | **Cancelable:** `%v` | **Top-Ups:** `%d`\n", phase, s.Cancelable, s.TopUpCount))
	b.WriteString(ufmt.Sprintf("- **Sender:** [%s](:addr/%s)\n", s.Sender.String(), s.Sender.String()))
	b.WriteString(ufmt.Sprintf("- **Recipient:** [%s](:addr/%s)\n", s.Recipient.String(), s.Recipient.String()))
	b.WriteString(ufmt.Sprintf("- **Total Escrowed:** `%s` (`%dugnot`)\n", sp.FormatGNOT(s.TotalAmount), s.TotalAmount))
	b.WriteString(ufmt.Sprintf("- **Vested Now:** `%s` | **Withdrawn:** `%s` | **Claimable Now:** `%s`\n",
		sp.FormatGNOT(vested), sp.FormatGNOT(s.Withdrawn), sp.FormatGNOT(claimable)))
	if s.Refunded > 0 {
		b.WriteString(ufmt.Sprintf("- **Refunded on Cancel:** `%s`\n", sp.FormatGNOT(s.Refunded)))
	}
	b.WriteString(ufmt.Sprintf("- **Schedule:** Start `%s` → Cliff `%s` → End `%s`\n",
		fmtUTC(s.StartTime), fmtUTC(s.CliffTime), fmtUTC(s.EndTime)))
	if s.SplitGroupID != "" {
		b.WriteString(ufmt.Sprintf("- **Split Group ID:** `%s`\n", s.SplitGroupID))
	}
	res.Write(b.String())
}

func renderAccount(res *mux.ResponseWriter, req *mux.Request) {
	addrStr := strings.TrimSpace(req.GetVar("address"))
	addr := address(addrStr)
	if !addr.IsValid() {
		res.Write("# Invalid Address\n\n[← Back to StreamPay](:)\n")
		return
	}
	now := nowUnix()

	var b strings.Builder
	b.WriteString("[← Back to Stream Ledger](:)\n\n")
	b.WriteString(ufmt.Sprintf("# Account `%s`\n\n", addr.String()))

	if raw := accounts.Get(addr.String()); raw != nil {
		st := raw.(*AccountStats)
		b.WriteString(ufmt.Sprintf("- **Streams Created:** `%d` | **Streams Received:** `%d` | **Canceled:** `%d`\n",
			st.StreamsCreated, st.StreamsReceived, st.StreamsCanceled))
		b.WriteString(ufmt.Sprintf("- **Total Funded:** `%s` | **Total Withdrawn:** `%s`\n\n",
			sp.FormatGNOT(st.TotalFunded), sp.FormatGNOT(st.TotalWithdrawn)))
	} else {
		b.WriteString("> No activity recorded for this address yet.\n\n")
	}

	b.WriteString("## Associated Streams\n\n")
	b.WriteString("| ID | Role | Title | Phase | Total | Claimable |\n")
	b.WriteString("| :--- | :---: | :--- | :---: | ---: | ---: |\n")
	streams.ReverseIterate("", "", func(_ string, v any) bool {
		s := v.(*Stream)
		role := ""
		if s.Sender == addr {
			role = "SENDER"
		} else if s.Recipient == addr {
			role = "RECIPIENT"
		}
		if role != "" {
			b.WriteString(ufmt.Sprintf("| `%s` | %s | [%s](:stream/%s) | **%s** | %s | %s |\n",
				s.ID, role, sanitize.TableCell(s.Title), s.ID, s.DisplayPhase(now),
				sp.FormatGNOT(s.TotalAmount), sp.FormatGNOT(s.ClaimableAt(now))))
		}
		return false
	})
	res.Write(b.String())
}

func jsonEscape(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	s = strings.ReplaceAll(s, "\"", "\\\"")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return s
}

// renderAPIState emits deterministic JSON for off-chain web dashboards querying vm/qrender.
func renderAPIState(res *mux.ResponseWriter, _ *mux.Request) {
	now := nowUnix()
	var b strings.Builder
	b.WriteString("{")
	b.WriteString(`"nowUnix":` + strconv.FormatInt(now, 10) + ",")
	b.WriteString(`"streamCount":` + strconv.Itoa(totalCount) + ",")
	b.WriteString(`"totalLocked":` + strconv.FormatInt(totalLocked, 10) + ",")
	b.WriteString(`"totalStreamed":` + strconv.FormatInt(totalStreamed, 10) + ",")
	b.WriteString(`"totalFunded":` + strconv.FormatInt(totalFunded, 10) + ",")
	b.WriteString(`"streams":[`)

	first := true
	streams.ReverseIterate("", "", func(_ string, v any) bool {
		s := v.(*Stream)
		if !first {
			b.WriteString(",")
		}
		first = false
		vested := s.VestedAt(now)
		claimable := s.ClaimableAt(now)
		b.WriteString(ufmt.Sprintf(
			`{"id":"%s","title":"%s","sender":"%s","recipient":"%s","total":%d,"withdrawn":%d,"refunded":%d,"vested":%d,"claimable":%d,"start":%d,"cliff":%d,"end":%d,"cancelable":%v,"status":"%s","phase":"%s","topUpCount":%d,"splitGroupId":"%s"}`,
			s.ID, jsonEscape(s.Title), s.Sender.String(), s.Recipient.String(),
			s.TotalAmount, s.Withdrawn, s.Refunded, vested, claimable,
			s.StartTime, s.CliffTime, s.EndTime, s.Cancelable,
			string(s.Status), s.DisplayPhase(now), s.TopUpCount, s.SplitGroupID,
		))
		return false
	})
	b.WriteString("]}")
	res.Write(b.String())
}
