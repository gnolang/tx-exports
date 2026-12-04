package parallax

import (
	"chain"
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-continuum418/walras"
	"gno.land/p/nym-hypercycle327/flow"
	"gno.land/p/nym-parallax804/guard"
)

const (
	parallaxHomeLink = "/r/nym-parallax804/parallax"
	maxRenderRows    = 25
	maxPkgPathLen    = 128
	maxClassesLen    = 80
	maxLabelLen      = 80
	maxSummaryLen    = 160
)

var (
	ErrInvalidInput  = errors.New("parallax: invalid input")
	ErrInvalidHash   = errors.New("parallax: sourceSHA256 must be 64 lowercase hex characters")
	ErrNotFound      = errors.New("parallax: record not found")
	ErrInvariantFail = errors.New("parallax: cross-realm mathematical invariant failed")
)

// AuditRecord records an Interrealm-v2 security audit verdict bound to a deployed Gno package's
// deterministic on-chain address and exact vm/qfile SHA-256 source digest.
type AuditRecord struct {
	ID            uint64
	Auditor       address
	Verified      bool
	TargetPkgPath string
	TargetAddr    address
	SourceSHA256  string
	BlockHeight   int64
	FindingsCount int
	ClassesPassed string // e.g. "1a,1b,2,3,4,SubRealm,Apply"
	Summary       string
}

// DefenseTrace records a live on-chain runtime security or mathematical invariant probe.
type DefenseTrace struct {
	ID          uint64
	Runner      address
	Verified    bool
	BlockHeight int64
	Title       string
	Hops        []guard.Hop
}

var (
	adminAddr   address
	nextAuditID seqid.ID
	nextTraceID seqid.ID

	audits               = make(map[uint64]*AuditRecord)
	auditOrder           []uint64
	latestVerifiedByPkg  = make(map[string]uint64)
	latestCommunityByPkg = make(map[string]uint64)
	traces               = make(map[uint64]*DefenseTrace)
	traceOrder           []uint64
)

func init(cur realm) {
	adminAddr = cur.Previous().Address()
}

// Admin returns the realm deployer address whose attestations and probes carry VERIFIED tier.
func Admin() address {
	return adminAddr
}

// GetRegistryStats returns concise counts for zero-gas vm/qeval and gnomcp gno_eval queries.
func GetRegistryStats() (auditsTotal, auditsVerified, tracesTotal, tracesVerified int) {
	auditsTotal = len(auditOrder)
	for _, id := range auditOrder {
		if a := audits[id]; a != nil && a.Verified {
			auditsVerified++
		}
	}
	tracesTotal = len(traceOrder)
	for _, id := range traceOrder {
		if tr := traces[id]; tr != nil && tr.Verified {
			tracesVerified++
		}
	}
	return auditsTotal, auditsVerified, tracesTotal, tracesVerified
}

// GetLatestAudit returns the newest [VERIFIED] audit for targetPkgPath if one exists,
// else the newest [COMMUNITY] audit, else zero values (zero-gas vm/qeval query).
func GetLatestAudit(targetPkgPath string) (id uint64, targetAddr string, sourceSHA256 string, findings int, verified bool, height int64) {
	pkg := strings.TrimRight(strings.TrimSpace(targetPkgPath), "/")
	if pkg == "" {
		return 0, "", "", 0, false, 0
	}
	if vid, ok := latestVerifiedByPkg[pkg]; ok {
		if rec := audits[vid]; rec != nil {
			return rec.ID, rec.TargetAddr.String(), rec.SourceSHA256, rec.FindingsCount, rec.Verified, rec.BlockHeight
		}
	}
	if cid, ok := latestCommunityByPkg[pkg]; ok {
		if rec := audits[cid]; rec != nil {
			return rec.ID, rec.TargetAddr.String(), rec.SourceSHA256, rec.FindingsCount, rec.Verified, rec.BlockHeight
		}
	}
	return 0, "", "", 0, false, 0
}

