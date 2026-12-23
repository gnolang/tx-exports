package idox_v2

import (
	"chain"
	"chain/banker"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

type DeFiPool struct {
	ID           uint64
	Title        string
	Category     string // "DAO_BOUNTY", "AI_TREASURY", "DEFI_CREDIT"
	Borrower     address
	TargetUgnot  int64
	FundedUgnot  int64
	YieldBps     int64
	RepaidUgnot  int64
	Active       bool
	Repaid       bool
	LenderShares *avl.Tree // addr -> int64 ugnot
	Claimed      *avl.Tree // addr -> bool
}

var (
	defiPools   = avl.NewTree()
	nextPoolSeq seqid.ID
)

func CreateDeFiPool(cur realm, title, category string, targetUgnot, yieldBps int64) uint64 {
	if policy.IsPaused() {
		panic("protocol is paused")
	}
	if strings.TrimSpace(title) == "" || targetUgnot <= 0 || yieldBps < 0 || yieldBps > 5000 {
		panic("invalid pool parameters")
	}
	id := uint64(nextPoolSeq.Next())
	p := &DeFiPool{
		ID: id, Title: title, Category: category,
		Borrower:     cur.Previous().Address(),
		TargetUgnot:  targetUgnot,
		YieldBps:     yieldBps,
		Active:       true,
		LenderShares: avl.NewTree(),
		Claimed:      avl.NewTree(),
	}
	defiPools.Set(seqid.ID(id).String(), p)
	return id
}

func getDeFiPool(id uint64) *DeFiPool {
	raw := defiPools.Get(seqid.ID(id).String())
	if raw == nil {
		panic("defi pool not found")
	}
	return raw.(*DeFiPool)
}

func FundDeFiPool(cur realm, poolID uint64, amount int64) {
	if policy.IsPaused() {
		panic("protocol is paused")
	}
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	p := getDeFiPool(poolID)
	if !p.Active || p.Repaid {
		panic("pool not open for funding")
	}
	if amount <= 0 || p.FundedUgnot+amount > p.TargetUgnot {
		panic("invalid funding amount or exceeds target")
	}
	ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	ob.SendCoins(cur.Address(), cur.Address(), chain.Coins{chain.NewCoin("ugnot", amount)})
	lender := cur.Previous().Address().String()
	prev := int64(0)
	if raw := p.LenderShares.Get(lender); raw != nil {
		prev = raw.(int64)
	}
	p.LenderShares.Set(lender, prev+amount)
	p.FundedUgnot += amount
}

func RepayDeFiPool(cur realm, poolID uint64, amount int64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	p := getDeFiPool(poolID)
	if p.Repaid || p.FundedUgnot == 0 {
		panic("pool cannot be repaid")
	}
	due := p.FundedUgnot + (p.FundedUgnot*p.YieldBps)/10000
	if amount < due {
		panic("insufficient repayment amount")
	}
	ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	ob.SendCoins(cur.Address(), cur.Address(), chain.Coins{chain.NewCoin("ugnot", amount)})
	p.RepaidUgnot = amount
	p.Repaid = true
	p.Active = false
}

func ClaimDeFiYield(cur realm, poolID uint64) int64 {
	if policy.IsPaused() {
		panic("protocol is paused")
	}
	p := getDeFiPool(poolID)
	if !p.Repaid {
		panic("pool not repaid yet")
	}
	caller := cur.Previous().Address()
	key := caller.String()
	if p.Claimed.Get(key) != nil {
		panic("already claimed")
	}
	raw := p.LenderShares.Get(key)
	if raw == nil {
		panic("no lender share found")
	}
	share := raw.(int64)
	payout := (p.RepaidUgnot * share) / p.FundedUgnot
	p.Claimed.Set(key, true)
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	rb.SendCoins(cur.Address(), caller, chain.Coins{chain.NewCoin("ugnot", payout)})
	return payout
}

func registerDeFiRoutes(router *mux.Router) {
	router.HandleFunc("defi", renderDeFiDashboard)
	router.HandleFunc("json/defi", renderJSONDeFiPools)
}

func renderDeFiDashboard(res *mux.ResponseWriter, req *mux.Request) {
	var sb strings.Builder
	sb.WriteString("# Idox DeFi-Lite: Pooled Milestone Credit & Yield\n\n")
	sb.WriteString("| Pool | Category | Target | Funded | Yield | Status |\n| :--- | :--- | :--- | :--- | :--- | :--- |\n")
	defiPools.Iterate("", "", func(key string, value any) bool {
		p := value.(*DeFiPool)
		st := "OPEN"
		if p.Repaid {
			st = "REPAID (CLAIMABLE)"
		}
		sb.WriteString(ufmt.Sprintf("| #%d %s | %s | %s | %s | %d bps | %s |\n",
			p.ID, p.Title, p.Category, formatGNOT(p.TargetUgnot), formatGNOT(p.FundedUgnot), p.YieldBps, st))
		return false
	})
	res.Write(sb.String())
}

func renderJSONDeFiPools(res *mux.ResponseWriter, req *mux.Request) {
	var items []string
	defiPools.Iterate("", "", func(key string, value any) bool {
		p := value.(*DeFiPool)
		items = append(items, ufmt.Sprintf(
			`{"id":%d,"title":"%s","category":"%s","borrower":"%s","targetUgnot":%d,"fundedUgnot":%d,"yieldBps":%d,"repaidUgnot":%d,"repaid":%t}`,
			p.ID, jsonEscape(p.Title), jsonEscape(p.Category), jsonEscape(p.Borrower.String()),
			p.TargetUgnot, p.FundedUgnot, p.YieldBps, p.RepaidUgnot, p.Repaid,
		))
		return false
	})
	res.Write(`{"pools":[` + strings.Join(items, ",") + `]}`)
}
