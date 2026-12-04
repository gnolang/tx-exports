package realmforge_v446

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/md/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	DefaultFaucetCooldownSec int64 = 3600 // 1 hour per wallet per token
	DefaultMaxFaucetClaims   int64 = 1000 // Lifetime faucet cap = faucet * 1000 per token
	MaxInt64                 int64 = 1<<63 - 1
	MaxSafeFaucetDrip        int64 = MaxInt64 / DefaultMaxFaucetClaims
	MaxAuditPageSize         int   = 50
)

type tokenInstance struct {
	token          *grc20.Token
	ledger         *grc20.PrivateLedger
	admin          *ownable.Ownable
	faucet         int64
	faucetCooldown int64
	faucetCap      int64
	faucetMinted   int64
	lastClaims     avl.Tree
	creator        address
	createdAt      int64
	faucetHits     int64
}

type AuditRecord struct {
	ID          int64
	Revision    int
	TargetRealm string
	AuditHash   string
	ReportHash  string
	ReportSig   string
	Attestation string
	Score       int
	Badge       string
	Summary     string
	Engine      string
	Auditor     address
	StampUgnot  int64
	Timestamp   int64
}

var (
	instances   avl.Tree
	tokenOrder  []string
	nextTokenID seqid.ID

	auditRecords avl.Tree // string(id) -> *AuditRecord (append-only)
	latestAudits avl.Tree // targetRealm -> *AuditRecord
	targetAudits avl.Tree // targetRealm -> []string
	auditHistory []string
	nextAudit    seqid.ID
)

// LaunchToken creates a new GRC20 token on Gno.land and registers it in grc20reg.
func LaunchToken(cur realm, name, symbol string, decimals int, initialMint, faucet int64) {
	caller := cur.Previous().Address()
	cleanName := strings.TrimSpace(name)
	cleanSym := strings.ToUpper(strings.TrimSpace(symbol))

	if cleanName == "" || cleanSym == "" {
		panic("realmforge: token name and symbol are required")
	}
	if len(cleanSym) > 12 {
		panic("realmforge: symbol must be 12 characters or fewer")
	}
	if decimals < 0 || decimals > 18 {
		panic("realmforge: decimals must be between 0 and 18")
	}
	if initialMint < 0 || faucet < 0 {
		panic("realmforge: initialMint and faucet must be non-negative")
	}
	if faucet > MaxSafeFaucetDrip {
		panic("realmforge: faucet drip exceeds safe int64 supply-cap boundary")
	}
	if instances.Has(cleanSym) {
		panic("realmforge: token symbol already exists")
	}

	token, ledger := grc20.NewToken(cleanName, cleanSym, decimals, nextTokenID.Next(), cur)
	if initialMint > 0 {
		checkErr(ledger.Mint(caller, initialMint))
	}

	faucetCap := int64(0)
	if faucet > 0 {
		faucetCap = faucet * DefaultMaxFaucetClaims
	}

	inst := &tokenInstance{
		token:          token,
		ledger:         ledger,
		admin:          ownable.NewWithAddress(caller),
		faucet:         faucet,
		faucetCooldown: DefaultFaucetCooldownSec,
		faucetCap:      faucetCap,
		faucetMinted:   0,
		creator:        caller,
		createdAt:      time.Now().Unix(),
	}
	instances.Set(cleanSym, inst)
	tokenOrder = append(tokenOrder, cleanSym)

	grc20reg.Register(cross(cur), token, cleanSym)
}

func FaucetClaim(cur realm, symbol string) {
	inst := mustGetToken(symbol)
	if inst.faucet <= 0 {
		panic("realmforge: faucet is disabled for this token")
	}
	if inst.faucetCap > 0 && inst.faucet > inst.faucetCap-inst.faucetMinted {
		panic("realmforge: lifetime faucet emission cap reached for this token")
	}
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	if prev := inst.lastClaims.Get(caller.String()); prev != nil {
		nextAllowed := prev.(int64) + inst.faucetCooldown
		if now < nextAllowed {
			panic(ufmt.Sprintf("realmforge: faucet cooldown active (%ds remaining)", nextAllowed-now))
		}
	}
	inst.lastClaims.Set(caller.String(), now)
	inst.faucetMinted += inst.faucet
	checkErr(inst.ledger.Mint(caller, inst.faucet))
	inst.faucetHits++
}

func SetFaucetCap(cur realm, symbol string, newCap int64) {
	inst := mustGetToken(symbol)
	inst.admin.AssertOwnedBy(cur.Previous().Address())
	if newCap < 0 || newCap < inst.faucetMinted {
		panic("realmforge: cap must be non-negative and >= already faucet-minted supply")
	}
	inst.faucetCap = newCap
}

