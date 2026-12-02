package hypercycle

import (
	"chain"
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g1n558f577t9x2ylx4zwffwwr4zrluqqygck5dez/hypercycle/flow/v2"
	"gno.land/p/g1n558f577t9x2ylx4zwffwwr4zrluqqygck5dez/parallax/guard/v2"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
)

const MaxActiveObligations = 64

var (
	ErrInvalidObligation = errors.New("hypercycle: invalid obligation parameters")
	ErrQueueFull         = errors.New("hypercycle: active obligation cap reached")
)

func sanitizeCell(s string) string {
	return strings.NewReplacer("|", "/", "\n", " ", "\r", " ").Replace(s)
}

func escapeXML(s string) string {
	return strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&#39;").Replace(s)
}

type Obligation struct {
	ID       uint64
	Debtor   string
	Creditor string
	Amount   int64
	Memo     string
}

type ClearingEpoch struct {
	EpochNum       uint64
	BlockHeight    int64
	GrossBefore    int64
	TotalCleared   int64
	ResidualAfter  int64
	CompressionBps int64
	CyclesCount    int
}

var (
	nextEdgeID  seqid.ID
	nextEpochID seqid.ID

	obligations     []Obligation
	epochs          []ClearingEpoch
	lastCycles      []flow.Cycle
	cumulativeClear int64
)

// PostObligation registers a directed obligation (caller owes creditor `amount` ugnot-equivalent).
// Uses p/parallax/guard.VerifyLiveCaller for Gno v1.8 Class-2 caller verification.
func PostObligation(cur realm, creditor address, amount int64, memo string) uint64 {
	debtor, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}
	if !creditor.IsValid() || creditor == debtor || amount <= 0 {
		panic(ErrInvalidObligation)
	}
	if len(obligations) >= MaxActiveObligations {
		panic(ErrQueueFull)
	}
	id := uint64(nextEdgeID.Next())
	obligations = append(obligations, Obligation{
		ID:       id,
		Debtor:   debtor.String(),
		Creditor: creditor.String(),
		Amount:   amount,
		Memo:     memo,
	})
	chain.Emit("ObligationPosted",
		"id", strconv.FormatUint(id, 10),
		"from", debtor.String(),
		"to", creditor.String(),
		"amount", strconv.FormatInt(amount, 10),
	)
	return id
}

// SeedMultilateralGraph posts a 5-party intersecting obligation network (2 overlapping rings + DAG tail)
// for live zero-liquidity clearing demonstration on onyx-1.
func SeedMultilateralGraph(cur realm) int {
	if _, err := guard.VerifyLiveCaller(0, cur); err != nil {
		panic(err)
	}
	if len(obligations)+6 > MaxActiveObligations {
		panic(ErrQueueFull)
	}
	demo := []struct {
		from, to string
		amt      int64
		memo     string
	}{
		{"dao-alpha", "guild-beta", 12000, "Audit milestone invoice"},
		{"guild-beta", "labs-gamma", 9000, "RPC indexer hosting"},
		{"labs-gamma", "dao-alpha", 10000, "Liquidity grant rebate"},
		{"guild-beta", "vault-delta", 4000, "Security retainer"},
		{"vault-delta", "dao-alpha", 3000, "Protocol fee share"},
		{"vault-delta", "treasury-eps", 1500, "Residual infra bill"},
	}
	for _, d := range demo {
		id := uint64(nextEdgeID.Next())
		obligations = append(obligations, Obligation{
			ID:       id,
			Debtor:   d.from,
			Creditor: d.to,
			Amount:   d.amt,
			Memo:     d.memo,
		})
	}
	return len(demo)
}

