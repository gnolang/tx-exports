// Package earshot is the realm behind Earshot, a Gno wallet you can talk to.
// Every person who uses it gets their own contacts, payment requests and
// history, kept under their own address. Contacts can only be paid after a
// short wait, and the page is written as plain sentences for screen readers.
package earshot

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// NewContactWait is how many blocks must pass before a new contact can be
// paid. About ten minutes on testnet (4 seconds a block, measured Dec 15).
const NewContactWait = 150

// MaxHistory is how many lines of history are kept for each person.
const MaxHistory = 50

// MaxOpenRequests is how many unpaid requests one person can have waiting.
// Each asker can have only one open request with the same person.
const MaxOpenRequests = 20

const (
	maxNameLen  = 30
	maxNoteLen  = 80
	pageLines   = 5
	pageAsks    = 5
	endingChars = 4
)

type Contact struct {
	Name    string
	Addr    address
	AddedAt int64
}

type Request struct {
	ID       int
	From     address
	To       address
	Amount   int64
	Note     string
	Paid     bool
	Declined bool
}

var (
	books    = map[address]map[string]*Contact{}
	nameOf   = map[address]map[address]string{}
	requests []*Request
	inbox    = map[address][]int{}
	history  = map[address][]string{}
	people   int
)

// AddContact saves a spoken name for an address in your own contacts.
// It can't be paid until a short wait has passed, so a scammer can't be
// added and paid at once.
func AddContact(cur realm, name string, addr address) {
	refuseCoins()
	me := cur.Previous().Address()
	n := cleanName(name)
	if !addr.IsValid() {
		panic("BAD_ADDRESS")
	}
	if books[me] == nil {
		books[me] = map[string]*Contact{}
		nameOf[me] = map[address]string{}
	}
	if _, taken := books[me][n]; taken {
		panic("NAME_TAKEN")
	}
	books[me][n] = &Contact{Name: n, Addr: addr, AddedAt: runtime.ChainHeight()}
	nameOf[me][addr] = n
	say(me, "You saved "+n+" as a new contact. You can pay "+n+" after a short wait.")
}

// RemoveContact deletes a name from your own contacts.
func RemoveContact(cur realm, name string) {
	refuseCoins()
	me := cur.Previous().Address()
	n := cleanName(name)
	c := books[me][n]
	if c == nil {
		panic("UNKNOWN_CONTACT")
	}
	delete(books[me], n)
	if nameOf[me][c.Addr] == n {
		delete(nameOf[me], c.Addr)
	}
	say(me, "You removed "+n+" from your contacts.")
}

// Send pays the GNOT attached to this call to one of your saved contacts.
func Send(cur realm, name string) {
	assertUserCall(cur)
	me := cur.Previous().Address()
	c := payableContact(me, name)
	amount := attachedUgnot()
	if amount <= 0 {
		panic("NO_AMOUNT")
	}
	transfer(cur, c.Addr, amount)
	say(me, "You sent "+gnot(amount)+" to "+c.Name+".")
	say(c.Addr, "You received "+gnot(amount)+" from "+who(c.Addr, me)+".")
}

// Ask sends a payment request to one of your saved contacts. The amount is
// in ugnot: one GNOT is 1000000 ugnot. You can have one open request with
// each person, and each person can have only a few waiting at once.
func Ask(cur realm, name string, amount int64, note string) int {
	refuseCoins()
	me := cur.Previous().Address()
	c := books[me][cleanName(name)]
	if c == nil {
		panic("UNKNOWN_CONTACT")
	}
	if amount <= 0 {
		panic("BAD_AMOUNT")
	}
	for _, other := range inbox[c.Addr] {
		if requests[other-1].From == me {
			panic("ALREADY_ASKED")
		}
	}
	if len(inbox[c.Addr]) >= MaxOpenRequests {
		panic("INBOX_FULL")
	}
	r := &Request{ID: len(requests) + 1, From: me, To: c.Addr, Amount: amount, Note: cleanNote(note)}
	requests = append(requests, r)
	inbox[c.Addr] = append(inbox[c.Addr], r.ID)
	id := strconv.Itoa(r.ID)
	say(me, "You asked "+c.Name+" for "+gnot(amount)+forNote(r.Note)+". Request "+id+".")
	say(c.Addr, capitalize(who(c.Addr, me))+" asks you for "+gnot(amount)+forNote(r.Note)+". Request "+id+".")
	return r.ID
}