// RegisterAudit publishes a verifiable Interrealm-v2 security attestation bound to the target
// package's deterministic on-chain address and exact 64-hex vm/qfile SHA-256 digest.
func RegisterAudit(cur realm, targetPkgPath, sourceSHA256 string, findingsCount int, classesPassed, summary string) uint64 {
	caller, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}
	targetPkgPath = strings.TrimRight(strings.TrimSpace(targetPkgPath), "/")
	if targetPkgPath == "" || len(targetPkgPath) > maxPkgPathLen || strings.ContainsAny(targetPkgPath, " \t\r\n") ||
		findingsCount < 0 || len(classesPassed) > maxClassesLen || len(summary) > maxSummaryLen {
		panic(ErrInvalidInput)
	}
	if !isValidSHA256Hex(sourceSHA256) {
		panic(ErrInvalidHash)
	}

	targetAddr := chain.PackageAddress(targetPkgPath)
	verified := caller == adminAddr
	id := uint64(nextAuditID.Next())
	rec := &AuditRecord{
		ID:            id,
		Auditor:       caller,
		Verified:      verified,
		TargetPkgPath: targetPkgPath,
		TargetAddr:    targetAddr,
		SourceSHA256:  sourceSHA256,
		BlockHeight:   runtime.ChainHeight(),
		FindingsCount: findingsCount,
		ClassesPassed: classesPassed,
		Summary:       summary,
	}
	audits[id] = rec
	auditOrder = append(auditOrder, id)
	if verified {
		latestVerifiedByPkg[targetPkgPath] = id
	} else {
		latestCommunityByPkg[targetPkgPath] = id
	}

	tier := "COMMUNITY"
	if verified {
		tier = "VERIFIED"
	}
	chain.Emit("SecurityAttested",
		"audit_id", strconv.FormatUint(id, 10),
		"target", targetPkgPath,
		"target_addr", targetAddr.String(),
		"sha256", sourceSHA256,
		"findings", strconv.Itoa(findingsCount),
		"auditor", caller.String(),
		"tier", tier,
	)
	return id
}