func TransferToken(cur realm, symbol string, to address, amount int64) {
	inst := mustGetToken(symbol)
	caller := cur.Previous().Address()
	teller := inst.ledger.ImpersonateTeller(caller)
	checkErr(teller.Transfer(0, cur, to, amount))
}

func MintToken(cur realm, symbol string, to address, amount int64) {
	inst := mustGetToken(symbol)
	inst.admin.AssertOwnedBy(cur.Previous().Address())
	if amount <= 0 {
		panic("realmforge: mint amount must be positive")
	}
	checkErr(inst.ledger.Mint(to, amount))
}

// PublishAudit records an append-only audit attestation (badge always derived on-chain).
func PublishAudit(cur realm, targetRealm, auditHash string, score int, badge, summary string) {
	runtime.AssertOriginCall()
	publishAuditInternal(cur, targetRealm, auditHash, "", score, summary, "realmforge-ide-self-attested", "")
}

func PublishAuditWithEngine(cur realm, targetRealm, auditHash string, score int, badge, summary, engine string) {
	runtime.AssertOriginCall()
	publishAuditInternal(cur, targetRealm, auditHash, "", score, summary, engine, "")
}

func PublishAuditAttested(cur realm, targetRealm, sourceHash, reportHash string, score int, summary, engine, serverSig string) {
	runtime.AssertOriginCall()
	publishAuditInternal(cur, targetRealm, sourceHash, reportHash, score, summary, engine, serverSig)
}

func publishAuditInternal(cur realm, targetRealm, sourceHash, reportHash string, score int, summary, engine, serverSig string) {
	cleanTarget := strings.TrimSpace(targetRealm)
	cleanSourceHash := strings.ToLower(strings.TrimSpace(sourceHash))
	cleanReportHash := strings.ToLower(strings.TrimSpace(reportHash))
	cleanSummary := strings.TrimSpace(summary)
	cleanEngine := strings.TrimSpace(engine)
	cleanSig := strings.TrimSpace(serverSig)

	if cleanEngine == "" {
		cleanEngine = "realmforge-ide-self-attested"
	}
	if cleanTarget == "" || !isValidSha256(cleanSourceHash) {
		panic("realmforge: targetRealm and valid sha256:<64-hex> source digest are required")
	}
	if cleanReportHash != "" && !isValidSha256(cleanReportHash) {
		panic("realmforge: reportHash must be empty or a valid sha256:<64-hex> digest")
	}
	if cleanReportHash == "" {
		cleanReportHash = cleanSourceHash
	}
	if score < 0 || score > 100 {
		panic("realmforge: score must be between 0 and 100")
	}

	derivedBadge := "HIGH_RISK"
	if score >= 85 {
		derivedBadge = "SELF_ATTESTED_PASS"
	} else if score >= 65 {
		derivedBadge = "REVIEW_RECOMMENDED"
	}

	attestation := "WALLET_SELF_ATTESTED"
	if cleanSig != "" {
		attestation = "AI_REPORT_LINKED"
	}

	caller := cur.Previous().Address()
	stampUgnot := unsafe.OriginSend().AmountOf("ugnot")

	var targetIDs []string
	if existing := targetAudits.Get(cleanTarget); existing != nil {
		targetIDs = existing.([]string)
	}

	id := int64(nextAudit.Next())
	key := ufmt.Sprintf("%d", id)
	rec := &AuditRecord{
		ID:          id,
		Revision:    len(targetIDs) + 1,
		TargetRealm: cleanTarget,
		AuditHash:   cleanSourceHash,
		ReportHash:  cleanReportHash,
		ReportSig:   cleanSig,
		Attestation: attestation,
		Score:       score,
		Badge:       derivedBadge,
		Summary:     cleanSummary,
		Engine:      cleanEngine,
		Auditor:     caller,
		StampUgnot:  int64(stampUgnot),
		Timestamp:   time.Now().Unix(),
	}
	auditRecords.Set(key, rec)
	latestAudits.Set(cleanTarget, rec)
	targetIDs = append(targetIDs, key)
	targetAudits.Set(cleanTarget, targetIDs)
	auditHistory = append(auditHistory, key)
}

func TotalTokens() int  { return len(tokenOrder) }
func TotalAudits() int  { return len(auditHistory) }
func GetAuditCountForTarget(targetRealm string) int {
	v := targetAudits.Get(strings.TrimSpace(targetRealm))
	if v == nil {
		return 0
	}
	return len(v.([]string))
}
func TokenSupply(symbol string) int64 { return mustGetToken(symbol).token.ReadonlyTeller().TotalSupply() }
func TokenBalanceOf(symbol string, owner address) int64 { return mustGetToken(symbol).token.ReadonlyTeller().BalanceOf(owner) }

