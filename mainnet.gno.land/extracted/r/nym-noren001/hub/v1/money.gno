package hub

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/nym-noren001/noren/v3"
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
	// counted is "1" when this record added the fan to the page's supporter
	// count. On this first mainnet hub every new supporter is counted; the field
	// stays so a later hub can carry supporters exactly (ADR-44).
	counted := "0"
	if f, ok := getRecord(sKey, fanKey); ok {
		count, total, first = atoi64(f[0]), atoi64(f[1]), atoi64(f[2])
		if len(f) > 3 {
			counted = f[3]
		}
	} else {
		p.supporters++
		st.supports++
		counted = "1"
		setRecord("f/"+fanKey+"/", pageKey, []string{i64(now)})
	}
	setRecord(sKey, fanKey, []string{i64(count + 1), i64(total + amount), i64(first), counted})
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
	p.tips += amount
	st.totalSent += amount
	recordSupport(p, fan, amount, msg, "tip")
	chain.Emit("Tip", "page", p.owner.String(), "fan", fan.String(), "ugnot", i64(amount))
}

// currentGoal returns the page's latest goal, or nil.
func currentGoal(p *page) *goal {
	return p.current
}

// goalOf returns one of p's goals by number, or nil.
func goalOf(p *page, id int) *goal {
	if id < 1 || id > p.goalCount {
		return nil
	}
	if v := st.goals.Get(goalKey(p.owner.String(), id)); v != nil {
		return v.(*goal)
	}
	return nil
}

func findGoal(p *page, id int) *goal {
	g := goalOf(p, id)
	if g == nil {
		panic("no such goal")
	}
	return g
}

// held is what a goal still holds for its backers.
func held(g *goal) int64 {
	if g.state == goalWithdrawn {
		return 0
	}
	return g.raised - g.refunded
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
		// A goal whose backers still have pledges to take back stays listed
		// (GetPage Settling, and its refund line on the page) after this one opens.
		// The list keeps the newest MaxSettling; an older goal drops off the list
		// but stays refundable by its number (Refund, GetGoal, PledgeOf), so
		// backers who never come back cannot stop the owner opening goals.
		if held(g) > 0 {
			if len(p.settling) >= MaxSettling {
				p.settling = append([]int{}, p.settling[1:]...)
			}
			p.settling = append(p.settling, g.id)
		}
	}
	t := checkText(title, noren.MaxGoalLen, "goal")
	checkAmount(target)
	if blocks < MinGoalBlocks || blocks > MaxGoalBlocks {
		panic("a goal lasts between 100 and 3,600,000 blocks")
	}
	p.goalCount++
	g := &goal{id: p.goalCount, title: t, target: target, deadline: runtime.ChainHeight() + blocks, state: goalOpen}
	st.goals.Set(goalKey(p.owner.String(), g.id), g)
	p.current = g
	chain.Emit("GoalSet", "page", p.owner.String(), "goal", i64(int64(g.id)), "target", i64(target), "deadline", i64(g.deadline))
}

// Pledge holds the attached ugnot for goal goalID of page, which must be the
// page's open goal. Naming the goal means a pledge can never land on a goal
// the backer did not choose, even if the owner replaced it meanwhile.
func Pledge(cur realm, page address, goalID int, message string) {
	amount := receivedUgnot(0, cur)
	p := mustPage(page.String())
	fan := payerFor(0, cur, p)
	g := currentGoal(p)
	if g == nil || !acceptsPledges(g) {
		panic("this page has no open goal")
	}
	if g.id != goalID {
		panic("this goal is no longer the page's open goal; nothing was sent")
	}
	msg := checkOptionalText(message, noren.MaxMessageLen, "message")
	key := "q/" + p.owner.String() + "/" + i64(int64(g.id)) + "/"
	// The pledge record keeps the amount held and how many payments made it,
	// so a refund can take exactly those payments back out of the support record.
	had, payments := int64(0), int64(0)
	if f, ok := getRecord(key, fan.String()); ok {
		had = atoi64(f[0])
		if len(f) > 1 {
			payments = atoi64(f[1])
		}
	} else {
		g.backers++
	}
	setRecord(key, fan.String(), []string{i64(had + amount), i64(payments + 1)})
	if had+amount > g.largest {
		g.largest = had + amount
	}
	g.raised += amount
	st.totalHeld += amount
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
	st.totalHeld -= g.raised
	st.totalSent += g.raised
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
	payments := int64(1)
	if len(f) > 1 {
		payments = atoi64(f[1])
	}
	deleteRecord(key, fan.String()) // record the refund before paying
	g.refunded += amount
	st.totalHeld -= amount
	unrecordSupport(p, fan, amount, payments)
	if held(g) == 0 {
		settled(p, g.id)
	}
	pay(cur, fan, amount)
	chain.Emit("Refunded", "page", p.owner.String(), "fan", fan.String(), "goal", i64(int64(g.id)), "ugnot", i64(amount))
}

// unrecordSupport takes a refunded pledge back out of fan's support record. A
// fan who paid nothing else loses the record and the seal: support means money
// the page kept, so a pledge taken back gives no lasting perk or wall access.
func unrecordSupport(p *page, fan address, amount, payments int64) {
	pageKey, fanKey := p.owner.String(), fan.String()
	sKey := "s/" + pageKey + "/"
	f, ok := getRecord(sKey, fanKey)
	if !ok {
		return
	}
	count, total := atoi64(f[0])-payments, atoi64(f[1])-amount
	counted := len(f) > 3 && f[3] == "1"
	if count <= 0 || total <= 0 {
		deleteRecord(sKey, fanKey)
		deleteRecord("f/"+fanKey+"/", pageKey)
		if counted {
			p.supporters--
			st.supports--
		}
		return
	}
	rest := []string{i64(count), i64(total), f[2], "0"}
	if counted {
		rest[3] = "1"
	}
	setRecord(sKey, fanKey, rest)
}

// settled drops a fully refunded goal from the page's list of earlier goals
// still holding pledges.
func settled(p *page, id int) {
	for i, s := range p.settling {
		if s == id {
			p.settling = append(p.settling[:i:i], p.settling[i+1:]...)
			return
		}
	}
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
	st.totalSent += amount
	recordSupport(p, fan, amount, "", "unlock")
	chain.Emit("Unlock", "page", p.owner.String(), "fan", fan.String(), "link", id, "ugnot", i64(amount))
}