func isValidSHA256Hex(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < 64; i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

// RunLiveDefenseProbe executes 4 live runtime defense checks on-chain and records an SVG Call-DAG trace:
//  1. Class-2 Live Caller Verification (rlm.IsCurrent())
//  2. Anchored Sub-Realm Prefix Bypass Rejection (host+"#" vs sibling "host_evil")
//  3. Bank Solvency Conservation Snapshot
//  4. Protocol Session-Key Introspection (runtime.GetSessionInfo())
func RunLiveDefenseProbe(cur realm, label string) uint64 {
	caller, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}
	if len(label) > maxLabelLen {
		panic(ErrInvalidInput)
	}
	if label == "" {
		label = "Interrealm-v2 Runtime Defense Probe"
	}

	hops := make([]guard.Hop, 0, 4)

	// 1. Live caller check
	hops = append(hops, guard.Hop{
		From:      shortAddr(caller),
		To:        "r/nym-parallax804/parallax",
		Action:    "Class-2 IsCurrent Guard",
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
		From:      "r/nym-parallax804/parallax_evil",
		To:        "p/guard",
		Action:    "Sec5.5 # Anchor Auth",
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
		From:      "r/nym-parallax804/parallax",
		To:        "chain/banker",
		Action:    "AssertMinDelta(ugnot>=0)",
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

	id := recordTrace(caller, label, hops)
	chain.Emit("DefenseProbeExecuted",
		"trace_id", strconv.FormatUint(id, 10),
		"runner", caller.String(),
		"hops", strconv.Itoa(len(hops)),
	)
	return id
}

// RunInvariantProbe executes live on-chain mathematical conservation property checks against
// BOTH peer solver packages (walras.Solve zero-dust conservation and flow.CancelCycles
// node net-position invariance) plus guard.VerifyLiveCaller and guard.IsHostOrSubRealm,
// recording a 4-hop PASS SVG Call-DAG trace.
func RunInvariantProbe(cur realm) uint64 {
	caller, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}

	hops := make([]guard.Hop, 0, 4)

	// Hop 1: Live capability check (Class-2 defense)
	hops = append(hops, guard.Hop{
		From:      shortAddr(caller),
		To:        "p/nym-parallax804/guard",
		Action:    "VerifyLiveCaller(cur)",
		CoinDelta: 0,
		Status:    "PASS",
	})

	// Hop 2: Walrasian equilibrium zero-dust conservation (gno.land/p/nym-continuum418/walras)
	participants := []walras.Participant{
		{
			ID:          "buyer-alpha",
			MaxBuy:      700,
			QuoteBudget: 3_000_000,
			Demand: func(p int64) int64 {
				if p <= 2_200_000 {
					return 700
				}
				return 0
			},
		},
		{
			ID:          "buyer-beta",
			MaxBuy:      500,
			QuoteBudget: 2_000_000,
			Demand: func(p int64) int64 {
				if p <= 2_050_000 {
					return 500
				}
				return 0
			},
		},
		{
			ID:      "seller-gamma",
			MaxSell: 600,
			Demand: func(p int64) int64 {
				if p >= 1_850_000 {
					return -600
				}
				return 0
			},
		},
		{
			ID:      "seller-delta",
			MaxSell: 450,
			Demand: func(p int64) int64 {
				if p >= 1_950_000 {
					return -450
				}
				return 0
			},
		},
	}
	wRes, wErr := walras.Solve(participants, 500_000, 5_000_000, 30)
	if wErr != nil || wRes.MatchedBase <= 0 || wRes.ProtocolFee < 0 {
		panic(ErrInvariantFail)
	}
	if wRes.GrossQuote-wRes.NetQuotePaidOut != wRes.ProtocolFee {
		panic(ErrInvariantFail)
	}
	var sumBase, sumQuotePaid, sumQuoteRecv int64
	for _, f := range wRes.Fills {
		sumBase += f.BaseDelta
		if f.QuoteDelta < 0 {
			sumQuotePaid += -f.QuoteDelta
		} else if f.QuoteDelta > 0 {
			sumQuoteRecv += f.QuoteDelta
		}
	}
	if sumBase != 0 || sumQuotePaid != wRes.GrossQuote || sumQuoteRecv != wRes.NetQuotePaidOut {
		panic(ErrInvariantFail)
	}
	hops = append(hops, guard.Hop{
		From:      "r/parallax",
		To:        "p/nym-continuum418/walras",
		Action:    ufmt.Sprintf("Solve(base=0,fee=%d)", wRes.ProtocolFee),
		CoinDelta: 0,
		Status:    "PASS",
	})

	// Hop 3: Multilateral cycle-canceling net-position conservation (gno.land/p/nym-hypercycle327/flow)
	edges := []flow.Edge{
		{ID: 1, From: "alpha", To: "beta", Amount: 12_000},
		{ID: 2, From: "beta", To: "gamma", Amount: 9_000},
		{ID: 3, From: "gamma", To: "alpha", Amount: 10_000},
		{ID: 4, From: "beta", To: "delta", Amount: 4_000},
		{ID: 5, From: "delta", To: "alpha", Amount: 3_000},
		{ID: 6, From: "delta", To: "eps", Amount: 1_500},
	}
	beforeNet := flow.NetPositions(edges)
	fRes := flow.CancelCycles(edges)
	afterNet := flow.NetPositions(fRes.ResidualEdges)
	if fRes.TotalCleared <= 0 || fRes.GrossBefore-fRes.TotalCleared != fRes.ResidualAfter {
		panic(ErrInvariantFail)
	}
	for node, v := range beforeNet {
		if afterNet[node] != v {
			panic(ErrInvariantFail)
		}
	}
	for node, v := range afterNet {
		if beforeNet[node] != v {
			panic(ErrInvariantFail)
		}
	}
	hops = append(hops, guard.Hop{
		From:      "r/parallax",
		To:        "p/nym-hypercycle327/flow",
		Action:    ufmt.Sprintf("CancelCycles(clr=%d)", fRes.TotalCleared),
		CoinDelta: 0,
		Status:    "PASS",
	})

	// Hop 4: Anchored sub-realm # prefix invariant (gno.land/p/nym-parallax804/guard)
	host := cur.PkgPath()
	subOk := guard.IsHostOrSubRealm(host, host) &&
		guard.IsHostOrSubRealm(host+"#vault/1", host) &&
		!guard.IsHostOrSubRealm(host+"2", host) &&
		!guard.IsHostOrSubRealm(host+"/evil", host) &&
		!guard.IsHostOrSubRealm(host+"_evil", host)
	if !subOk {
		panic(ErrInvariantFail)
	}
	hops = append(hops, guard.Hop{
		From:      "r/parallax",
		To:        "p/nym-parallax804/guard",
		Action:    "IsHostOrSubRealm(#-anchor)",
		CoinDelta: 0,
		Status:    "PASS",
	})

	id := recordTrace(caller, "Cross-Realm Solver & Guard Invariant Probe", hops)
	chain.Emit("InvariantProbeExecuted",
		"trace_id", strconv.FormatUint(id, 10),
		"runner", caller.String(),
		"walras_matched", strconv.FormatInt(wRes.MatchedBase, 10),
		"flow_cleared", strconv.FormatInt(fRes.TotalCleared, 10),
	)
	return id
}

func recordTrace(caller address, title string, hops []guard.Hop) uint64 {
	id := uint64(nextTraceID.Next())
	tr := &DefenseTrace{
		ID:          id,
		Runner:      caller,
		Verified:    caller == adminAddr,
		BlockHeight: runtime.ChainHeight(),
		Title:       title,
		Hops:        hops,
	}
	traces[id] = tr
	traceOrder = append(traceOrder, id)
	return id
}

func selectHeroTrace() *DefenseTrace {
	for i := len(traceOrder) - 1; i >= 0; i-- {
		if tr := traces[traceOrder[i]]; tr != nil && tr.Verified {
			return tr
		}
	}
	if len(traceOrder) > 0 {
		return traces[traceOrder[len(traceOrder)-1]]
	}
	return nil
}

func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path == "" {
		return renderHome()
	}
	if path == "agent" {
		return renderAgent()
	}
	if strings.HasPrefix(path, "trace/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "trace/"), 10, 64)
		if err != nil {
			return "# Parallax\n\nInvalid trace ID. [<- Back Home](" + parallaxHomeLink + ")\n"
		}
		return renderTrace(id)
	}
	return "# Parallax\n\nUnknown route. [<- Back Home](" + parallaxHomeLink + ")\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Parallax - Interrealm-v2 Security X-Ray & Runtime Guard\n\n")
	b.WriteString("Runtime capability guard (`gno.land/p/nym-parallax804/guard`), cross-project mathematical invariant verifier ")
	b.WriteString("(`walras` + `flow`), and source-hash attestation registry for Gno v1.8 (`onyx-1`).\n\n")
	b.WriteString(ufmt.Sprintf("**Block Height:** `%d` | **Attestations:** `%d` | **Defense Traces:** `%d` | [Agent / gnomcp Feed (:agent)](/r/nym-parallax804/parallax:agent)\n\n",
		runtime.ChainHeight(), len(auditOrder), len(traceOrder)))

	if hero := selectHeroTrace(); hero != nil {
		b.WriteString(guard.RenderCallDAGSVG(ufmt.Sprintf("PARALLAX X-RAY · TRACE #%d · %s", hero.ID, hero.Title), hero.Hops))
		b.WriteString("\n\n")
	}

	b.WriteString("## Verified Package Attestations\n\n")
	if len(auditOrder) == 0 {
		b.WriteString("_No attestations recorded yet._\n\n")
	} else {
		b.WriteString("| ID | Target Package | TargetAddr | SHA-256 | Auditor | Tier | Height | Findings | Classes Verified | Summary |\n")
		b.WriteString("|---:|----------------|------------|---------|---------|------|-------:|---------:|------------------|---------|\n")
		shown := 0
		for i := len(auditOrder) - 1; i >= 0 && shown < maxRenderRows; i-- {
			a := audits[auditOrder[i]]
			tier := "COMMUNITY"
			if a.Verified {
				tier = "VERIFIED"
			}
			b.WriteString(ufmt.Sprintf("| #%d | `%s` | `%s` | `%s` | `%s` | `%s` | %d | %d | `%s` | %s |\n",
				a.ID,
				guard.SanitizeCell(a.TargetPkgPath),
				guard.SanitizeCell(a.TargetAddr.String()),
				guard.SanitizeCell(shortSHA256(a.SourceSHA256)),
				shortAddr(a.Auditor),
				tier,
				a.BlockHeight,
				a.FindingsCount,
				guard.SanitizeCell(a.ClassesPassed),
				guard.SanitizeCell(a.Summary),
			))
			shown++
		}
		b.WriteString("\n")
	}

	b.WriteString("## Live Defense & Invariant Probe Traces\n\n")
	if len(traceOrder) == 0 {
		b.WriteString("_No traces recorded yet._\n")
	} else {
		shown := 0
		for i := len(traceOrder) - 1; i >= 0 && shown < maxRenderRows; i-- {
			tr := traces[traceOrder[i]]
			tier := "COMMUNITY"
			if tr.Verified {
				tier = "VERIFIED"
			}
			b.WriteString(ufmt.Sprintf("- [Trace #%d](%s:trace/%d) (`%s`) - `%s` (height `%d`, `%d` hops)\n",
				tr.ID, parallaxHomeLink, tr.ID, tier, guard.SanitizeCell(tr.Title), tr.BlockHeight, len(tr.Hops)))
			shown++
		}
	}
	return b.String()
}

