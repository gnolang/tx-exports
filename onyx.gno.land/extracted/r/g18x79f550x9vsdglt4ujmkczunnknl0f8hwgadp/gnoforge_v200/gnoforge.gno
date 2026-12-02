package gnoforge_v200

import (
	"chain"
	"chain/banker"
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
	token        *grc20.Token
	ledger       *grc20.PrivateLedger
	userTeller   grc20.Teller
	admin        *ownable.Ownable
	faucetAmount int64
	mintFee      int64
	creator      address
	createdAt    int64
	faucetHits   int64
	lastClaim    avl.Tree // address -> int64 (timestamp)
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

// LaunchToken creates a new GRC20 Loyalty Token with a daily Faucet and GNOT mint fee.
func LaunchToken(cur realm, name, symbol string, decimals int, initialMint, faucetAmount, mintFee int64) {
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
	if initialMint < 0 || faucetAmount < 0 || mintFee < 0 {
		panic("gnoforge: parameters must be non-negative")
	}
	if instances.Has(cleanSym) {
		panic("gnoforge: token symbol already exists")
	}

	token, ledger := grc20.NewToken(cleanName, cleanSym, decimals, nextTokenID.Next(), cur)
	userTeller := ledger.CallerTeller()

	if initialMint > 0 {
		checkErr(ledger.Mint(caller, initialMint))
	}

	inst := &tokenInstance{
		token:        token,
		ledger:       ledger,
		userTeller:   userTeller,
		admin:        ownable.NewWithAddress(caller),
		faucetAmount: faucetAmount,
		mintFee:      mintFee,
		creator:      caller,
		createdAt:    time.Now().Unix(),
	}
	instances.Set(cleanSym, inst)
	tokenOrder = append(tokenOrder, cleanSym)

	grc20reg.Register(cross(cur), token, "")
}

// FaucetClaim allows users to claim daily free tokens if the 24-hour cooldown has passed.
func FaucetClaim(cur realm, symbol string) {
	inst := mustGetToken(symbol)
	if inst.faucetAmount <= 0 {
		panic("gnoforge: faucet is disabled for this token")
	}
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	lastTimeVal := inst.lastClaim.Get(caller.String())
	if lastTimeVal != nil {
		lastTime := lastTimeVal.(int64)
		if now < lastTime+86400 {
			panic("gnoforge: faucet cooldown active (24 hours)")
		}
	}

	inst.lastClaim.Set(caller.String(), now)
	checkErr(inst.ledger.Mint(caller, inst.faucetAmount))
	inst.faucetHits++
}

// MintTokenWithFee allows anyone to mint tokens by paying the required GNOT fee.
func MintTokenWithFee(cur realm, symbol string, to address, amount int64) {
	inst := mustGetToken(symbol)
	if amount <= 0 {
		panic("gnoforge: mint amount must be positive")
	}
	if inst.mintFee > 0 {
		sent := unsafe.OriginSend().AmountOf("ugnot")
		if int64(sent) < inst.mintFee {
			panic("gnoforge: insufficient GNOT sent for mint fee")
		}
		bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bank.SendCoins(cur.Address(), inst.creator, chain.Coins{{"ugnot", inst.mintFee}})
	}
	checkErr(inst.ledger.Mint(to, amount))
}

func TransferToken(cur realm, symbol string, to address, amount int64) {
	inst := mustGetToken(symbol)
	caller := cur.Previous().Address()
	teller := inst.ledger.ImpersonateTeller(caller)
	checkErr(teller.Transfer(0, cur, to, amount))
}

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

func TotalTokens() int                             { return len(tokenOrder) }
func TotalAudits() int                             { return len(auditOrder) }
func TokenSupply(symbol string) int64              { return mustGetToken(symbol).token.ReadonlyTeller().TotalSupply() }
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
			`{"name":%q,"symbol":%q,"decimals":%d,"supply":%d,"faucet":%d,"mintFee":%d,"faucetHits":%d,"creator":%q,"createdAt":%d}`,
			inst.token.GetName(),
			inst.token.GetSymbol(),
			inst.token.GetDecimals(),
			inst.token.ReadonlyTeller().TotalSupply(),
			inst.faucetAmount,
			inst.mintFee,
			inst.faucetHits,
			inst.creator.String(),
			inst.createdAt,
		))
	}
	tb.WriteString("]")
	return ufmt.Sprintf(`{"tokens":%s}`, tb.String())
}

func Render(path string) string {
	out := md.H1("GnoForge Loyalty Token Studio")
	out += md.Paragraph(ufmt.Sprintf("Active Loyalty Tokens: **%d**", len(tokenOrder)))
	for i := len(tokenOrder) - 1; i >= 0; i-- {
		sym := tokenOrder[i]
		inst := mustGetToken(sym)
		out += md.BulletItem(ufmt.Sprintf(
			"**%s ($%s)** — Supply: `%d` | Daily Faucet: `%d` | Mint Fee: `%d ugnot` | Claims: `%d`",
			inst.token.GetName(),
			inst.token.GetSymbol(),
			inst.token.ReadonlyTeller().TotalSupply(),
			inst.faucetAmount,
			inst.mintFee,
			inst.faucetHits,
		))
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