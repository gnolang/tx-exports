package gnoforge_v2

import (
	"chain/runtime"
	"chain/runtime/unsafe"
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

type tokenInstance struct {
	token      *grc20.Token
	ledger     *grc20.PrivateLedger
	admin      *ownable.Ownable
	faucet     int64
	creator    address
	createdAt  int64
	faucetHits int64
}

type AuditRecord struct {
	ID          int64
	TargetRealm string
	AuditHash   string
	Score       int
	Badge       string
	Summary     string
	Auditor     address
	StampUgnot  int64
	Timestamp   int64
}

var (
	instances   avl.Tree // symbol -> *tokenInstance
	tokenOrder  []string
	nextTokenID seqid.ID

	audits     avl.Tree // targetRealm -> *AuditRecord
	auditOrder []string
	nextAudit  seqid.ID
)

// LaunchToken creates a new GRC20 token on Gno.land and registers it in grc20reg.
func LaunchToken(cur realm, name, symbol string, decimals int, initialMint, faucet int64) {
	caller := cur.Previous().Address()
	cleanName := strings.TrimSpace(name)
	cleanSym := strings.ToUpper(strings.TrimSpace(symbol))

	if cleanName == "" || cleanSym == "" {
		panic("gnoforge: token name and symbol are required")
	}
	if len(cleanSym) > 12 {
		panic("gnoforge: symbol must be 12 characters or fewer")
	}
	if decimals < 0 || decimals > 18 {
		panic("gnoforge: decimals must be between 0 and 18")
	}
	if initialMint < 0 || faucet < 0 {
		panic("gnoforge: initialMint and faucet must be non-negative")
	}
	if instances.Has(cleanSym) {
		panic("gnoforge: token symbol already exists")
	}

	token, ledger := grc20.NewToken(cleanName, cleanSym, decimals, nextTokenID.Next(), cur)
	if initialMint > 0 {
		checkErr(ledger.Mint(caller, initialMint))
	}

	inst := &tokenInstance{
		token:     token,
		ledger:    ledger,
		admin:     ownable.NewWithAddress(caller),
		faucet:    faucet,
		creator:   caller,
		createdAt: time.Now().Unix(),
	}
	instances.Set(cleanSym, inst)
	tokenOrder = append(tokenOrder, cleanSym)

	grc20reg.Register(cross(cur), token, cleanSym)
}

func FaucetClaim(cur realm, symbol string) {
	inst := mustGetToken(symbol)
	if inst.faucet <= 0 {
		panic("gnoforge: faucet is disabled for this token")
	}
	caller := cur.Previous().Address()
	checkErr(inst.ledger.Mint(caller, inst.faucet))
	inst.faucetHits++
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
		panic("gnoforge: mint amount must be positive")
	}
	checkErr(inst.ledger.Mint(to, amount))
}

// PublishAudit records an immutable AI & security audit attestation on-chain.
func PublishAudit(cur realm, targetRealm, auditHash string, score int, badge, summary string) {
	runtime.AssertOriginCall()
	cleanTarget := strings.TrimSpace(targetRealm)
	cleanHash := strings.TrimSpace(auditHash)
	cleanBadge := strings.TrimSpace(badge)
	cleanSummary := strings.TrimSpace(summary)

	if cleanTarget == "" || cleanHash == "" {
		panic("gnoforge: targetRealm and auditHash are required")
	}
	if score < 0 || score > 100 {
		panic("gnoforge: score must be between 0 and 100")
	}
	if cleanBadge == "" {
		if score >= 85 {
			cleanBadge = "VERIFIED_SECURE"
		} else if score >= 65 {
			cleanBadge = "REVIEW_RECOMMENDED"
		} else {
			cleanBadge = "HIGH_RISK"
		}
	}

	caller := cur.Previous().Address()
	stampUgnot := unsafe.OriginSend().AmountOf("ugnot")

	alreadyTracked := audits.Has(cleanTarget)
	id := int64(nextAudit.Next())
	rec := &AuditRecord{
		ID:          id,
		TargetRealm: cleanTarget,
		AuditHash:   cleanHash,
		Score:       score,
		Badge:       cleanBadge,
		Summary:     cleanSummary,
		Auditor:     caller,
		StampUgnot:  int64(stampUgnot),
		Timestamp:   time.Now().Unix(),
	}
	audits.Set(cleanTarget, rec)
	if !alreadyTracked {
		auditOrder = append(auditOrder, cleanTarget)
	}
}

func TotalTokens() int  { return len(tokenOrder) }
func TotalAudits() int  { return len(auditOrder) }
func TokenSupply(symbol string) int64 { return mustGetToken(symbol).token.ReadonlyTeller().TotalSupply() }
func TokenBalanceOf(symbol string, owner address) int64 { return mustGetToken(symbol).token.ReadonlyTeller().BalanceOf(owner) }

