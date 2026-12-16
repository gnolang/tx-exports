package treasury

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strings"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

var (
	registeredTokens = avl.NewTree()
	registeredIDs    = avl.NewTree()
	outstanding      = avl.NewTree()
)

// TokenKey returns the canonical registry key for a GRC20 token: "t" followed by
// the first 24 lowercase hex characters of SHA-256(token.ID()).
func TokenKey(token *grc20.Token) string {
	if token == nil || token.ID() == "" {
		panic("expected a GRC20 token created with grc20.NewToken")
	}
	sum := sha256.Sum256([]byte(token.ID()))
	return "t" + hex.EncodeToString(sum[:12])
}

// RegisterToken binds a canonical key to a GRC20 ledger for the lifetime of the treasury.
// Only the realm that created the token (matching the unforgeable origin realm
// prefix in token.ID() set by grc20.NewToken) may register it, and key must equal TokenKey(token).
func RegisterToken(cur realm, key string, token *grc20.Token) {
	requireTreasury(cur)
	requireNoSend()
	budget.RequireAsset(budget.GRC20Prefix + key)
	if token == nil || token.ID() == "" {
		panic("expected a GRC20 token created with grc20.NewToken")
	}
	callerPath := cur.Previous().PkgPath()
	callerOrig, _, _ := chain.SplitPkgSubPath(callerPath)
	tokenOrig := tokenOriginRealm(token)
	if callerOrig == "" || tokenOrig == "" || callerOrig != tokenOrig {
		panic("only the token's creating realm can register it")
	}
	if key != TokenKey(token) {
		panic("token key must equal TokenKey(token)")
	}
	if registeredTokens.Has(key) {
		panic("token key already registered")
	}
	id := token.ID()
	if registeredIDs.Has(id) {
		panic("token already registered under another key")
	}
	registeredTokens.Set(key, token)
	registeredIDs.Set(id, key)
	chain.Emit("TokenRegistered", "key", key, "token", id)
}

// RegisterFromRegistry binds a token listed in gno.land/r/nt/grc20reg/v0 (for example
// "gno.land/r/gnoland/wugnot.wugnot") under its canonical TokenKey and returns that key.
// Anyone may call it: the registry only accepts a token from the realm that created it,
// and the key is derived from the token's unique ID, so it cannot be squatted. Calling it
// again for a registered token returns the same key.
func RegisterFromRegistry(cur realm, regKey string) string {
	requireTreasury(cur)
	requireNoSend()
	token := grc20reg.Get(regKey)
	if token == nil || token.ID() == "" {
		panic("token is not listed in grc20reg")
	}
	key := TokenKey(token)
	id := token.ID()
	if existing, ok := registeredIDs.Get(id).(string); ok {
		return existing
	}
	if registeredTokens.Has(key) {
		panic("token key already registered")
	}
	budget.RequireAsset(budget.GRC20Prefix + key)
	registeredTokens.Set(key, token)
	registeredIDs.Set(id, key)
	chain.Emit("TokenRegistered", "key", key, "token", id, "registry_key", regKey)
	return key
}

// tokenOriginRealm extracts the host realm package path from token.ID(), which
// grc20.NewToken formats as "<pkgPath>.<symbol>.<seqid>" using the creating
// realm's verified current frame. Neither symbol nor seqid contains '.'.
func tokenOriginRealm(token *grc20.Token) string {
	id := token.ID()
	lastDot := strings.LastIndexByte(id, '.')
	if lastDot <= 0 {
		return ""
	}
	prevDot := strings.LastIndexByte(id[:lastDot], '.')
	if prevDot <= 0 {
		return ""
	}
	if id[prevDot+1:lastDot] != token.GetSymbol() {
		return ""
	}
	orig, _, _ := chain.SplitPkgSubPath(id[:prevDot])
	return orig
}

func GetRegisteredToken(key string) *grc20.Token {
	token, _ := registeredTokens.Get(key).(*grc20.Token)
	return token
}

func isTokenAsset(asset string) bool {
	return strings.HasPrefix(asset, budget.GRC20Prefix)
}

func tokenForAsset(asset string) *grc20.Token {
	token := GetRegisteredToken(strings.TrimPrefix(asset, budget.GRC20Prefix))
	if token == nil {
		panic("GRC20 token is not registered")
	}
	return token
}

func Open(cur realm, programID int64) {
	p, actor, amount := attachedFunding(cur, programID, "", true)
	runtime.AssertOriginCall()
	p.previewFunding(p.general, amount)
	p.recordFunding(actor, "", amount, true)
}

func Fund(cur realm, programID int64, earmark string) {
	p, actor, amount := attachedFunding(cur, programID, earmark, false)
	runtime.AssertOriginCall()
	p.previewFunding(p.fundingBucket(earmark), amount)
	p.recordFunding(actor, earmark, amount, false)
}

func attachedFunding(cur realm, programID int64, earmark string, opening bool) (*program, address, int64) {
	requireTreasury(cur)
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("use a banker to fund native coins from another realm")
	}
	p := fundingProgram(programID, caller.Address(), opening)
	if !opening {
		p.fundingBucket(earmark)
	}
	if isTokenAsset(p.asset) {
		panic("use OpenToken or FundToken for a GRC20 program")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != p.asset || coins[0].Amount <= 0 {
		panic("attach a positive amount of " + p.asset + " only")
	}
	return p, caller.Address(), coins[0].Amount
}