func GetAuditSummary(targetRealm string) string {
	clean := strings.TrimSpace(targetRealm)
	v := latestAudits.Get(clean)
	if v == nil {
		return "NOT_AUDITED"
	}
	r := v.(*AuditRecord)
	return ufmt.Sprintf(
		"%s (%s) | score=%d/100 | rev=%d/%d | src=%s | rpt=%s | engine=%s | auditor=%s",
		r.Badge, r.Attestation, r.Score, r.Revision, GetAuditCountForTarget(clean), r.AuditHash, r.ReportHash, r.Engine, r.Auditor.String(),
	)
}

func GetAuditHistoryPage(targetRealm string, offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 {
		limit = 20
	}
	if limit > MaxAuditPageSize {
		limit = MaxAuditPageSize
	}

	cleanTarget := strings.TrimSpace(targetRealm)
	ids := auditHistory
	if cleanTarget != "" && cleanTarget != "*" {
		v := targetAudits.Get(cleanTarget)
		if v == nil {
			return ufmt.Sprintf(`{"total":0,"offset":%d,"limit":%d,"items":[]}`, offset, limit)
		}
		ids = v.([]string)
	}

	total := len(ids)
	var ab strings.Builder
	ab.WriteString("[")
	emitted := 0
	for revIdx := total - 1 - offset; revIdx >= 0 && emitted < limit; revIdx-- {
		key := ids[revIdx]
		rv := auditRecords.Get(key)
		if rv == nil {
			continue
		}
		r := rv.(*AuditRecord)
		if emitted > 0 {
			ab.WriteString(",")
		}
		ab.WriteString(auditRecordToJSON(r))
		emitted++
	}
	ab.WriteString("]")
	return ufmt.Sprintf(`{"total":%d,"offset":%d,"limit":%d,"items":%s}`, total, offset, limit, ab.String())
}

func GetRegistryJSON() string {
	var tb strings.Builder
	tb.WriteString("[")
	for i := len(tokenOrder) - 1; i >= 0; i-- {
		sym := tokenOrder[i]
		inst := mustGetToken(sym)
		if i < len(tokenOrder)-1 {
			tb.WriteString(",")
		}
		tb.WriteString(ufmt.Sprintf(
			`{"name":%q,"symbol":%q,"decimals":%d,"supply":%d,"faucet":%d,"faucetCooldown":%d,"faucetCap":%d,"faucetMinted":%d,"faucetHits":%d,"creator":%q,"createdAt":%d}`,
			inst.token.GetName(),
			inst.token.GetSymbol(),
			inst.token.GetDecimals(),
			inst.token.ReadonlyTeller().TotalSupply(),
			inst.faucet,
			inst.faucetCooldown,
			inst.faucetCap,
			inst.faucetMinted,
			inst.faucetHits,
			inst.creator.String(),
			inst.createdAt,
		))
	}
	tb.WriteString("]")

	var ab strings.Builder
	ab.WriteString("[")
	emitted := 0
	for i := len(auditHistory) - 1; i >= 0 && emitted < MaxAuditPageSize; i-- {
		key := auditHistory[i]
		v := auditRecords.Get(key)
		if v == nil {
			continue
		}
		r := v.(*AuditRecord)
		if emitted > 0 {
			ab.WriteString(",")
		}
		ab.WriteString(auditRecordToJSON(r))
		emitted++
	}
	ab.WriteString("]")

	return ufmt.Sprintf(`{"tokens":%s,"audits":%s,"totalAudits":%d}`, tb.String(), ab.String(), len(auditHistory))
}

func auditRecordToJSON(r *AuditRecord) string {
	return ufmt.Sprintf(
		`{"id":%d,"revision":%d,"targetRealm":%q,"auditHash":%q,"reportHash":%q,"reportSig":%q,"attestation":%q,"score":%d,"badge":%q,"summary":%q,"engine":%q,"auditor":%q,"stampUgnot":%d,"timestamp":%d}`,
		r.ID, r.Revision, r.TargetRealm, r.AuditHash, r.ReportHash, r.ReportSig, r.Attestation,
		r.Score, r.Badge, r.Summary, r.Engine, r.Auditor.String(), r.StampUgnot, r.Timestamp,
	)
}

