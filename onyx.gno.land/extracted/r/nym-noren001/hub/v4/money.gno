package hub

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/nym-noren001/noren/v2"
)

// receivedUgnot returns the ugnot attached to this call, after checking that
// a wallet called directly and attached ugnot only. A realm or a MsgRun script
// in between could otherwise spend the attached coins on the caller's behalf.
func receivedUgnot(_ int, rlm realm) int64 {
	if !rlm.IsCurrent() {
		panic("invalid realm")
	}
	if !rlm.Previous().IsUserCall() {
		panic("payments must come straight from a wallet")
	}
	sent := unsafe.OriginSend()
	amount := sent.AmountOf("ugnot")
	if len(sent) != 1 || amount <= 0 {
		panic("attach ugnot, and only ugnot")
	}
	checkAmount(amount)
	return amount
}

// refuseCoins makes an entrypoint that takes no payment refuse attached coins,
// which would otherwise stay in the hub with no way out. Coins reach the hub
// only when a wallet calls it directly; otherwise they stay with the caller.
func refuseCoins(_ int, rlm realm) {
	if !rlm.IsCurrent() {
		panic("invalid realm")
	}
	if rlm.Previous().IsUserCall() && len(unsafe.OriginSend()) != 0 {
		panic("this action takes no coins; send it again without any")
	}
}

func pay(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{"ugnot", amount}})
}

// recordSupport counts a fan's payment toward a page: the supporter record,
// the fan's seal for the page, and the page's recent list.
func recordSupport(p *page, fan address, amount int64, msg, kind string) {
	pageKey, fanKey := p.owner.String(), fan.String()
	now := runtime.ChainHeight()
	sKey := "s/" + pageKey + "/"
	count, total, first := int64(0), int64(0), now
	if f, ok := getRecord(sKey, fanKey); ok {
		count, total, first = atoi64(f[0]), atoi64(f[1]), atoi64(f[2])
	} else {
		p.supporters++
		setRecord("f/"+fanKey+"/", pageKey, []string{i64(now)})
	}
	setRecord(sKey, fanKey, []string{i64(count + 1), i64(total + amount), i64(first)})
	pushRecent(p, recent{fan: fan, ugnot: amount, msg: msg, at: now, kind: kind})
}

func payerFor(_ int, rlm realm, p *page) address {
	fan := callerOf(0, rlm)
	if fan == p.owner {
		panic("you cannot pay your own page")
	}
	return fan
}

// Tip sends the attached ugnot to page's owner now, with an optional public
// message, and makes the caller a supporter of the page.
func Tip(cur realm, page address, message string) {
	amount := receivedUgnot(0, cur)
	p := mustPage(page.String())
	fan := payerFor(0, cur, p)
	msg := checkOptionalText(message, noren.MaxMessageLen, "message")
	pay(cur, p.owner, amount)
	p.tipped += amount
	recordSupport(p, fan, amount, msg, "tip")
	chain.Emit("Tip", "page", p.owner.String(), "fan", fan.String(), "ugnot", i64(amount))
}

// currentGoal returns the page's latest goal, or nil.
func currentGoal(p *page) *goal {
	if len(p.goals) == 0 {
		return nil
	}
	return p.goals[len(p.goals)-1]
}

func findGoal(p *page, id int) *goal {
	if id < 1 || id > len(p.goals) {
		panic("no such goal")
	}
	return p.goals[id-1]
}

// goalStatus is open, succeeded, failed, withdrawn, cancelled or unclaimed:
// a goal that reached its target and was not withdrawn within
// WithdrawGraceBlocks of its deadline, whose backers can then take their
// pledges back.
func goalStatus(g *goal) string {
	switch {
	case g.state != goalOpen:
		return g.state
	case g.raised >= g.target && runtime.ChainHeight() > g.deadline+WithdrawGraceBlocks:
		return "unclaimed"
	case g.raised >= g.target:
		return "succeeded"
	case runtime.ChainHeight() > g.deadline:
		return "failed"
	}
	return goalOpen
}

// acceptsPledges is true until the deadline, including after the target is
// reached (a goal can be overfunded), until the owner withdraws or cancels it.
func acceptsPledges(g *goal) bool {
	return g.state == goalOpen && runtime.ChainHeight() <= g.deadline
}

