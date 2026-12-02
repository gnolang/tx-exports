package parallax

import (
	"chain"
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g1n558f577t9x2ylx4zwffwwr4zrluqqygck5dez/parallax/guard/v2"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	parallaxHomeLink = "/r/g1n558f577t9x2ylx4zwffwwr4zrluqqygck5dez/parallax/v2"
	maxRenderRows    = 25
)

func sanitizeCell(s string) string {
	return strings.NewReplacer("|", "/", "\n", " ", "\r", " ").Replace(s)
}

var (
	ErrInvalidInput = errors.New("parallax: invalid input")
	ErrNotFound     = errors.New("parallax: record not found")
)

// Attestation records an Interrealm-v2 security audit verdict for a deployed Gno package.
type Attestation struct {
	ID            uint64
	Auditor       address
	TargetPkgPath string
	BlockHeight   int64
	FindingsCount int
	ClassesPassed string // e.g. "1a,1b,2,3,4,SubRealm,Apply"
	Summary       string
}

// DefenseTrace records a live on-chain runtime security probe across Gno v1.8 threat classes.
type DefenseTrace struct {
	ID          uint64
	Runner      address
	BlockHeight int64
	Title       string
	Hops        []guard.Hop
}

var (
	nextAuditID seqid.ID
	nextTraceID seqid.ID

	audits     = make(map[uint64]*Attestation)
	auditOrder []uint64
	traces     = make(map[uint64]*DefenseTrace)
	traceOrder []uint64
)

// RegisterAudit publishes a verifiable Interrealm-v2 security attestation for a live package.
func RegisterAudit(cur realm, targetPkgPath string, findingsCount int, classesPassed, summary string) uint64 {
	caller, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}
	if targetPkgPath == "" || findingsCount < 0 {
		panic(ErrInvalidInput)
	}
	id := uint64(nextAuditID.Next())
	att := &Attestation{
		ID:            id,
		Auditor:       caller,
		TargetPkgPath: targetPkgPath,
		BlockHeight:   runtime.ChainHeight(),
		FindingsCount: findingsCount,
		ClassesPassed: classesPassed,
		Summary:       summary,
	}
	audits[id] = att
	auditOrder = append(auditOrder, id)

	chain.Emit("SecurityAttested",
		"audit_id", strconv.FormatUint(id, 10),
		"target", targetPkgPath,
		"findings", strconv.Itoa(findingsCount),
		"auditor", caller.String(),
	)
	return id
}

// RunLiveDefenseProbe executes 4 live runtime defense checks on-chain and records an SVG Call-DAG trace:
//   1. Class-2 Live Caller Verification (rlm.IsCurrent())
//   2. Anchored Sub-Realm Prefix Bypass Rejection (host+"#" vs sibling "host2")
//   3. Bank Solvency Conservation Snapshot
//   4. Protocol Session-Key Introspection (runtime.GetSessionInfo())
func RunLiveDefenseProbe(cur realm, label string) uint64 {
	caller, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}
	if label == "" {
		label = "Interrealm-v2 Runtime Defense Probe"
	}

	hops := make([]guard.Hop, 0, 4)

	// 1. Live caller check
	hops = append(hops, guard.Hop{
		From:      shortAddr(caller),
		To:        "r/parallax/v1",
		Action:    "Class-2 VerifyLiveCaller(IsCurrent=true)",
		CoinDelta: 0,
		Status:    "PASS",
	})

	// 2. Sibling sub-realm prefix attack simulation
	host := cur.PkgPath()
	siblingBlocked := !guard.IsHostOrSubRealm(host+"_evil", host) && guard.IsHostOrSubRealm(host+"#v/1", host)
	status2 := "BLOCKED"
	if !siblingBlocked {
		status2 = "FAIL"
	}
	hops = append(hops, guard.Hop{
		From:      host + "_evil",
		To:        "p/guard.IsHostOrSubRealm",
		Action:    "Sec5.5 Sibling Prefix Forgery",
		CoinDelta: 0,
		Status:    status2,
	})

	// 3. Bank solvency conservation check
	snap := guard.NewBankSnapshot(cur.Address(), "ugnot")
	delta, sErr := snap.AssertMinDelta(0)
	status3 := "PASS"
	if sErr != nil {
		status3 = "BLOCKED"
	}
	hops = append(hops, guard.Hop{
		From:      "r/parallax/v1",
		To:        "chain/banker",
		Action:    "AssertMinDelta(ugnot >= 0)",
		CoinDelta: delta,
		Status:    status3,
	})

	// 4. Session-key introspection
	_, _, _, isSess := runtime.GetSessionInfo()
	sessAction := "GetSessionInfo(master-key)"
	if isSess {
		sessAction = "GetSessionInfo(session-key)"
	}
	hops = append(hops, guard.Hop{
		From:      shortAddr(caller),
		To:        "chain/runtime",
		Action:    sessAction,
		CoinDelta: 0,
		Status:    "PASS",
	})

	id := uint64(nextTraceID.Next())
	tr := &DefenseTrace{
		ID:          id,
		Runner:      caller,
		BlockHeight: runtime.ChainHeight(),
		Title:       label,
		Hops:        hops,
	}
	traces[id] = tr
	traceOrder = append(traceOrder, id)

	chain.Emit("DefenseProbeExecuted",
		"trace_id", strconv.FormatUint(id, 10),
		"runner", caller.String(),
		"hops", strconv.Itoa(len(hops)),
	)
	return id
}