// SettleCycles executes deterministic cycle-canceling multilateral netting over all active obligations.
// Eliminates all directed debt cycles with $0 external liquidity while preserving every party's exact net position.
func SettleCycles(cur realm) flow.Result {
	if _, err := guard.VerifyLiveCaller(0, cur); err != nil {
		panic(err)
	}

	edges := make([]flow.Edge, len(obligations))
	memoByID := make(map[uint64]string, len(obligations))
	for i, o := range obligations {
		edges[i] = flow.Edge{ID: o.ID, From: o.Debtor, To: o.Creditor, Amount: o.Amount}
		memoByID[o.ID] = o.Memo
	}

	res := flow.CancelCycles(edges)
	if res.TotalCleared == 0 {
		return res
	}

	// Replace active obligations with the cycle-free residual DAG.
	nextObs := make([]Obligation, len(res.ResidualEdges))
	for i, re := range res.ResidualEdges {
		nextObs[i] = Obligation{
			ID:       re.ID,
			Debtor:   re.From,
			Creditor: re.To,
			Amount:   re.Amount,
			Memo:     memoByID[re.ID],
		}
	}
	obligations = nextObs
	lastCycles = res.Cycles
	cumulativeClear += res.TotalCleared

	epNum := uint64(nextEpochID.Next())
	epochs = append(epochs, ClearingEpoch{
		EpochNum:       epNum,
		BlockHeight:    runtime.ChainHeight(),
		GrossBefore:    res.GrossBefore,
		TotalCleared:   res.TotalCleared,
		ResidualAfter:  res.ResidualAfter,
		CompressionBps: res.CompressionBps,
		CyclesCount:    len(res.Cycles),
	})

	chain.Emit("CyclesCleared",
		"epoch", strconv.FormatUint(epNum, 10),
		"gross_before", strconv.FormatInt(res.GrossBefore, 10),
		"total_cleared", strconv.FormatInt(res.TotalCleared, 10),
		"compression_bps", strconv.FormatInt(res.CompressionBps, 10),
		"cycles", strconv.Itoa(len(res.Cycles)),
	)
	return res
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Hypercycle — Zero-Liquidity Multilateral Netting Engine\n\n")
	b.WriteString("Deterministic cycle-canceling obligation clearing on Gno v1.8 (`onyx-1`): ")
	b.WriteString("eliminates multilateral debt rings with **$0 external liquidity** while preserving every participant's exact net balance. ")
	b.WriteString("Protected by `p/parallax/guard`.\n\n")

	b.WriteString(ufmt.Sprintf("**Block Height:** `%d` | **Active Edges:** `%d` | **Clearing Epochs:** `%d` | **Cumulative $0-Cash Cleared:** `%d`\n\n",
		runtime.ChainHeight(), len(obligations), len(epochs), cumulativeClear))

	b.WriteString(renderChordSVG())
	b.WriteString("\n\n## Clearing Epochs\n\n")
	if len(epochs) == 0 {
		b.WriteString("_No clearing epochs executed yet._\n\n")
	} else {
		b.WriteString("| Epoch | Height | Gross Before | $0-Cash Cleared | Residual DAG | Compression | Rings |\n")
		b.WriteString("|------:|-------:|-------------:|----------------:|-------------:|------------:|------:|\n")
		for i := len(epochs) - 1; i >= 0; i-- {
			ep := epochs[i]
			b.WriteString(ufmt.Sprintf("| #%d | %d | %d | **%d** | %d | `%d.%02d%%` | %d |\n",
				ep.EpochNum, ep.BlockHeight, ep.GrossBefore, ep.TotalCleared, ep.ResidualAfter,
				ep.CompressionBps/100, ep.CompressionBps%100, ep.CyclesCount))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Active Residual Obligations (DAG)\n\n")
	if len(obligations) == 0 {
		b.WriteString("_All obligations fully settled._\n")
	} else {
		b.WriteString("| ID | Debtor | Creditor | Amount | Memo |\n")
		b.WriteString("|---:|--------|----------|-------:|------|\n")
		for _, o := range obligations {
			b.WriteString(ufmt.Sprintf("| #%d | `%s` | `%s` | %d | %s |\n", o.ID, sanitizeCell(o.Debtor), sanitizeCell(o.Creditor), o.Amount, sanitizeCell(o.Memo)))
		}
	}
	return b.String()
}

// renderChordSVG draws a live Base64 SVG circular obligation network showing cleared rings (emerald)
// and residual DAG edges (amber) on a dark terminal canvas.
func renderChordSVG() string {
	const w, h = 680, 280
	c := svg.NewCanvas(w, h).WithViewBox(0, 0, w, h)

	bg := svg.NewRectangle(0, 0, w, h, "#0a0e14")
	bg.RX, bg.RY = 10, 10
	bg.Attr.Stroke = "#1e293b"
	bg.Attr.StrokeWidth = "1"
	c.Append(bg)

	hdr := svg.NewText(20, 26, ufmt.Sprintf("HYPERCYCLE MULTILATERAL NETTING GRAPH · CUMULATIVE $0-CASH CLEARED: %d", cumulativeClear), "#e2e8f0")
	hdr.Attr.Style = "font-family:monospace;font-size:12px;font-weight:bold"
	c.Append(hdr)

	// Fixed pentagon/ring coordinates for up to 6 unique nodes (pure integer, zero float trig).
	coords := [6][2]int{
		{200, 74},
		{355, 118},
		{310, 224},
		{110, 224},
		{75, 118},
		{215, 152},
	}

	nodeIdx := make(map[string]int)
	var nodeList []string
	addNode := func(name string) int {
		if idx, ok := nodeIdx[name]; ok {
			return idx
		}
		idx := len(nodeList)
		if idx >= len(coords) {
			return idx % len(coords)
		}
		nodeIdx[name] = idx
		nodeList = append(nodeList, name)
		return idx
	}

	for _, cyc := range lastCycles {
		for _, n := range cyc.Nodes {
			addNode(n)
		}
	}
	for _, o := range obligations {
		addNode(o.Debtor)
		addNode(o.Creditor)
	}

	// Draw cleared cycle rings in emerald green.
	for _, cyc := range lastCycles {
		for k := 0; k < len(cyc.Nodes); k++ {
			u := addNode(cyc.Nodes[k])
			v := addNode(cyc.Nodes[(k+1)%len(cyc.Nodes)])
			p := svg.NewPath(ufmt.Sprintf("M %d %d L %d %d", coords[u][0], coords[u][1], coords[v][0], coords[v][1]), "none")
			p.Attr.Stroke = "#10b981"
			p.Attr.StrokeWidth = "2.5"
			c.Append(p)
		}
	}

	// Draw residual DAG edges in dashed amber.
	for _, o := range obligations {
		u := addNode(o.Debtor)
		v := addNode(o.Creditor)
		p := svg.NewPath(ufmt.Sprintf("M %d %d L %d %d", coords[u][0], coords[u][1], coords[v][0], coords[v][1]), "none")
		p.Attr.Stroke = "#f59e0b"
		p.Attr.StrokeWidth = "1.5"
		p.Attr.Style = "stroke-dasharray:4 4"
		c.Append(p)
	}

	// Draw node circles and non-overlapping labels (top node places label above circle).
	for i, name := range nodeList {
		x, y := coords[i][0], coords[i][1]
		dot := svg.NewCircle(x, y, 15, "#111827")
		dot.Attr.Stroke = "#38bdf8"
		dot.Attr.StrokeWidth = "2"
		c.Append(dot)

		short := name
		if len(short) > 12 {
			short = short[:12]
		}
		ly := y + 29
		if i == 0 {
			ly = y - 22
		}
		lbl := svg.NewText(x-32, ly, escapeXML(short), "#cbd5e1")
		lbl.Attr.Style = "font-family:monospace;font-size:10px"
		c.Append(lbl)
	}

	// Right-side summary panel inside SVG.
	panel := svg.NewRectangle(420, 48, 240, 200, "#111827")
	panel.RX, panel.RY = 8, 8
	panel.Attr.Stroke = "#1e293b"
	c.Append(panel)

	var lastComp string = "0.00%"
	var lastCleared int64
	if len(epochs) > 0 {
		ep := epochs[len(epochs)-1]
		lastCleared = ep.TotalCleared
		lastComp = ufmt.Sprintf("%d.%02d%%", ep.CompressionBps/100, ep.CompressionBps%100)
	}
	lines := []struct {
		y   int
		txt string
		col string
	}{
		{76, "LAST EPOCH TELEMETRY", "#94a3b8"},
		{104, "Cleared ($0 cash): " + strconv.FormatInt(lastCleared, 10), "#10b981"},
		{128, "Compression:       " + lastComp, "#38bdf8"},
		{152, "Active DAG edges:  " + strconv.Itoa(len(obligations)), "#f59e0b"},
		{186, "GREEN = Cleared Ring", "#10b981"},
		{208, "AMBER = Residual DAG", "#f59e0b"},
		{230, "Guard: p/parallax/guard", "#94a3b8"},
	}
	for _, l := range lines {
		t := svg.NewText(436, l.y, l.txt, l.col)
		t.Attr.Style = "font-family:monospace;font-size:11px"
		c.Append(t)
	}

	return c.Render("Hypercycle Multilateral Netting Chord Graph")
}