func OpenFromBanker(cur realm, programID int64, fromBanker banker.Banker, amount int64) {
	fundFromBanker(cur, programID, "", fromBanker, amount, true)
}

func FundFromBanker(cur realm, programID int64, earmark string, fromBanker banker.Banker, amount int64) {
	fundFromBanker(cur, programID, earmark, fromBanker, amount, false)
}

func fundFromBanker(cur realm, programID int64, earmark string, fromBanker banker.Banker, amount int64, opening bool) {
	actor := fundingActor(cur)
	p := fundingProgram(programID, actor, opening)
	target := p.general
	if !opening {
		target = p.fundingBucket(earmark)
	}
	if isTokenAsset(p.asset) {
		panic("use OpenToken or FundToken for a GRC20 program")
	}
	if !banker.IsCanonical(fromBanker) {
		panic("funding requires a canonical banker")
	}
	requireFundingSource(actor, cur.Address(), amount)
	p.previewFunding(target, amount)
	fromBanker.SendCoins(actor, cur.Address(), chain.Coins{chain.NewCoin(p.asset, amount)})
	p.recordFunding(actor, earmark, amount, opening)
}

func OpenToken(cur realm, programID, amount int64) {
	fundToken(cur, programID, "", amount, true)
}

func FundToken(cur realm, programID int64, earmark string, amount int64) {
	fundToken(cur, programID, earmark, amount, false)
}

func fundToken(cur realm, programID int64, earmark string, amount int64, opening bool) {
	actor := fundingActor(cur)
	p := fundingProgram(programID, actor, opening)
	target := p.general
	if !opening {
		target = p.fundingBucket(earmark)
	}
	if !isTokenAsset(p.asset) {
		panic("program uses native coins")
	}
	requireFundingSource(actor, cur.Address(), amount)
	token := tokenForAsset(p.asset)
	p.previewFunding(target, amount)
	if err := token.RealmTeller(0, cur).TransferFrom(0, cur, actor, cur.Address(), amount); err != nil {
		panic("GRC20 funding failed: " + err.Error())
	}
	p.recordFunding(actor, earmark, amount, opening)
}

func fundingActor(cur realm) address {
	requireTreasury(cur)
	caller := cur.Previous()
	// A nested call transfers its own funds. The outer envelope was sent to its entry realm.
	if caller.IsUserCall() {
		requireNoSend()
	}
	return caller.Address()
}

func requireFundingSource(actor, destination address, amount int64) {
	budget.RequirePositive(amount)
	if actor == destination {
		panic("funding source must differ from the treasury")
	}
}

func fundingProgram(id int64, actor address, opening bool) *program {
	if !opening {
		p := mustProgram(id)
		if p.statusAt(runtime.ChainHeight()) != Active {
			panic("program is not accepting funds")
		}
		return p
	}
	p := sponsorProgram(id, actor)
	if p.status != Draft || len(p.policies) == 0 {
		panic("opening requires a draft with at least one policy")
	}
	for _, rule := range p.policies {
		if !rule.registered {
			panic("all policies must be registered before opening")
		}
	}
	return p
}

func (p *program) previewFunding(target *bucket, amount int64) {
	target.previewDeposit(amount)
	_ = budget.Add(assetOutstanding(p.asset), amount)
	agg := p.aggregateLedger()
	_ = budget.Add(agg.Funded, amount)
	_ = budget.Add(agg.Available, amount)
}

func (p *program) recordFunding(actor address, earmark string, amount int64, opening bool) {
	target := p.general
	if !opening {
		target = p.fundingBucket(earmark)
	}
	target.recordContribution(actor, amount)
	setOutstanding(p.asset, budget.Add(assetOutstanding(p.asset), amount))
	p.assertConserved()
	if opening {
		p.start = runtime.ChainHeight()
		p.issueEnd = budget.Add(p.start, p.issueBlocks)
		p.status = Active
		chain.Emit("ProgramOpened", "program", number(p.id), "sponsor", string(actor), "asset", p.asset,
			"amount", number(amount), "start", number(p.start), "issue_end", number(p.issueEnd))
		return
	}
	chain.Emit("ProgramFunded", "program", number(p.id), "sponsor", string(p.sponsor),
		"funder", string(actor), "asset", p.asset, "amount", number(amount), "earmark", earmark)
}

func (p *program) pay(cur realm, recipient address, amount int64) {
	if isTokenAsset(p.asset) {
		token := tokenForAsset(p.asset)
		if err := token.RealmTeller(0, cur).Transfer(0, cur, recipient, amount); err != nil {
			panic("GRC20 withdrawal failed: " + err.Error())
		}
		return
	}
	coins := chain.Coins{chain.NewCoin(p.asset, amount)}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), recipient, coins)
}

func assetOutstanding(asset string) int64 {
	amount, _ := outstanding.Get(asset).(int64)
	return amount
}

func setOutstanding(asset string, amount int64) {
	if amount == 0 {
		outstanding.Remove(asset)
		return
	}
	outstanding.Set(asset, amount)
}
