// Package pledge pays when something becomes true. Coins are locked against a
// Kini claim and go to the payee once that claim is TRUE. If that does not
// happen in time, they go back.
//
// The claim decides, so read it first: who reports the fact behind it, and who
// wrote it. Its author can remove it, and then only a refund is left. Pledges
// are capped because this code is not audited.
package pledge

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/nym-kiniapp001/kini/v3"
)

const (
	denom       = "ugnot"
	Min   int64 = 100000
	Max   int64 = 10000000

	maxHours = 90 * 24
	pageSize = 20
)

const (
	locked   = "locked"
	released = "released"
	refunded = "refunded"
)

type pledge struct {
	id, article, claim int
	from, to           address
	amount             int64
	until              time.Time
	state              string
}

var pledges = bptree.NewBPTree32() // id -> *pledge

// Lock holds the coins sent with the call for to, until a claim that is not TRUE
// yet becomes TRUE, for at most hours.
func Lock(cur realm, to address, article, claim, hours int) int {
	runtime.AssertOriginCall() // elsewhere the coins sent may belong to somebody else
	return lock(cur, unsafe.OriginSend(), to, article, claim, hours)
}

func lock(cur realm, sent chain.Coins, to address, article, claim, hours int) int {
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount < Min || sent[0].Amount > Max {
		panic("send " + num(Min) + " to " + num(Max) + " ugnot and nothing else")
	}
	if !to.IsValid() {
		panic("the payee must be a valid address")
	}
	if hours < 1 || hours > maxHours {
		panic("lock for 1 to " + strconv.Itoa(maxHours) + " hours")
	}
	switch kini.Status(article, claim) {
	case "":
		panic("no such claim")
	case "TRUE":
		panic("the claim is already TRUE")
	}
	p := &pledge{
		id: pledges.Size() + 1, article: article, claim: claim, from: cur.Previous().Address(), to: to,
		amount: sent[0].Amount, until: time.Now().Add(time.Duration(hours) * time.Hour), state: locked,
	}
	pledges.Set(key(p.id), p)
	p.emit()
	return p.id
}

// Release pays the payee. Anyone may call it while the claim is TRUE and the
// time is not up.
func Release(cur realm, id int) {
	p := must(id)
	if !time.Now().Before(p.until) {
		panic("the time is up")
	}
	kini.Require(p.article, p.claim)
	p.close(cur, released, p.to)
}

// Refund returns the coins once the time is up. Anyone may call it.
func Refund(cur realm, id int) {
	p := must(id)
	if time.Now().Before(p.until) {
		panic("the time is not up")
	}
	p.close(cur, refunded, p.from)
}

// close changes the state before it pays, so nothing is paid twice.
func (p *pledge) close(cur realm, state string, to address) {
	p.state = state
	p.emit()
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{denom, p.amount}})
}

func (p *pledge) emit() {
	chain.Emit("Pledge", "id", strconv.Itoa(p.id), "state", p.state, "amount", num(p.amount))
}

func must(id int) *pledge {
	p, ok := pledges.Get(key(id)).(*pledge)
	if !ok {
		panic("no such pledge")
	}
	if p.state != locked {
		panic("the pledge is closed")
	}
	return p
}

// Render lists the pledges, newest first.
func Render(_ string) string {
	self := "/r/nym-kiniapp001/pledge/v3"
	out := "# Pledge\n\nLock coins against a [Kini](/r/nym-kiniapp001/kini/v3) claim. They are paid out once the claim is TRUE, or go back when the time is up.\n\n" +
		"The claim decides. Read who reports the fact behind it before you lock anything.\n\n" +
		"<gno-button href=\"" + self + "$help&func=Lock\" label=\"Lock coins\" />\n\n"
	if pledges.Size() == 0 {
		return out + "Nothing is locked yet.\n"
	}
	// ponytail: newest 20 only; page this when there are more.
	pledges.ReverseIterateByOffset(0, pageSize, func(_ string, v any) bool {
		p := v.(*pledge)
		n, status := strconv.Itoa(p.id), kini.Status(p.article, p.claim)
		if status == "" {
			status = "removed"
		}
		out += "### " + n + ". " + num(p.amount) + " ugnot, " + p.state + "\n\n" +
			"- Pays " + p.to.String() + " when [claim " + strconv.Itoa(p.article) + "." + strconv.Itoa(p.claim) + "](/r/nym-kiniapp001/kini/v3:a/" + strconv.Itoa(p.article) + ") is TRUE\n" +
			"- The claim now: **" + status + "**\n- From " + p.from.String() + ", until " + p.until.UTC().Format(time.RFC3339) + "\n"
		if p.state == locked {
			out += "- [Release](" + self + "$help&func=Release&id=" + n + ") or [refund](" + self + "$help&func=Refund&id=" + n + ")\n"
		}
		out += "\n"
		return false
	})
	return out
}

func key(id int) string { return seqid.ID(id).String() }

func num(n int64) string { return strconv.FormatInt(n, 10) }
