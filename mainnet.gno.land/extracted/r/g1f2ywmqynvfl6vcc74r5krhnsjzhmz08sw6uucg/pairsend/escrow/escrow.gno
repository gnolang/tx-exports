package escrow

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/ed25519"
	"encoding/hex"
	"strconv"
)

type payment struct {
	from, to address
	amount, cutoff int64
	key, status string
	via int
}

var payments = make(map[int]*payment)
var used = make(map[string]int)
var sizes = make(map[address]int)
var history = make(map[string]int)

func indexPayment(owner address, id int) {
	sizes[owner]++
	history[string(owner)+":"+strconv.Itoa(sizes[owner])] = id
}
var count int

func num(n int64) string { return strconv.FormatInt(n, 10) }

func canonical(parts ...string) string {
	out := ""
	for _, s := range parts {
		out += strconv.Itoa(len(s)) + ":" + s
	}
	return out
}

func expired(h, cutoff int64) bool { return h >= cutoff }

// A previous paid record serves as a fixed recipient reference. Repeated
// payments still require a fresh ticket and a new recipient signature.
func Lock(cur realm, destination string, ticket string, blocks int64, via int) {
	runtime.AssertOriginCall()
	sender := cur.Previous().Address()
	to := address(destination)
	if !to.IsValid() || to == sender || to == cur.Address() {
		panic("invalid destination")
	}
	if blocks < 3 || blocks > 86400 {
		panic("invalid duration")
	}
	if via != 0 {
		ref := payments[via]
		if ref == nil || ref.status != "paid" || ref.from != sender || ref.to != to {
			panic("route mismatch")
		}
	}
	funds := unsafe.OriginSend()
	if len(funds) != 1 || funds[0].Denom != "ugnot" || funds[0].Amount <= 0 {
		panic("expected positive ugnot")
	}
	if len(ticket) != 64 {
		panic("invalid ticket")
	}
	key, err := hex.DecodeString(ticket)
	if err != nil || hex.EncodeToString(key) != ticket {
		panic("invalid ticket")
	}
	// Scope uniqueness to sender so a copied public key cannot reserve
	// another wallet's ticket. Signatures bind the actual transfer and payer.
	index := string(sender) + ticket
	if used[index] != 0 {
		panic("ticket reused")
	}
	count++
	used[index] = count
	indexPayment(sender, count)
	indexPayment(to, count)
	payments[count] = &payment{sender, to, funds[0].Amount, runtime.ChainHeight()+blocks, ticket, "locked", via}
}

func pending(id int) *payment {
	if len(unsafe.OriginSend()) != 0 {
		panic("unexpected deposit")
	}
	p := payments[id]
	if p == nil {
		panic("unknown payment")
	}
	if p.status != "locked" {
		panic("already settled")
	}
	return p
}

func Claim(cur realm, id int, proof string) {
	runtime.AssertOriginCall()
	p := pending(id)
	if expired(runtime.ChainHeight(), p.cutoff) {
		panic("claim expired")
	}
	caller := cur.Previous().Address()
	if caller != p.to {
		panic("wallet mismatch")
	}
	if len(proof) != 128 {
		panic("ticket mismatch")
	}
	sig, err := hex.DecodeString(proof)
	key, _ := hex.DecodeString(p.key)
	msg := canonical("pairsend-claim-v1", runtime.ChainID(), cur.PkgPath(), strconv.Itoa(id),
		string(p.from), string(caller), num(p.amount), "ugnot", num(p.cutoff), p.key, strconv.Itoa(p.via))
	if err != nil || !ed25519.Verify(key, []byte(msg), sig) {
		panic("ticket mismatch")
	}
	p.status = "paid"
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), p.to, chain.NewCoins(chain.NewCoin("ugnot", p.amount)))
}

func Refund(cur realm, id int) {
	runtime.AssertOriginCall()
	p := pending(id)
	if cur.Previous().Address() != p.from {
		panic("sender only")
	}
	if !expired(runtime.ChainHeight(), p.cutoff) {
		panic("refund too early")
	}
	p.status = "refunded"
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), p.from, chain.NewCoins(chain.NewCoin("ugnot", p.amount)))
}

func Receipt(id int) string {
	p := payments[id]
	if p == nil {
		return ""
	}
	return strconv.Itoa(id)+"|"+string(p.from)+"|"+string(p.to)+"|"+num(p.amount)+"|"+num(p.cutoff)+"|"+p.key+"|"+p.status+"|"+strconv.Itoa(p.via)
}

// Absolute cursor. New payments do not shift older pages.
func History(wallet string, before int) string {
	size := sizes[address(wallet)]
	if before < 0 || before > size {
		panic("invalid cursor")
	}
	if before == 0 {
		before = size
	}
	stop := before-12
	if stop < 0 {
		stop = 0
	}
	out := strconv.Itoa(stop)+";"
	for i := before; i > stop; i-- {
		out += Receipt(history[wallet+":"+strconv.Itoa(i)]) + ";"
	}
	return out
}

func Find(wallet, publicKey string) string {
	return Receipt(used[wallet+publicKey])
}

func Recent() string {
	out := ""
	for i := count; i > 0 && i > count-30; i-- {
		out += Receipt(i) + ";"
	}
	return out
}

func Custody() int64 {
	return banker.NewReadonlyBanker().GetCoin(unsafe.CurrentRealm().Address(), "ugnot")
}

func Balance(wallet string) int64 {
	return banker.NewReadonlyBanker().GetCoin(address(wallet), "ugnot")
}

func Render(path string) string {
	if path != "" {
		id, err := strconv.Atoi(path)
		if err == nil && payments[id] != nil {
			p := payments[id]
			return "# PairSend receipt " + strconv.Itoa(id) + "\n\n* Status: " + p.status +
				"\n* Sent by: " + string(p.from) + "\n* Recipient: " + string(p.to) +
				"\n* Amount: " + num(p.amount) + " ugnot\n* Claim before block: " + num(p.cutoff) +
				"\n* Current block: " + num(runtime.ChainHeight()) + "\n\nAfter the cutoff only the original sender can call Refund with this number if still locked."
		}
	}
	out := "# PairSend\n\nLatest protected payments at block " + num(runtime.ChainHeight()) + "\n\n"
	for i := count; i > 0 && i > count-10; i-- {
		p := payments[i]
		out += "* #" + strconv.Itoa(i) + " · " + num(p.amount) + " ugnot · " + p.status + " · cutoff " + num(p.cutoff) + "\n"
	}
	return out
}