// PayRequest pays a request sent to you. Give the request number and the
// name you saved the asker under; attach exactly the GNOT asked.
func PayRequest(cur realm, id int, name string) {
	assertUserCall(cur)
	me := cur.Previous().Address()
	if id < 1 || id > len(requests) {
		panic("NO_REQUEST")
	}
	r := requests[id-1]
	if r.To != me || r.Paid || r.Declined {
		panic("NOT_YOURS_OR_PAID")
	}
	c := books[me][cleanName(name)]
	if c == nil || c.Addr != r.From {
		panic("NAME_DOES_NOT_MATCH_ASKER")
	}
	c = payableContact(me, name)
	if attachedUgnot() != r.Amount {
		panic("WRONG_AMOUNT")
	}
	r.Paid = true
	dropFromInbox(me, r.ID)
	transfer(cur, c.Addr, r.Amount)
	idText := strconv.Itoa(r.ID)
	say(me, "You paid request "+idText+": "+gnot(r.Amount)+" to "+c.Name+forNote(r.Note)+".")
	say(c.Addr, capitalize(who(c.Addr, me))+" paid your request "+idText+": "+gnot(r.Amount)+forNote(r.Note)+".")
}

// DeclineRequest turns down a request sent to you, so it stops waiting and
// the asker can ask again. Nothing is paid.
func DeclineRequest(cur realm, id int) {
	refuseCoins()
	me := cur.Previous().Address()
	if id < 1 || id > len(requests) {
		panic("NO_REQUEST")
	}
	r := requests[id-1]
	if r.To != me || r.Paid || r.Declined {
		panic("NOT_YOURS_OR_PAID")
	}
	r.Declined = true
	dropFromInbox(me, r.ID)
	idText := strconv.Itoa(r.ID)
	say(me, "You declined request "+idText+" from "+who(me, r.From)+".")
	say(r.From, capitalize(who(r.From, me))+" declined your request "+idText+".")
}

// ContactList gives one line per saved contact of an address:
// name, address, the block it was saved at and the block it can be paid from,
// separated by tabs. Earshot reads it to know your contacts.
func ContactList(addr address) string {
	out := ""
	for _, c := range books[addr] {
		out += c.Name + "\t" + c.Addr.String() + "\t" + itoa64(c.AddedAt) + "\t" + itoa64(c.AddedAt+NewContactWait) + "\n"
	}
	return out
}

// OpenRequests gives one line per unpaid request sent to an address:
// request number, asker, ugnot asked and note, separated by tabs.
func OpenRequests(addr address) string {
	out := ""
	for _, id := range inbox[addr] {
		r := requests[id-1]
		if !r.Paid {
			out += strconv.Itoa(r.ID) + "\t" + r.From.String() + "\t" + itoa64(r.Amount) + "\t" + r.Note + "\n"
		}
	}
	return out
}

// Render gives plain sentences, newest first, with no tables, so a screen
// reader reads it top to bottom. An empty path gives the intro page; an
// address gives that person's page.
func Render(path string) string {
	if path == "" {
		return intro()
	}
	a := address(path)
	if !a.IsValid() {
		return "# Earshot\n\nThat is not a Gno address.\n"
	}
	return personPage(a)
}

func intro() string {
	return "# Earshot\n\n" +
		"Earshot is a Gno wallet you can talk to. It reads Gno apps out loud and lets you use them by voice.\n\n" +
		"Save people by name, then pay them or ask them for GNOT. New contacts can only be paid after a short wait.\n\n" +
		peopleSentence() + "\n\n" +
		"Add your address to the end of this page's path to hear your own page.\n"
}

