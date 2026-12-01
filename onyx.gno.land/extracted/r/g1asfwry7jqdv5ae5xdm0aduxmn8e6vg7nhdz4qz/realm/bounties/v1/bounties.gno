package bounties

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/access/v1"
	"gno.land/p/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/escrow/v1"
	"gno.land/r/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/project/v1"
)

type work struct {
	phase       string
	recipient   address
	disputedAt  int64
	submissions map[address]string
	addresses   []address
}

type bounty struct {
	id          string
	projectID   string
	title       string
	terms       string
	funder      address
	arbiter     address
	amount      int64
	locked      int64
	paid        int64
	refunded    int64
	deadline    int64
	milestones  []work
}

var bounties = make(map[string]*bounty)
var ids []string

func signer(cur realm, funding bool) address {
	if !cur.Previous().IsUserCall() {
		panic("call from a wallet directly")
	}
	if !funding && len(unsafe.OriginSend()) > 0 {
		panic("this operation accepts no funds")
	}
	return cur.Previous().Address()
}

func Fund(cur realm, projectID string, id string, title string, terms string, deadline int64, count int, arbitrator string) {
	actor := signer(cur, true)
	if !project.HasRole(projectID, actor, access.Maintainer) {
		panic("only project maintainers can fund bounties")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || !escrow.ValidTerms(sent[0].Amount, count, time.Now().Unix(), deadline) {
		panic("invalid GNOT amount, milestone count, or deadline")
	}
	if !access.ID(id) || !access.Text(title, 100) || strings.TrimSpace(title) == "" || !access.Digest(terms) || bounties[id] != nil {
		panic("invalid or duplicate bounty")
	}
	arbiter := address(arbitrator)
	if arbitrator != "" && (!arbiter.IsValid() || arbiter == actor) {
		panic("choose a separate valid arbitrator")
	}
	b := &bounty{
		id: id, projectID: projectID, title: title, terms: terms, funder: actor, arbiter: arbiter,
		amount: sent[0].Amount, locked: sent[0].Amount, deadline: deadline, milestones: make([]work, count),
	}
	for i := range b.milestones {
		b.milestones[i] = work{phase: "open", submissions: make(map[address]string)}
	}
	bounties[id] = b
	ids = append(ids, id)
	chain.Emit("BountyFunded", "project", projectID, "bounty", id, "ugnot", strconv.FormatInt(b.amount, 10))
}

func load(id string, milestone int) (*bounty, *work) {
	b := bounties[id]
	if b == nil || milestone < 1 || milestone > len(b.milestones) {
		panic("bounty or milestone does not exist")
	}
	return b, &b.milestones[milestone-1]
}

func reviewer(b *bounty, actor address) bool {
	return actor == b.funder || (actor != b.arbiter && project.HasRole(b.projectID, actor, access.Reviewer))
}

func Submit(cur realm, id string, milestone int, evidence string) {
	actor := signer(cur, false)
	b, m := load(id, milestone)
	if m.phase != "open" || time.Now().Unix() >= b.deadline || !access.Digest(evidence) ||
		reviewer(b, actor) || actor == b.arbiter {
		panic("submission is closed or contributor is ineligible")
	}
	if m.submissions[actor] == "" {
		m.addresses = append(m.addresses, actor)
	}
	m.submissions[actor] = evidence
	chain.Emit("BountySubmitted", "bounty", id, "milestone", strconv.Itoa(milestone), "contributor", string(actor), "evidence", evidence)
}

func Approve(cur realm, id string, milestone int, contributor address) {
	actor := signer(cur, false)
	b, m := load(id, milestone)
	if !reviewer(b, actor) || reviewer(b, contributor) || actor == contributor || m.phase != "open" ||
		m.submissions[contributor] == "" || time.Now().Unix() >= b.deadline + escrow.ReviewWindow {
		panic("review is closed or approval is unauthorized")
	}
	settle(cur, b, m, milestone, contributor, escrow.Share(b.amount, len(b.milestones), milestone))
}

func OpenDispute(cur realm, id string, milestone int, contributor address, evidence string) {
	actor := signer(cur, false)
	b, m := load(id, milestone)
	if b.arbiter == "" || !access.Digest(evidence) || m.phase != "open" ||
		time.Now().Unix() >= b.deadline + escrow.ReviewWindow ||
		m.submissions[contributor] == "" || (actor != b.funder && actor != contributor) {
		panic("dispute is unavailable")
	}
	m.phase = "disputed"
	m.recipient = contributor
	m.disputedAt = time.Now().Unix()
	chain.Emit("BountyDisputed", "bounty", id, "milestone", strconv.Itoa(milestone), "evidence", evidence)
}

func Resolve(cur realm, id string, milestone int, payout int64, decision string) {
	actor := signer(cur, false)
	b, m := load(id, milestone)
	if actor != b.arbiter || m.phase != "disputed" || payout < 0 || payout > escrow.Share(b.amount, len(b.milestones), milestone) ||
		time.Now().Unix() >= m.disputedAt + escrow.DisputeWindow || !access.Digest(decision) {
		panic("invalid or unauthorized dispute resolution")
	}
	settle(cur, b, m, milestone, m.recipient, payout)
	chain.Emit("BountyDisputeResolved", "bounty", id, "milestone", strconv.Itoa(milestone), "decision", decision)
}

func Refund(cur realm, id string, milestone int) {
	actor := signer(cur, false)
	b, m := load(id, milestone)
	now := time.Now().Unix()
	if actor != b.funder || !(m.phase == "open" && now >= b.deadline + escrow.ReviewWindow ||
		m.phase == "disputed" && now >= m.disputedAt + escrow.DisputeWindow) {
		panic("refund is not available")
	}
	settle(cur, b, m, milestone, "", 0)
}

func settle(cur realm, b *bounty, m *work, milestone int, recipient address, payout int64) {
	share := escrow.Share(b.amount, len(b.milestones), milestone)
	refund := share - payout
	b.locked -= share
	b.paid += payout
	b.refunded += refund
	if payout == 0 {
		m.phase = "refunded"
	} else {
		m.phase = "paid"
	}
	m.recipient = recipient
	vault := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if payout > 0 {
		vault.SendCoins(cur.Address(), recipient, chain.NewCoins(chain.NewCoin("ugnot", payout)))
	}
	if refund > 0 {
		vault.SendCoins(cur.Address(), b.funder, chain.NewCoins(chain.NewCoin("ugnot", refund)))
	}
	chain.Emit("BountySettled", "bounty", b.id, "milestone", strconv.Itoa(milestone),
		"recipient", string(recipient), "payout", strconv.FormatInt(payout, 10), "refund", strconv.FormatInt(refund, 10))
}

func encode(b *bounty) string {
	milestones := make([]string, 0, len(b.milestones))
	for _, m := range b.milestones {
		milestones = append(milestones, strconv.Quote(m.phase))
	}
	return `{"id":` + strconv.Quote(b.id) + `,"project":` + strconv.Quote(b.projectID) + `,"title":` + strconv.Quote(b.title) +
		`,"terms":` + strconv.Quote(b.terms) + `,"funder":` + strconv.Quote(string(b.funder)) +
		`,"arbiter":` + strconv.Quote(string(b.arbiter)) + `,"amount":` + strconv.FormatInt(b.amount, 10) +
		`,"locked":` + strconv.FormatInt(b.locked, 10) + `,"paid":` + strconv.FormatInt(b.paid, 10) +
		`,"refunded":` + strconv.FormatInt(b.refunded, 10) + `,"deadline":` + strconv.FormatInt(b.deadline, 10) +
		`,"milestones":[` + strings.Join(milestones, ",") + "]}"
}

func Read(id string) string {
	if b := bounties[id]; b != nil {
		return encode(b)
	}
	return "null"
}

func List(offset int) string {
	if offset < 0 {
		panic("invalid offset")
	}
	entries := make([]string, 0, 20)
	for i := len(ids)-1-offset; i >= 0 && len(entries) < 20; i-- {
		entries = append(entries, encode(bounties[ids[i]]))
	}
	return "[" + strings.Join(entries, ",") + "]"
}

func Submissions(id string, milestone int, offset int) string {
	_, m := load(id, milestone)
	if offset < 0 {
		panic("invalid offset")
	}
	entries := make([]string, 0, 20)
	for i := len(m.addresses)-1-offset; i >= 0 && len(entries) < 20; i-- {
		a := m.addresses[i]
		entries = append(entries, `{"contributor":` + strconv.Quote(string(a)) + `,"evidence":` + strconv.Quote(m.submissions[a]) + "}")
	}
	return "[" + strings.Join(entries, ",") + "]"
}

func Render(id string) string {
	b := bounties[id]
	if b == nil {
		return "# Realm Bounties\n\nExplore funded work in the Realm console."
	}
	return "# Realm Bounty\n\nBounty: " + b.id + "\n\nProject: " + b.projectID +
		"\n\nLocked: " + strconv.FormatInt(b.locked, 10) + " ugnot" +
		"\n\nTerms SHA-256: " + b.terms
}