func renderAgent() string {
	audTotal, audVer, trTotal, trVer := GetRegistryStats()
	var b strings.Builder
	b.WriteString("# Parallax Agent Feed\n")
	b.WriteString("realm: gno.land/r/nym-parallax804/parallax\nguard: gno.land/p/nym-parallax804/guard\n")
	b.WriteString(ufmt.Sprintf("admin: %s\nheight: %d\n", adminAddr.String(), runtime.ChainHeight()))
	b.WriteString(ufmt.Sprintf("attestations: %d (verified: %d)\ntraces: %d (verified: %d)\n\n", audTotal, audVer, trTotal, trVer))

	b.WriteString("## Latest Attestations\n")
	if len(auditOrder) == 0 {
		b.WriteString("- none (sha256=unattested)\n")
	} else {
		shown := 0
		for i := len(auditOrder) - 1; i >= 0 && shown < 3; i-- {
			a := audits[auditOrder[i]]
			if a == nil || !a.Verified {
				continue
			}
			line := ufmt.Sprintf("- id=%d pkg=%s addr=%s sha256=%s findings=%d tier=VERIFIED height=%d\n",
				a.ID, guard.SanitizeCell(a.TargetPkgPath), a.TargetAddr.String(), a.SourceSHA256, a.FindingsCount, a.BlockHeight)
			if b.Len()+len(line) < 1100 {
				b.WriteString(line)
				shown++
			}
		}
		for i := len(auditOrder) - 1; i >= 0 && shown < 3; i-- {
			a := audits[auditOrder[i]]
			if a == nil || a.Verified {
				continue
			}
			line := ufmt.Sprintf("- id=%d pkg=%s addr=%s sha256=%s findings=%d tier=COMMUNITY height=%d\n",
				a.ID, guard.SanitizeCell(a.TargetPkgPath), a.TargetAddr.String(), a.SourceSHA256, a.FindingsCount, a.BlockHeight)
			if b.Len()+len(line) < 1100 {
				b.WriteString(line)
				shown++
			}
		}
	}

	b.WriteString("\n## gnomcp Read & Write Actions\n")
	b.WriteString("- gno_eval: pkg_path=\"gno.land/r/nym-parallax804/parallax\" expr=\"GetRegistryStats()\"\n")
	b.WriteString("- gno_eval: pkg_path=\"gno.land/r/nym-parallax804/parallax\" expr=\"GetLatestAudit(\\\"<pkg>\\\")\"\n")
	b.WriteString("- gno_call: pkg_path=\"gno.land/r/nym-parallax804/parallax\" fn=\"RunInvariantProbe\" args=[]\n")
	b.WriteString("- gno_call: pkg_path=\"gno.land/r/nym-parallax804/parallax\" fn=\"RunLiveDefenseProbe\" args=[\"agent-probe\"]\n")
	b.WriteString("- gno_call: pkg_path=\"gno.land/r/nym-parallax804/parallax\" fn=\"RegisterAudit\" args=[\"<pkg>\",\"<sha256>\",\"0\",\"1a,1b,2,3,4,SubRealm,Apply\",\"<summary>\"]\n")
	b.WriteString("- mcp_pre_audit: run parallax_scan_source / parallax_scan_package before gno_addpkg\n")
	return b.String()
}

func renderTrace(id uint64) string {
	tr, ok := traces[id]
	if !ok {
		return "# Trace Not Found\n\n[<- Back Home](" + parallaxHomeLink + ")\n"
	}
	tier := "COMMUNITY"
	if tr.Verified {
		tier = "VERIFIED"
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Defense Trace #%d - %s\n\n", tr.ID, guard.SanitizeCell(tr.Title)))
	b.WriteString("[<- Back to Parallax](" + parallaxHomeLink + ")\n\n")
	b.WriteString(ufmt.Sprintf("**Runner:** `%s` (`%s`) | **Height:** `%d`\n\n", tr.Runner.String(), tier, tr.BlockHeight))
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

func shortSHA256(s string) string {
	if len(s) > 12 {
		return s[:12] + ".."
	}
	return s
}