func GetAuditSummary(targetRealm string) string {
	v := audits.Get(strings.TrimSpace(targetRealm))
	if v == nil {
		return "NOT_AUDITED"
	}
	r := v.(*AuditRecord)
	return ufmt.Sprintf("%s | score=%d/100 | hash=%s | auditor=%s", r.Badge, r.Score, r.AuditHash, r.Auditor.String())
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
			`{"name":%q,"symbol":%q,"decimals":%d,"supply":%d,"faucet":%d,"faucetHits":%d,"creator":%q,"createdAt":%d}`,
			inst.token.GetName(),
			inst.token.GetSymbol(),
			inst.token.GetDecimals(),
			inst.token.ReadonlyTeller().TotalSupply(),
			inst.faucet,
			inst.faucetHits,
			inst.creator.String(),
			inst.createdAt,
		))
	}
	tb.WriteString("]")

	var ab strings.Builder
	ab.WriteString("[")
	for i := len(auditOrder) - 1; i >= 0; i-- {
		key := auditOrder[i]
		v := audits.Get(key)
		if v == nil {
			continue
		}
		r := v.(*AuditRecord)
		if i < len(auditOrder)-1 {
			ab.WriteString(",")
		}
		ab.WriteString(ufmt.Sprintf(
			`{"id":%d,"targetRealm":%q,"auditHash":%q,"score":%d,"badge":%q,"summary":%q,"auditor":%q,"stampUgnot":%d,"timestamp":%d}`,
			r.ID, r.TargetRealm, r.AuditHash, r.Score, r.Badge, r.Summary, r.Auditor.String(), r.StampUgnot, r.Timestamp,
		))
	}
	ab.WriteString("]")

	return ufmt.Sprintf(`{"tokens":%s,"audits":%s}`, tb.String(), ab.String())
}

func Render(path string) string {
	clean := strings.TrimPrefix(strings.TrimSpace(path), "/")
	if strings.HasPrefix(clean, "audit/") {
		target := strings.TrimPrefix(clean, "audit/")
		v := audits.Get(target)
		if v == nil {
			return md.H1("Audit Not Found") + md.Paragraph("No on-chain audit attestation exists yet for: "+target)
		}
		r := v.(*AuditRecord)
		out := md.H1("GnoForge Security Certificate")
		out += md.BulletItem("Target Realm: " + md.Bold(r.TargetRealm))
		out += md.BulletItem(ufmt.Sprintf("Score: %s (%s)", md.Bold(ufmt.Sprintf("%d/100", r.Score)), r.Badge))
		out += md.BulletItem("SHA-256 Digest: `" + r.AuditHash + "`")
		out += md.BulletItem("Auditor: `" + r.Auditor.String() + "`")
		out += md.BulletItem(ufmt.Sprintf("Protocol Stamp: %d ugnot", r.StampUgnot))
		out += md.Paragraph(r.Summary)
		return out
	}

	out := md.H1("GnoForge AI — On-Chain Token Factory & Audit Registry")
	out += md.Paragraph(ufmt.Sprintf("Launched Tokens: **%d** | Audited Realms: **%d**", len(tokenOrder), len(auditOrder)))

	out += md.H2("Launched GRC20 Tokens")
	if len(tokenOrder) == 0 {
		out += md.Paragraph("_No tokens launched yet via GnoForge._")
	} else {
		for i := len(tokenOrder) - 1; i >= 0; i-- {
			sym := tokenOrder[i]
			inst := mustGetToken(sym)
			out += md.BulletItem(ufmt.Sprintf(
				"**%s ($%s)** — Supply: `%d` | Faucet: `%d` | Claims: `%d` | Creator: `%s`",
				inst.token.GetName(),
				inst.token.GetSymbol(),
				inst.token.ReadonlyTeller().TotalSupply(),
				inst.faucet,
				inst.faucetHits,
				inst.creator.String(),
			))
		}
	}

	out += md.H2("Verified Security Audit Attestations")
	if len(auditOrder) == 0 {
		out += md.Paragraph("_No on-chain audits stamped yet._")
	} else {
		for i := len(auditOrder) - 1; i >= 0; i-- {
			v := audits.Get(auditOrder[i])
			if v == nil {
				continue
			}
			r := v.(*AuditRecord)
			out += md.BulletItem(ufmt.Sprintf(
				"**%s** — **%d/100** (`%s`) | SHA-256: `%s` | Auditor: `%s`",
				r.TargetRealm, r.Score, r.Badge, r.AuditHash, r.Auditor.String(),
			))
		}
	}

	return out
}

func mustGetToken(symbol string) *tokenInstance {
	cleanSym := strings.ToUpper(strings.TrimSpace(symbol))
	v := instances.Get(cleanSym)
	if v == nil {
		panic("gnoforge: token does not exist: " + cleanSym)
	}
	return v.(*tokenInstance)
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
