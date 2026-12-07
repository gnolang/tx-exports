package standby

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	source "gno.land/r/g1fm2wevc76j5wtl05304ylukkhgkkzsp446egg4/standby_source"
)

const realmPath = "gno.land/r/g1fm2wevc76j5wtl05304ylukkhgkkzsp446egg4/standby"
const sourcePath = "gno.land/r/g1fm2wevc76j5wtl05304ylukkhgkkzsp446egg4/standby_source"
const maxAmount int64 = 1000000000000000

type position struct {
	owner  address
	amount int64
}
type deposit struct {
	id                                      string
	beneficiary                             address
	principal, releaseAt, revision          int64
	collected                               bool
	reserve, paid, rewardCredit, rewardPaid int64
	positions                               []position
}
type batch struct {
	id, laterID, firstID, secondID                                                   string
	firstAmount, secondAmount, firstCompensation, secondCompensation, fee, expiresAt int64
	mara, alice, bob                                                                 address
	laterRevision, firstRevision, secondRevision                                     int64
	authorized                                                                       [3]bool
	settled                                                                          bool
}

var feeRecipient = unsafe.OriginCaller()
var deposits []deposit
var batches []batch

func positive(n int64) {
	if n <= 0 || n > maxAmount {
		panic("amount out of bounds")
	}
}
func add(a, b int64) int64 {
	if a < 0 || b < 0 || a > 9223372036854775807-b {
		panic("amount overflow")
	}
	return a + b
}
func wallet(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("direct wallet call required")
	}
	return cur.Previous().Address()
}
func funding(cur realm, n int64) {
	positive(n)
	wallet(cur)
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != n {
		panic("exact funding required")
	}
}
func send(cur realm, to address, n int64) {
	if n == 0 {
		return
	}
	positive(n)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: n}})
}
func index(id string) int {
	for i, d := range deposits {
		if d.id == id {
			return i
		}
	}
	panic("unknown deposit")
}
func batchIndex(id string) int {
	for i, b := range batches {
		if b.id == id {
			return i
		}
	}
	panic("unknown batch")
}
func holding(d deposit, owner address) int64 {
	for _, p := range d.positions {
		if p.owner == owner {
			return p.amount
		}
	}
	return 0
}
func sole(d deposit) address {
	var owner address
	for _, p := range d.positions {
		if p.amount > 0 {
			if owner != "" {
				panic("complete original ownership required")
			}
			owner = p.owner
		}
	}
	if owner == "" {
		panic("no principal owner")
	}
	return owner
}
func move(di int, from, to address, n int64) {
	if holding(deposits[di], from) < n {
		panic("insufficient principal")
	}
	for i := range deposits[di].positions {
		if deposits[di].positions[i].owner == from {
			deposits[di].positions[i].amount -= n
		}
	}
	for i := range deposits[di].positions {
		if deposits[di].positions[i].owner == to {
			deposits[di].positions[i].amount = add(deposits[di].positions[i].amount, n)
			return
		}
	}
	deposits[di].positions = append(deposits[di].positions, position{to, n})
}
func Originate(cur realm, principal, releaseAt int64) string {
	beneficiary := wallet(cur)
	funding(cur, principal)
	if releaseAt <= time.Now().Unix() {
		panic("release must be future")
	}
	id := "deposit-" + strconv.Itoa(len(deposits)+1)
	send(cur, chain.PackageAddress(sourcePath), principal)
	source.Create(cross(cur), id, principal, releaseAt)
	deposits = append(deposits, deposit{id: id, beneficiary: beneficiary, principal: principal, releaseAt: releaseAt, revision: 1, positions: []position{{beneficiary, principal}}})
	return id
}
func Propose(cur realm, laterID, firstID, secondID string, firstAmount, secondAmount, firstCompensation, secondCompensation, fee, expiresAt int64) string {
	caller := wallet(cur)
	if laterID == firstID || laterID == secondID || firstID == secondID {
		panic("distinct deposits required")
	}
	positive(firstAmount)
	positive(secondAmount)
	positive(firstCompensation)
	positive(secondCompensation)
	positive(fee)
	total := add(firstAmount, secondAmount)
	positive(add(add(firstCompensation, secondCompensation), fee))
	l, f, s := deposits[index(laterID)], deposits[index(firstID)], deposits[index(secondID)]
	mara, alice, bob := sole(l), sole(f), sole(s)
	if caller != mara || mara == alice || mara == bob || alice == bob {
		panic("distinct owners and later payer required")
	}
	now := time.Now().Unix()
	if l.collected || f.collected || s.collected || now >= f.releaseAt || now >= s.releaseAt || l.releaseAt <= f.releaseAt || l.releaseAt <= s.releaseAt || expiresAt <= now || expiresAt >= f.releaseAt || expiresAt >= s.releaseAt {
		panic("invalid source or consent window")
	}
	if holding(l, mara) < total || holding(f, alice) < firstAmount || holding(s, bob) < secondAmount {
		panic("insufficient principal")
	}
	id := "batch-" + strconv.Itoa(len(batches)+1)
	batches = append(batches, batch{id: id, laterID: laterID, firstID: firstID, secondID: secondID, firstAmount: firstAmount, secondAmount: secondAmount, firstCompensation: firstCompensation, secondCompensation: secondCompensation, fee: fee, expiresAt: expiresAt, mara: mara, alice: alice, bob: bob, laterRevision: l.revision, firstRevision: f.revision, secondRevision: s.revision})
	return id
}
func participant(b batch, caller address) int {
	if caller == b.mara {
		return 0
	}
	if caller == b.alice {
		return 1
	}
	if caller == b.bob {
		return 2
	}
	panic("not a participant")
}
func validate(b batch) {
	if b.settled {
		panic("batch already settled")
	}
	now := time.Now().Unix()
	if now >= b.expiresAt {
		panic("batch expired")
	}
	l, f, s := deposits[index(b.laterID)], deposits[index(b.firstID)], deposits[index(b.secondID)]
	if l.revision != b.laterRevision || f.revision != b.firstRevision || s.revision != b.secondRevision {
		panic("source revision changed")
	}
	if l.collected || f.collected || s.collected || now >= f.releaseAt || now >= s.releaseAt {
		panic("exchange release window closed")
	}
	if holding(l, b.mara) < add(b.firstAmount, b.secondAmount) || holding(f, b.alice) < b.firstAmount || holding(s, b.bob) < b.secondAmount {
		panic("principal ownership changed")
	}
}
func Authorize(cur realm, batchID string) {
	caller := wallet(cur)
	i := batchIndex(batchID)
	b := batches[i]
	validate(b)
	p := participant(b, caller)
	batches[i].authorized[p] = true
}
func Revoke(cur realm, batchID string) {
	caller := wallet(cur)
	i := batchIndex(batchID)
	if batches[i].settled {
		panic("batch already settled")
	}
	p := participant(batches[i], caller)
	batches[i].authorized[p] = false
}
func Execute(cur realm, batchID string, exactFee int64) {
	caller := wallet(cur)
	i := batchIndex(batchID)
	b := batches[i]
	if caller != b.mara {
		panic("payer only")
	}
	validate(b)
	if exactFee != b.fee {
		panic("exact accepted fee required")
	}
	for _, authorized := range b.authorized {
		if !authorized {
			panic("complete authorization required")
		}
	}
	funding(cur, add(add(b.firstCompensation, b.secondCompensation), b.fee))
	l, f, s := index(b.laterID), index(b.firstID), index(b.secondID)
	move(f, b.alice, b.mara, b.firstAmount)
	move(s, b.bob, b.mara, b.secondAmount)
	move(l, b.mara, b.alice, b.firstAmount)
	move(l, b.mara, b.bob, b.secondAmount)
	deposits[l].revision++
	deposits[f].revision++
	deposits[s].revision++
	batches[i].settled = true
	batches[i].authorized = [3]bool{}
	send(cur, b.alice, b.firstCompensation)
	send(cur, b.bob, b.secondCompensation)
	send(cur, feeRecipient, b.fee)
}
func ClaimPrincipal(cur realm, depositIDs string) {
	caller := wallet(cur)
	ids := strings.Split(depositIDs, ",")
	if len(ids) == 0 || len(ids) > 20 {
		panic("invalid claim IDs")
	}
	// Validate every requested right before the first source collection or payout.
	for i, id := range ids {
		if id == "" {
			panic("empty claim ID")
		}
		for j := 0; j < i; j++ {
			if ids[j] == id {
				panic("duplicate claim ID")
			}
		}
		d := deposits[index(id)]
		if holding(d, caller) <= 0 {
			panic("no unpaid principal")
		}
		if time.Now().Unix() <= d.releaseAt {
			panic("source not mature")
		}
	}
	for _, id := range ids {
		di := index(id)
		d := deposits[di]
		if !d.collected {
			before := banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot")
			reward := source.Collect(cross(cur), id)
			after := banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot")
			if reward != d.principal/20 || after < before || after-before != add(d.principal, reward) {
				panic("source receipt mismatch")
			}
			deposits[di].collected = true
			deposits[di].reserve = d.principal
			deposits[di].rewardCredit = reward
		}
		amount := holding(deposits[di], caller)
		if amount > deposits[di].reserve {
			panic("source tagged reserve insufficient")
		}
		deposits[di].reserve -= amount
		deposits[di].paid = add(deposits[di].paid, amount)
		deposits[di].revision++
		for i := range deposits[di].positions {
			if deposits[di].positions[i].owner == caller {
				deposits[di].positions[i].amount = 0
			}
		}
		send(cur, caller, amount)
	}
}
func ClaimReward(cur realm, depositID string) {
	caller := wallet(cur)
	i := index(depositID)
	d := deposits[i]
	if caller != d.beneficiary {
		panic("original reward beneficiary only")
	}
	if !d.collected || d.rewardCredit <= 0 {
		panic("no funded reward credit")
	}
	deposits[i].rewardCredit = 0
	deposits[i].rewardPaid = add(d.rewardPaid, d.rewardCredit)
	send(cur, caller, d.rewardCredit)
}
func q(s string) string { return strconv.Quote(s) }
func n(v int64) string  { return q(strconv.FormatInt(v, 10)) }
func Render(path string) string {
	out := `{"schemaVersion":1,"feeRecipient":` + q(feeRecipient.String()) + `,"bankBalance":` + n(banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(realmPath), "ugnot")) + `,"deposits":[`
	for i, d := range deposits {
		if i > 0 {
			out += ","
		}
		out += `{"id":` + q(d.id) + `,"sourceId":` + q(d.id) + `,"beneficiary":` + q(d.beneficiary.String()) + `,"principal":` + n(d.principal) + `,"releaseAt":` + n(d.releaseAt) + `,"revision":` + n(d.revision) + `,"collected":` + strconv.FormatBool(d.collected) + `,"reserve":` + n(d.reserve) + `,"paid":` + n(d.paid) + `,"rewardCredit":` + n(d.rewardCredit) + `,"rewardPaid":` + n(d.rewardPaid) + `,"positions":[`
		comma := false
		for _, p := range d.positions {
			if p.amount <= 0 {
				continue
			}
			if comma {
				out += ","
			}
			comma = true
			out += `{"owner":` + q(p.owner.String()) + `,"amount":` + n(p.amount) + `}`
		}
		out += "]}"
	}
	out += `],"batches":[`
	for i, b := range batches {
		if i > 0 {
			out += ","
		}
		out += `{"id":` + q(b.id) + `,"laterId":` + q(b.laterID) + `,"firstId":` + q(b.firstID) + `,"secondId":` + q(b.secondID) + `,"firstAmount":` + n(b.firstAmount) + `,"secondAmount":` + n(b.secondAmount) + `,"firstCompensation":` + n(b.firstCompensation) + `,"secondCompensation":` + n(b.secondCompensation) + `,"fee":` + n(b.fee) + `,"expiresAt":` + n(b.expiresAt) + `,"mara":` + q(b.mara.String()) + `,"alice":` + q(b.alice.String()) + `,"bob":` + q(b.bob.String()) + `,"authorized":[`
		comma := false
		parties := [3]address{b.mara, b.alice, b.bob}
		for j, a := range b.authorized {
			if a {
				if comma {
					out += ","
				}
				comma = true
				out += q(parties[j].String())
			}
		}
		out += `],"settled":` + strconv.FormatBool(b.settled) + `}`
	}
	return out + "]}"
}
