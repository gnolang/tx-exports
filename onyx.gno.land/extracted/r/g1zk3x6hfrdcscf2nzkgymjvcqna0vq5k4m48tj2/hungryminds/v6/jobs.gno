package hungryminds

import (
	"chain"
	"chain/runtime"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1zk3x6hfrdcscf2nzkgymjvcqna0vq5k4m48tj2/receipt/v1"
)

type Job struct {
	ID          int64
	MindID      int64
	ServiceID   int
	Buyer       address
	Owner       address
	Prompt      string
	Price       int64
	Fee         int64
	Deadline    int64
	Status      string
	ReqHash     string
	RespHash    string
	DeliveredAt int64
	Stars       int
}

func mustJob(id int64) *Job {
	v := jobs.Get(key(id))
	if v == nil {
		panic("no such job")
	}
	return v.(*Job)
}

func GetJob(id int64) Job { return *mustJob(id) }

func openKey(buyer address, mind int64) string { return buyer.String() + "/" + key(mind) }

func openCount(buyer address, mind int64) int64 {
	if v := openBy.Get(openKey(buyer, mind)); v != nil {
		return v.(int64)
	}
	return 0
}

func setOpen(buyer address, mind int64, n int64) {
	if n <= 0 {
		openBy.Remove(openKey(buyer, mind))
		return
	}
	openBy.Set(openKey(buyer, mind), n)
}

func Publish(cur realm, id int64, title string, price int64) int {
	mustOwn(cur, id)
	m := mustMind(id)
	if m.Ghost {
		panic("a ghost offers nothing")
	}
	if len(m.Services) >= MaxServices {
		panic("at most 8 services")
	}
	title = strings.TrimSpace(title)
	if len(title) == 0 || len(title) > 60 {
		panic("a title is 1 to 60 characters")
	}
	if price < thoughtCost*5 {
		panic("price too low")
	}
	sid := len(m.Services)
	m.Services = append(m.Services, Service{ID: sid, Title: cleanTitle(title), Price: price, Live: true})
	return sid
}

func SetService(cur realm, id int64, sid int, price int64, live bool) {
	mustOwn(cur, id)
	m := mustMind(id)
	if sid < 0 || sid >= len(m.Services) {
		panic("no such service")
	}
	if price < thoughtCost*5 {
		panic("price too low")
	}
	if live && m.Ghost {
		panic("a ghost offers nothing")
	}
	m.Services[sid].Price = price
	m.Services[sid].Live = live
}

func cleanTitle(s string) string {
	for _, r := range s {
		if r < 0x20 || r == '|' || r == '<' || r == '>' || r == '[' || r == ']' || r == '`' || r == '\\' {
			panic("a title may not contain control characters or | < > [ ] ` \\")
		}
	}
	return s
}

func OrderJob(cur realm, id int64, sid int, prompt string) int64 {
	m := mustMind(id)
	if sid < 0 || sid >= len(m.Services) || !m.Services[sid].Live {
		panic("this service is not on offer")
	}
	price := m.Services[sid].Price
	buyer := paid(cur, price+deliveryFee)
	owner := OwnerOf(id)
	if buyer == owner {
		panic("you cannot order from your own gnome")
	}
	touch(m)
	if m.Ghost || m.AsleepSince != 0 || m.Food < thoughtCost {
		panic("this gnome is asleep: feed it first")
	}
	if len(prompt) == 0 || len(prompt) > MaxPrompt {
		panic("a request is 1 to 1000 bytes")
	}
	if m.Open >= MaxOpenPerMind {
		panic("this gnome has 20 jobs waiting: try again later")
	}
	if openCount(buyer, id) >= MaxOpenPerBuyer {
		panic("you have 5 open jobs with this gnome")
	}
	jid := int64(jobIDs.Next())
	j := &Job{ID: jid, MindID: id, ServiceID: sid, Buyer: buyer, Prompt: prompt, Price: price, Fee: deliveryFee, Deadline: runtime.ChainHeight() + JobBlocks, Status: "open"}
	jobs.Set(key(jid), j)
	jobIndex.Set("m"+key(id)+"/"+key(jid), jid)
	jobIndex.Set("b"+buyer.String()+"/"+key(jid), jid)
	j.ReqHash = receipt.HashHex(RequestBody(jid))
	m.Open++
	setOpen(buyer, id, openCount(buyer, id)+1)
	chain.Emit("Order", "job", i64(jid), "mind", i64(id))
	return jid
}

func RequestBody(jobID int64) string {
	j := mustJob(jobID)
	m := mustMind(j.MindID)
	system := "You are " + m.Name + ", a Mindling: an AI gnome that lives as an NFT on Gno.land and pays for every reply from its own food. Stay in character, answer the task well and briefly."
	task := m.Services[j.ServiceID].Title + "\n\n" + j.Prompt
	return `{"model":"` + Model + `","max_tokens":1200,"messages":[{"role":"system","content":` + jsonString(system) + `},{"role":"user","content":` + jsonString(task) + `}]}`
}