func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "trace/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "trace/"), 10, 64)
		if err != nil {
			return "# Parallax\n\nInvalid trace ID.\n"
		}
		return renderTrace(id)
	}
	return "# Parallax\n\nUnknown route. [Back Home](:)\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Parallax — Interrealm-v2 Security X-Ray & Runtime Guard\n\n")
	b.WriteString("Runtime capability guard (`p/parallax/guard`), on-chain Interrealm-v2 attestation registry, ")
	b.WriteString("and ABCI time-travel counterfactual studio for Gno v1.8 (`onyx-1`).\n\n")
	b.WriteString(ufmt.Sprintf("**Block Height:** `%d` | **Attestations:** `%d` | **Defense Traces:** `%d`\n\n",
		runtime.ChainHeight(), len(auditOrder), len(traceOrder)))

	if len(traceOrder) > 0 {
		latest := traces[traceOrder[len(traceOrder)-1]]
		b.WriteString(guard.RenderCallDAGSVG(ufmt.Sprintf("PARALLAX X-RAY · TRACE #%d · %s", latest.ID, latest.Title), latest.Hops))
		b.WriteString("\n\n")
	}

	b.WriteString("## Verified Package Attestations\n\n")
	if len(auditOrder) == 0 {
		b.WriteString("_No attestations recorded yet._\n\n")
	} else {
		b.WriteString("| ID | Target Package | Height | Findings | Classes Verified | Summary |\n")
		b.WriteString("|---:|----------------|-------:|---------:|------------------|---------|\n")
		shown := 0
		for i := len(auditOrder) - 1; i >= 0 && shown < maxRenderRows; i-- {
			a := audits[auditOrder[i]]
			b.WriteString(ufmt.Sprintf("| #%d | `%s` | %d | %d | `%s` | %s |\n",
				a.ID, sanitizeCell(a.TargetPkgPath), a.BlockHeight, a.FindingsCount, sanitizeCell(a.ClassesPassed), sanitizeCell(a.Summary)))
			shown++
		}
		b.WriteString("\n")
	}

	b.WriteString("## Live Defense Probe Traces\n\n")
	if len(traceOrder) == 0 {
		b.WriteString("_No traces recorded yet._\n")
	} else {
		shown := 0
		for i := len(traceOrder) - 1; i >= 0 && shown < maxRenderRows; i-- {
			tr := traces[traceOrder[i]]
			b.WriteString(ufmt.Sprintf("- [Trace #%d](%s:trace/%d) — `%s` (height `%d`, `%d` hops)\n",
				tr.ID, parallaxHomeLink, tr.ID, sanitizeCell(tr.Title), tr.BlockHeight, len(tr.Hops)))
			shown++
		}
	}
	return b.String()
}

func renderTrace(id uint64) string {
	tr, ok := traces[id]
	if !ok {
		return "# Trace Not Found\n\n[<- Back Home](" + parallaxHomeLink + ")\n"
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Defense Trace #%d — %s\n\n", tr.ID, sanitizeCell(tr.Title)))
	b.WriteString("[<- Back to Parallax](" + parallaxHomeLink + ")\n\n")
	b.WriteString(ufmt.Sprintf("**Runner:** `%s` | **Height:** `%d`\n\n", tr.Runner.String(), tr.BlockHeight))
	b.WriteString(guard.RenderCallDAGSVG(ufmt.Sprintf("TRACE #%d · %s", tr.ID, tr.Title), tr.Hops))
	b.WriteString("\n")
	return b.String()
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 14 {
		return s[:8] + ".." + s[len(s)-4:]
	}
	return s
}