// SetGoal opens an all-or-nothing goal on the caller's page: target ugnot by
// blocks from now. If the goal reaches its target the owner withdraws it; if
// it misses, every backer can take their pledge back.
func SetGoal(cur realm, title string, target, blocks int64) {
	refuseCoins(0, cur)
	if st.frozen {
		panic("this version of the hub takes no new goals; use the newer one")
	}
	p := mustPage(callerOf(0, cur).String())
	if g := currentGoal(p); g != nil {
		if s := goalStatus(g); s == goalOpen || s == "succeeded" {
			panic("finish the current goal first")
		}
	}
	t := checkText(title, noren.MaxGoalLen, "goal")
	checkAmount(target)
	if blocks < MinGoalBlocks || blocks > MaxGoalBlocks {
		panic("a goal lasts between 100 and 3,600,000 blocks")
	}
	g := &goal{id: len(p.goals) + 1, title: t, target: target, deadline: runtime.ChainHeight() + blocks, state: goalOpen}
	p.goals = append(p.goals, g)
	chain.Emit("GoalSet", "page", p.owner.String(), "goal", i64(int64(g.id)), "target", i64(target), "deadline", i64(g.deadline))
}

// Pledge holds the attached ugnot for page's open goal.
func Pledge(cur realm, page address, message string) {
	amount := receivedUgnot(0, cur)
	p := mustPage(page.String())
	fan := payerFor(0, cur, p)
	g := currentGoal(p)
	if g == nil || !acceptsPledges(g) {
		panic("this page has no open goal")
	}
	msg := checkOptionalText(message, noren.MaxMessageLen, "message")
	key := "q/" + p.owner.String() + "/" + i64(int64(g.id)) + "/"
	held := int64(0)
	if f, ok := getRecord(key, fan.String()); ok {
		held = atoi64(f[0])
	} else {
		g.backers++
	}
	setRecord(key, fan.String(), []string{i64(held + amount)})
	if held+amount > g.largest {
		g.largest = held + amount
	}
	g.raised += amount
	recordSupport(p, fan, amount, msg, "pledge")
	chain.Emit("Pledge", "page", p.owner.String(), "fan", fan.String(), "goal", i64(int64(g.id)), "ugnot", i64(amount))
}

// CancelGoal closes the caller's open goal before its deadline. Backers can
// then take their pledges back.
func CancelGoal(cur realm) {
	refuseCoins(0, cur)
	p := mustPage(callerOf(0, cur).String())
	g := currentGoal(p)
	if g == nil || goalStatus(g) != goalOpen {
		panic("there is no open goal to cancel")
	}
	g.state = goalCancelled
	chain.Emit("GoalCancelled", "page", p.owner.String(), "goal", i64(int64(g.id)))
}

// Withdraw pays the caller everything pledged to their goal once it has
// reached its target. It can be called once per goal.
func Withdraw(cur realm) {
	refuseCoins(0, cur)
	p := mustPage(callerOf(0, cur).String())
	g := currentGoal(p)
	if g == nil || goalStatus(g) != "succeeded" {
		panic("the goal has not reached its target")
	}
	g.state = goalWithdrawn
	p.withdrawn += g.raised
	pay(cur, p.owner, g.raised)
	chain.Emit("GoalWithdrawn", "page", p.owner.String(), "goal", i64(int64(g.id)), "ugnot", i64(g.raised))
}

// Refund pays the caller back their pledge to a goal that missed its target,
// was cancelled, or was never withdrawn (unclaimed). It can be called once per
// goal.
func Refund(cur realm, page address, goalID int) {
	refuseCoins(0, cur)
	p := mustPage(page.String())
	g := findGoal(p, goalID)
	if s := goalStatus(g); s != "failed" && s != goalCancelled && s != "unclaimed" {
		panic("refunds open only when a goal is missed, cancelled or never withdrawn")
	}
	fan := callerOf(0, cur)
	key := "q/" + p.owner.String() + "/" + i64(int64(g.id)) + "/"
	f, ok := getRecord(key, fan.String())
	if !ok {
		panic("you have nothing to take back from this goal")
	}
	amount := atoi64(f[0])
	deleteRecord(key, fan.String()) // record the refund before paying
	g.refunded += amount
	pay(cur, fan, amount)
	chain.Emit("Refunded", "page", p.owner.String(), "fan", fan.String(), "goal", i64(int64(g.id)), "ugnot", i64(amount))
}