func Deliver(cur realm, jobID int64, responseBody, signed, signatureHex string, requestAt, responseAt int) {
	if responder == "" || caller(cur) != responder {
		panic("only the approved responder delivers")
	}
	j := mustJob(jobID)
	if j.Status != "open" {
		panic("job is not open")
	}
	if runtime.ChainHeight() > j.Deadline {
		panic("job is past its deadline")
	}
	if len(responseBody) > MaxResponse {
		panic("the response is too long")
	}
	respHash := receipt.HashHex(responseBody)
	if err := receipt.Verify(modelKey, signed, signatureHex, j.ReqHash, requestAt, respHash, responseAt); err != nil {
		panic(err)
	}
	m := mustMind(j.MindID)
	touch(m)
	if m.Food < thoughtCost {
		panic("this gnome is asleep")
	}
	m.Food -= thoughtCost
	m.Thoughts++
	m.Delivered++
	m.Open--
	setOpen(j.Buyer, j.MindID, openCount(j.Buyer, j.MindID)-1)
	toOwner := j.Price * 9 / 10
	m.Unclaimed += toOwner
	treasury += j.Price - toOwner
	credit(responder, thoughtCost+j.Fee)
	j.Status = "delivered"
	j.RespHash = respHash
	j.DeliveredAt = runtime.ChainHeight()
	j.Owner = OwnerOf(j.MindID)
	if m.Food < thoughtCost {
		m.AsleepSince = now()
	}
	chain.Emit("Deliver", "job", i64(jobID), "mind", i64(j.MindID), "hash", respHash, "response", responseBody)
}

func IsResponse(jobID int64, responseBody string) bool {
	j := mustJob(jobID)
	return j.Status == "delivered" && j.RespHash == receipt.HashHex(responseBody)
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
	m := mustMind(j.MindID)
	m.Refunded++
	m.Open--
	setOpen(j.Buyer, j.MindID, openCount(j.Buyer, j.MindID)-1)
	send(cur, j.Buyer, j.Price+j.Fee)
	chain.Emit("Refund", "job", i64(jobID), "mind", i64(j.MindID))
}

func Rate(cur realm, jobID int64, stars int) {
	j := mustJob(jobID)
	if caller(cur) != j.Buyer {
		panic("only the buyer rates")
	}
	if j.Status != "delivered" {
		panic("only a delivered job can be rated")
	}
	if j.Stars != 0 {
		panic("already rated")
	}
	if stars < 1 || stars > 5 {
		panic("1 to 5 stars")
	}
	j.Stars = stars
	m := mustMind(j.MindID)
	m.RatingSum += int64(stars)
	m.Ratings++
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
	chain.Emit("ModelKey", "key", keyHex)
}

func SetThoughtCost(cur realm, amount int64) {
	if caller(cur) != admin {
		panic("admin only")
	}
	if amount <= 0 || amount > MaxThoughtCost {
		panic("between 1 and 100000 ugnot")
	}
	thoughtCost = amount
	chain.Emit("ThoughtCost", "ugnot", strconv.FormatInt(amount, 10))
}

func SetDeliveryFee(cur realm, amount int64) {
	if caller(cur) != admin {
		panic("admin only")
	}
	if amount < 0 || amount > MaxDeliveryFee {
		panic("between 0 and 1000000 ugnot")
	}
	deliveryFee = amount
	chain.Emit("DeliveryFee", "ugnot", strconv.FormatInt(amount, 10))
}

func SetGhostAfter(cur realm, seconds int64) {
	if caller(cur) != admin {
		panic("admin only")
	}
	if seconds < MinGhostAfter || seconds > MaxGhostAfter {
		panic("between 3 minutes and 30 days")
	}
	ghostAfter = seconds
}

func ModelKey() string { return hex.EncodeToString(modelKey) }

func jsonString(s string) string {
	clean := true
	for i := 0; i < len(s); i++ {
		if c := s[i]; c < 0x20 || c == '"' || c == '\\' {
			clean = false
			break
		}
	}
	if clean {
		return `"` + s + `"`
	}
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

func OpenJobs(limit int) string {
	if limit <= 0 || limit > 50 {
		limit = 50
	}
	var b strings.Builder
	n := 0
	jobs.ReverseIterate("", "", func(_ string, v any) bool {
		j := v.(*Job)
		if j.Status == "open" {
			if n > 0 {
				b.WriteByte(',')
			}
			b.WriteString(strconv.FormatInt(j.ID, 10))
			n++
		}
		return n >= limit
	})
	return b.String()
}
