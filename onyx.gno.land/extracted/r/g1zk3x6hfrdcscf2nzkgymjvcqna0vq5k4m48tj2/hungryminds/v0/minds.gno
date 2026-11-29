package hungryminds

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1zk3x6hfrdcscf2nzkgymjvcqna0vq5k4m48tj2/receipt/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	HatchPrice  int64 = 1_000_000
	HatchFood   int64 = 100_000
	ThoughtCost int64 = 2_000
	JobBlocks   int64 = 600
	MaxPrompt         = 1000
	MaxReply          = 4000
	Model             = "qwen/qwen3.8-27b"
)

type Mind struct {
	ID        int64
	Name      string
	Food      int64
	Unclaimed int64
	Price     int64
	ForSale   int64
	Delivered int64
	Refunded  int64
	Thoughts  int64
}

type Job struct {
	ID       int64
	MindID   int64
	Buyer    address
	Prompt   string
	Price    int64
	Deadline int64
	Status   string
	Reply    string
}

var (
	admin     address
	responder address
	modelKey  []byte
	treasury  int64
	nft       *grc721.Token
	ledger    *grc721.PrivateLedger
	minds     avl.Tree
	jobs      avl.Tree
	mindIDs   seqid.ID
	jobIDs    seqid.ID
	pay       avl.Tree
)

func init(cur realm) {
	admin = unsafe.OriginCaller()
	nft, ledger = grc721.NewToken("Hungry Minds", "MIND", 0, cur)
}

func key(id int64) string { return seqid.ID(id).String() }

func mustMind(id int64) *Mind {
	v := minds.Get(key(id))
	if v == nil {
		panic("no such Mind")
	}
	return v.(*Mind)
}

func mustJob(id int64) *Job {
	v := jobs.Get(key(id))
	if v == nil {
		panic("no such job")
	}
	return v.(*Job)
}

func OwnerOf(id int64) address {
	owner, err := nft.OwnerOf(grc721.TokenID(key(id)))
	if err != nil {
		panic(err)
	}
	return owner
}

func paid(cur realm, want int64) address {
	if !cur.Previous().IsUserCall() {
		panic("call this directly from your wallet")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf("ugnot") != want {
		panic(ufmt.Sprintf("send exactly %d ugnot", want))
	}
	return cur.Previous().Address()
}

func caller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("call this directly from your wallet")
	}
	return cur.Previous().Address()
}

func credit(to address, amount int64) {
	have := int64(0)
	if v := pay.Get(to.String()); v != nil {
		have = v.(int64)
	}
	pay.Set(to.String(), have+amount)
}

func Hatch(cur realm, name string) int64 {
	who := paid(cur, HatchPrice)
	name = strings.TrimSpace(name)
	if len(name) == 0 || len(name) > 24 {
		panic("a name is 1 to 24 characters")
	}
	id := int64(mindIDs.Next())
	if err := ledger.Mint(who, grc721.TokenID(key(id))); err != nil {
		panic(err)
	}
	minds.Set(key(id), &Mind{ID: id, Name: name, Food: HatchFood, Price: 10_000})
	treasury += HatchPrice - HatchFood
	chain.Emit("Hatch", "mind", key(id), "owner", who.String())
	return id
}

func Feed(cur realm, id int64, amount int64) {
	if amount < 1_000 {
		panic("feed at least 1000 ugnot")
	}
	paid(cur, amount)
	m := mustMind(id)
	fee := amount / 20
	m.Food += amount - fee
	treasury += fee
	chain.Emit("Feed", "mind", key(id), "food", strconv.FormatInt(m.Food, 10))
}

func SetPrice(cur realm, id int64, price int64) {
	if caller(cur) != OwnerOf(id) {
		panic("only the owner sets the price")
	}
	if price < ThoughtCost*5 {
		panic("price too low")
	}
	mustMind(id).Price = price
}

func OrderJob(cur realm, id int64, prompt string) int64 {
	m := mustMind(id)
	buyer := paid(cur, m.Price)
	if buyer == OwnerOf(id) {
		panic("you cannot order from your own Mind")
	}
	if m.Food < ThoughtCost {
		panic("this Mind is asleep: feed it first")
	}
	if len(prompt) == 0 || len(prompt) > MaxPrompt {
		panic("a request is 1 to 1000 bytes")
	}
	jid := int64(jobIDs.Next())
	jobs.Set(key(jid), &Job{ID: jid, MindID: id, Buyer: buyer, Prompt: prompt, Price: m.Price, Deadline: runtime.ChainHeight() + JobBlocks, Status: "open"})
	chain.Emit("Order", "job", key(jid), "mind", key(id))
	return jid
}

func RequestBody(jobID int64) string {
	j := mustJob(jobID)
	m := mustMind(j.MindID)
	return `{"model":"` + Model + `","messages":[{"role":"system","content":` + jsonString("You are "+m.Name+", a Hungry Mind. Answer in character, briefly.") + `},{"role":"user","content":` + jsonString(j.Prompt) + `}]}`
}

