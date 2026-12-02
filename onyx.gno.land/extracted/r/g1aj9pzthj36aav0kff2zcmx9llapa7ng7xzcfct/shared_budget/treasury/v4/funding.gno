package treasury

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/g1aj9pzthj36aav0kff2zcmx9llapa7ng7xzcfct/shared_budget/budget/v3"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
)

var (
	registeredTokens = avl.NewTree()
	registeredIDs    = avl.NewTree()
	outstanding      = avl.NewTree()
)

// RegisterToken binds a key to a GRC20 ledger for the lifetime of the treasury.
func RegisterToken(cur realm, key string, token *grc20.Token) {
	callerAddress(cur)
	budget.RequireAsset(budget.GRC20Prefix + key)
	if token == nil || token.ID() == "" {
		panic("expected a GRC20 token created with grc20.NewToken")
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
	p, actor, amount := attachedFunding(cur, programID, true)
	runtime.AssertOriginCall()
	p.recordFunding(actor, amount, true)
}

func Fund(cur realm, programID int64) {
	p, actor, amount := attachedFunding(cur, programID, false)
	runtime.AssertOriginCall()
	p.recordFunding(actor, amount, false)
}

func attachedFunding(cur realm, programID int64, opening bool) (*program, address, int64) {
	requireTreasury(cur)
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("use a banker to fund native coins from another realm")
	}
	p := fundingProgram(programID, caller.Address(), opening)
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
	fundFromBanker(cur, programID, fromBanker, amount, true)
}

func FundFromBanker(cur realm, programID int64, fromBanker banker.Banker, amount int64) {
	fundFromBanker(cur, programID, fromBanker, amount, false)
}

func fundFromBanker(cur realm, programID int64, fromBanker banker.Banker, amount int64, opening bool) {
	actor := fundingActor(cur)
	p := fundingProgram(programID, actor, opening)
	if isTokenAsset(p.asset) {
		panic("use OpenToken or FundToken for a GRC20 program")
	}
	if !banker.IsCanonical(fromBanker) {
		panic("funding requires a canonical banker")
	}
	requireFundingSource(actor, cur.Address(), amount)
	fromBanker.SendCoins(actor, cur.Address(), chain.Coins{chain.NewCoin(p.asset, amount)})
	p.recordFunding(actor, amount, opening)
}

func OpenToken(cur realm, programID, amount int64) {
	fundToken(cur, programID, amount, true)
}

func FundToken(cur realm, programID, amount int64) {
	fundToken(cur, programID, amount, false)
}

func fundToken(cur realm, programID, amount int64, opening bool) {
	actor := fundingActor(cur)
	p := fundingProgram(programID, actor, opening)
	if !isTokenAsset(p.asset) {
		panic("program uses native coins")
	}
	requireFundingSource(actor, cur.Address(), amount)
	token := tokenForAsset(p.asset)
	if err := token.RealmTeller(0, cur).TransferFrom(0, cur, actor, cur.Address(), amount); err != nil {
		panic("GRC20 funding failed: " + err.Error())
	}
	p.recordFunding(actor, amount, opening)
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

func (p *program) recordFunding(actor address, amount int64, opening bool) {
	p.ledger = p.ledger.Fund(amount)
	setOutstanding(p.asset, budget.Add(assetOutstanding(p.asset), amount))
	if opening {
		p.start = runtime.ChainHeight()
		p.issueEnd = budget.Add(p.start, p.issueBlocks)
		p.status = Active
		chain.Emit("ProgramOpened", "program", number(p.id), "sponsor", string(actor), "asset", p.asset,
			"amount", number(amount), "start", number(p.start), "issue_end", number(p.issueEnd))
		return
	}
	chain.Emit("ProgramFunded", "program", number(p.id), "sponsor", string(p.sponsor),
		"funder", string(actor), "asset", p.asset, "amount", number(amount))
}

func (p *program) pay(cur realm, payment *claim) {
	if isTokenAsset(p.asset) {
		token := tokenForAsset(p.asset)
		if err := token.RealmTeller(0, cur).Transfer(0, cur, payment.recipient, payment.amount); err != nil {
			panic("GRC20 withdrawal failed: " + err.Error())
		}
		return
	}
	coins := chain.Coins{chain.NewCoin(p.asset, payment.amount)}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), payment.recipient, coins)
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