func personPage(a address) string {
	h := history[a]
	if len(h) == 0 {
		return "# Earshot\n\nNothing here yet.\n"
	}
	out := "# Earshot\n\n" + contactsSentence(len(books[a])) + "\n\n"
	open := openAsks(a)
	out += openSentence(len(open)) + "\n\n"
	for i := len(open) - 1; i >= 0 && i >= len(open)-pageAsks; i-- {
		r := open[i]
		out += "Request " + strconv.Itoa(r.ID) + ": " + who(a, r.From) + " asks for " + gnot(r.Amount) + forNote(r.Note) + ".\n\n"
	}
	out += "## Latest\n\n"
	for i := len(h) - 1; i >= 0 && i >= len(h)-pageLines; i-- {
		out += h[i] + "\n\n"
	}
	return out
}

func openAsks(a address) []*Request {
	var open []*Request
	for _, id := range inbox[a] {
		if r := requests[id-1]; !r.Paid {
			open = append(open, r)
		}
	}
	return open
}

func dropFromInbox(a address, id int) {
	kept := []int{}
	for _, other := range inbox[a] {
		if other != id {
			kept = append(kept, other)
		}
	}
	inbox[a] = kept
}

func assertUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("USER_CALLS_ONLY")
	}
}

func payableContact(me address, name string) *Contact {
	c := books[me][cleanName(name)]
	if c == nil {
		panic("UNKNOWN_CONTACT")
	}
	if runtime.ChainHeight() < c.AddedAt+NewContactWait {
		panic("NEW_CONTACT_WAIT")
	}
	return c
}

func attachedUgnot() int64 {
	sent := unsafe.OriginSend()
	for _, coin := range sent {
		if coin.Denom != "ugnot" && coin.Amount != 0 {
			panic("ONLY_UGNOT")
		}
	}
	return sent.AmountOf("ugnot")
}

func refuseCoins() {
	for _, coin := range unsafe.OriginSend() {
		if coin.Amount != 0 {
			panic("NO_GNOT_HERE")
		}
	}
}

func transfer(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{"ugnot", amount}})
}

func say(a address, line string) {
	h := history[a]
	if len(h) == 0 {
		people++
	}
	h = append(h, line)
	if len(h) > MaxHistory {
		h = append([]string{}, h[len(h)-MaxHistory:]...)
	}
	history[a] = h
}

func who(owner, other address) string {
	if n, ok := nameOf[owner][other]; ok {
		return n
	}
	s := other.String()
	return "address ending " + s[len(s)-endingChars:]
}

func cleanName(s string) string {
	n := strings.ToLower(strings.TrimSpace(s))
	if n == "" || len(n) > maxNameLen {
		panic("BAD_NAME")
	}
	for _, r := range n {
		ok := (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == ' ' || r == '-' || r == '_' || r == '.'
		if !ok {
			panic("BAD_NAME")
		}
	}
	return n
}

func cleanNote(s string) string {
	out := ""
	count := 0
	for _, r := range strings.TrimSpace(s) {
		if count == maxNoteLen {
			break
		}
		if r < ' ' || r == 0x7f || strings.ContainsRune("#*[]<>`|_\\", r) {
			r = ' '
		}
		out += string(r)
		count++
	}
	return strings.TrimSpace(out)
}

func forNote(note string) string {
	if note == "" {
		return ""
	}
	return " for " + note
}

func gnot(u int64) string {
	whole := u / 1_000_000
	frac := u % 1_000_000
	if frac == 0 {
		return itoa64(whole) + " GNOT"
	}
	digits := strconv.FormatInt(frac+1_000_000, 10)[1:]
	return itoa64(whole) + " point " + strings.TrimRight(digits, "0") + " GNOT"
}

func contactsSentence(n int) string {
	if n == 1 {
		return "You have 1 contact."
	}
	return "You have " + strconv.Itoa(n) + " contacts."
}

func openSentence(n int) string {
	if n == 0 {
		return "No requests are waiting for you."
	}
	if n == 1 {
		return "1 request is waiting for you."
	}
	return strconv.Itoa(n) + " requests are waiting for you."
}

func peopleSentence() string {
	if people == 1 {
		return "1 person has used Earshot so far."
	}
	return strconv.Itoa(people) + " people have used Earshot so far."
}

func capitalize(s string) string {
	if s == "" {
		return s
	}
	return strings.ToUpper(s[:1]) + s[1:]
}

func itoa64(n int64) string {
	return strconv.FormatInt(n, 10)
}