func Render(path string) string {
	clean := strings.TrimPrefix(strings.TrimSpace(path), "/")
	if strings.HasPrefix(clean, "audit/") {
		target := strings.TrimPrefix(clean, "audit/")
		v := latestAudits.Get(target)
		if v == nil {
			return md.H1("Audit Not Found") + md.Paragraph("No on-chain audit attestation exists yet for: "+target)
		}
		r := v.(*AuditRecord)
		out := md.H1("RealmForge Security Attestation")
		out += md.Paragraph("_Notice: Self-attested IDE/AI digest signed by auditor wallet — verify source hash independently._")
		out += md.BulletItem("Target Realm: " + md.Bold(r.TargetRealm))
		out += md.BulletItem(ufmt.Sprintf("Latest Score: %s (`%s` · `%s`) — Revision #%d", md.Bold(ufmt.Sprintf("%d/100", r.Score)), r.Badge, r.Attestation, r.Revision))
		out += md.BulletItem("Source SHA-256: `" + r.AuditHash + "`")
		out += md.BulletItem("Report SHA-256: `" + r.ReportHash + "`")
		out += md.BulletItem("Analyzer Engine: `" + r.Engine + "`")
		out += md.BulletItem("Auditor: `" + r.Auditor.String() + "`")
		out += md.BulletItem(ufmt.Sprintf("Protocol Stamp: %d ugnot", r.StampUgnot))
		out += md.Paragraph(r.Summary)
		return out
	}

	pageNum := 1
	if strings.HasPrefix(clean, "history/") {
		if n, err := strconv.Atoi(strings.TrimPrefix(clean, "history/")); err == nil && n > 1 {
			pageNum = n
		}
	}

	out := md.H1("RealmForge AI — On-Chain Token Factory & Audit Registry")
	out += md.Paragraph(ufmt.Sprintf("Launched Tokens: **%d** | Historical Audit Records: **%d**", len(tokenOrder), len(auditHistory)))
	out += md.Paragraph("_Note: Badges (SELF_ATTESTED_PASS / REVIEW_RECOMMENDED / HIGH_RISK) are derived strictly on-chain from score._")

	out += md.H2("Launched GRC20 Tokens")
	if len(tokenOrder) == 0 {
		out += md.Paragraph("_No tokens launched yet via RealmForge._")
	} else {
		for i := len(tokenOrder) - 1; i >= 0; i-- {
			sym := tokenOrder[i]
			inst := mustGetToken(sym)
			out += md.BulletItem(ufmt.Sprintf(
				"**%s ($%s)** — Supply: `%d` | Faucet: `%d` (cooldown `%ds`, cap `%d/%d`) | Claims: `%d` | Creator: `%s`",
				inst.token.GetName(),
				inst.token.GetSymbol(),
				inst.token.ReadonlyTeller().TotalSupply(),
				inst.faucet,
				inst.faucetCooldown,
				inst.faucetMinted,
				inst.faucetCap,
				inst.faucetHits,
				inst.creator.String(),
			))
		}
	}

	pageSize := 25
	offset := (pageNum - 1) * pageSize
	out += md.H2(ufmt.Sprintf("Security Audit Attestations (Page %d · Append-Only)", pageNum))
	if len(auditHistory) == 0 {
		out += md.Paragraph("_No on-chain audits stamped yet._")
	} else if offset >= len(auditHistory) {
		out += md.Paragraph("_End of audit history._")
	} else {
		emitted := 0
		for i := len(auditHistory) - 1 - offset; i >= 0 && emitted < pageSize; i-- {
			v := auditRecords.Get(auditHistory[i])
			if v == nil {
				continue
			}
			r := v.(*AuditRecord)
			out += md.BulletItem(ufmt.Sprintf(
				"**#%d %s** (Rev %d) — **%d/100** (`%s` · `%s`) | Src: `%s` | Engine: `%s` | Auditor: `%s`",
				r.ID, r.TargetRealm, r.Revision, r.Score, r.Badge, r.Attestation, r.AuditHash, r.Engine, r.Auditor.String(),
			))
			emitted++
		}
	}

	return out
}

func isValidSha256(h string) bool {
	if !strings.HasPrefix(h, "sha256:") || len(h) != 71 {
		return false
	}
	hexPart := h[7:]
	for i := 0; i < len(hexPart); i++ {
		c := hexPart[i]
		isHex := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
		if !isHex {
			return false
		}
	}
	return true
}

func mustGetToken(symbol string) *tokenInstance {
	cleanSym := strings.ToUpper(strings.TrimSpace(symbol))
	v := instances.Get(cleanSym)
	if v == nil {
		panic("realmforge: token does not exist: " + cleanSym)
	}
	return v.(*tokenInstance)
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