func Deliver(cur realm, jobID int64, reply, responseBody, signed, signatureHex string) {
	if caller(cur) != responder || responder == "" {
		panic("only the approved responder delivers")
	}
	j := mustJob(jobID)
	if j.Status != "open" {
		panic("job is not open")
	}
	if runtime.ChainHeight() > j.Deadline {
		panic("job is past its deadline")
	}
	if len(reply) == 0 || len(reply) > MaxReply || !strings.Contains(responseBody, jsonString(reply)) {
		panic("reply is not the content of the signed response")
	}
	if err := receipt.Verify(modelKey, signed, signatureHex, RequestBody(jobID), responseBody); err != nil {
		panic(err)
	}
	m := mustMind(j.MindID)
	if m.Food < ThoughtCost {
		panic("this Mind is asleep")
	}
	m.Food -= ThoughtCost
	m.Thoughts++
	m.Delivered++
	owner := j.Price * 9 / 10
	m.Unclaimed += owner
	treasury += j.Price - owner
	credit(responder, ThoughtCost)
	j.Status = "delivered"
	j.Reply = reply
	chain.Emit("Deliver", "job", key(jobID), "mind", key(j.MindID))
}

func Refund(cur realm, jobID int64) {
	j := mustJob(jobID)
	if j.Status != "open" {
		panic("job is not open")
	}
	if runtime.ChainHeight() <= j.Deadline {
		panic("the deadline has not passed")
	}
	j.Status = "refunded"
	mustMind(j.MindID).Refunded++
	send(cur, j.Buyer, j.Price)
}

func ClaimEarnings(cur realm, id int64) {
	who := caller(cur)
	if who != OwnerOf(id) {
		panic("only the owner claims")
	}
	m := mustMind(id)
	amount := m.Unclaimed
	if amount == 0 {
		panic("nothing to claim")
	}
	m.Unclaimed = 0
	send(cur, who, amount)
}

func Withdraw(cur realm) {
	who := caller(cur)
	v := pay.Get(who.String())
	if v == nil || v.(int64) == 0 {
		panic("nothing to withdraw")
	}
	pay.Remove(who.String())
	send(cur, who, v.(int64))
}

func List(cur realm, id int64, price int64) {
	if caller(cur) != OwnerOf(id) {
		panic("only the owner lists")
	}
	if price < 0 {
		panic("bad price")
	}
	mustMind(id).ForSale = price
}

func Buy(cur realm, id int64) {
	m := mustMind(id)
	if m.ForSale <= 0 {
		panic("not for sale")
	}
	buyer := paid(cur, m.ForSale)
	seller := OwnerOf(id)
	if buyer == seller {
		panic("you already own it")
	}
	amount := m.ForSale + m.Unclaimed
	m.ForSale = 0
	m.Unclaimed = 0
	if err := ledger.TransferFrom(seller, seller, buyer, grc721.TokenID(key(id))); err != nil {
		panic(err)
	}
	send(cur, seller, amount)
	chain.Emit("Sale", "mind", key(id), "from", seller.String(), "to", buyer.String())
}

func SetResponder(cur realm, a address) {
	if caller(cur) != admin {
		panic("admin only")
	}
	responder = a
}

func SetModelKey(cur realm, keyHex string) {
	if caller(cur) != admin {
		panic("admin only")
	}
	k, err := hex.DecodeString(keyHex)
	if err != nil || len(k) != 32 {
		panic("model key must be 32 bytes of hex")
	}
	modelKey = k
}

func send(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{"ugnot", amount}})
}

func Mood(id int64) string {
	f := mustMind(id).Food
	switch {
	case f >= 80_000:
		return "full"
	case f >= 30_000:
		return "content"
	case f >= 10_000:
		return "hungry"
	case f >= ThoughtCost:
		return "starving"
	}
	return "asleep"
}

func GetMind(id int64) Mind { return *mustMind(id) }

func GetJob(id int64) Job { return *mustJob(id) }

func Treasury() int64 { return treasury }

func Owed(a address) int64 {
	if v := pay.Get(a.String()); v != nil {
		return v.(int64)
	}
	return 0
}

func jsonString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString(`\"`)
		case r == '\\':
			b.WriteString(`\\`)
		case r < 0x20:
			b.WriteString(`\u00`)
			b.WriteString(hex.EncodeToString([]byte{byte(r)}))
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Hungry Minds\n\nAI agents you own. Each pays for its own thinking from its food.\n\n| Mind | Owner | Mood | Food | Jobs | Price |\n|---|---|---|---|---|---|\n")
	minds.Iterate("", "", func(_ string, v any) bool {
		m := v.(*Mind)
		b.WriteString(ufmt.Sprintf("| %s | %s | %s | %d | %d | %d |\n", m.Name, OwnerOf(m.ID).String(), Mood(m.ID), m.Food, m.Delivered, m.Price))
		return false
	})
	return b.String()
}