func findPaidLink(p *page, id string) int {
	for i, l := range p.paidLinks {
		if l.id == id {
			return i
		}
	}
	return -1
}

// SetPaidLink adds or edits a paid link on the caller's page. The link's URL is
// never stored on chain: secretHash is the hex SHA-256 the Noren unlock service
// uses to find it, computed over a secret salt, the link id and the URL, so a
// guessed URL cannot be confirmed from the chain. The service only reveals the
// link to a wallet that unlocked it. Editing a link keeps its unlocks;
// removing it and adding the same id again starts a new link nobody has
// unlocked.
func SetPaidLink(cur realm, id, label string, price int64, secretHash string) {
	refuseCoins(0, cur)
	p := mustPage(callerOf(0, cur).String())
	if !isSlug(id, 24) {
		panic("a paid link id uses a-z, 0-9 and -, up to 24 characters")
	}
	l := checkText(label, noren.MaxLabelLen, "label")
	checkAmount(price)
	if len(secretHash) != 64 || strings.Trim(secretHash, "0123456789abcdef") != "" {
		panic("secretHash must be 64 lowercase hex characters")
	}
	if i := findPaidLink(p, id); i >= 0 {
		p.paidLinks[i].label, p.paidLinks[i].price, p.paidLinks[i].secretHash = l, price, secretHash
	} else {
		if st.frozen {
			panic("this version of the hub takes no new paid links; use the newer one")
		}
		if len(p.paidLinks) >= noren.MaxPaidLinks {
			panic("a page holds at most 10 paid links")
		}
		p.linkSeq++
		p.paidLinks = append(p.paidLinks, paidLink{id: id, seq: p.linkSeq, label: l, price: price, secretHash: secretHash})
	}
	chain.Emit("PaidLinkSet", "page", p.owner.String(), "link", id)
}

// RemovePaidLink removes a paid link from the caller's page.
func RemovePaidLink(cur realm, id string) {
	refuseCoins(0, cur)
	p := mustPage(callerOf(0, cur).String())
	i := findPaidLink(p, id)
	if i < 0 {
		panic("no such paid link")
	}
	p.paidLinks = append(p.paidLinks[:i:i], p.paidLinks[i+1:]...)
	chain.Emit("PaidLinkRemoved", "page", p.owner.String(), "link", id)
}

func unlockPrefix(p *page, l paidLink) string {
	return "u/" + p.owner.String() + "/" + l.id + "/" + i64(int64(l.seq)) + "/"
}

// Unlock pays a paid link's exact price to the page's owner and records that
// the caller unlocked it. A wallet pays once per link. secretHash is the
// link's hash as the buyer saw it: if the owner changed the link since (a new
// URL means a new hash), the unlock is refused instead of paying for a link
// the buyer did not choose.
func Unlock(cur realm, page address, id, secretHash string) {
	amount := receivedUgnot(0, cur)
	p := mustPage(page.String())
	fan := payerFor(0, cur, p)
	i := findPaidLink(p, id)
	if i < 0 {
		panic("no such paid link")
	}
	if p.paidLinks[i].secretHash != secretHash {
		panic("this paid link changed since you opened it; reload the page")
	}
	if amount != p.paidLinks[i].price {
		panic("attach exactly the link's price")
	}
	key := unlockPrefix(p, p.paidLinks[i])
	if _, ok := getRecord(key, fan.String()); ok {
		panic("you have already unlocked this link")
	}
	setRecord(key, fan.String(), []string{i64(runtime.ChainHeight())})
	p.paidLinks[i].unlocks++
	pay(cur, p.owner, amount)
	p.tipped += amount
	recordSupport(p, fan, amount, "", "unlock")
	chain.Emit("Unlock", "page", p.owner.String(), "fan", fan.String(), "link", id, "ugnot", i64(amount))
}
