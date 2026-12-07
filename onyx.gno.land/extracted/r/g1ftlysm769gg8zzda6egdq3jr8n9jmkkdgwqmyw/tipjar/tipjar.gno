// Package tipjar lets anyone open a tip jar and anyone else leave a tip in native GNOT
// with an optional name and message. Only the jar's owner can withdraw what it holds.
package tipjar

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	denom         = "ugnot"
	ugnotPerGnot  = 1000000
	maxTitleLen   = 80
	maxDescLen    = 300
	maxNameLen    = 40
	maxMessageLen = 200
	listLimit     = 20
	recentTips    = 10
)

// Panic messages. Kept as constants so tests and clients can match them.
const (
	errTitle             = "title must be 1-80 printable characters"
	errDescription       = "description must be at most 300 printable characters"
	errName              = "name must be at most 40 printable characters"
	errMessage           = "message must be at most 200 printable characters"
	errUnknown           = "unknown tip jar"
	errNotUserCall       = "only direct user calls (maketx call) are accepted"
	errPayment           = "send exactly one coin denomination: ugnot, amount greater than zero"
	errNotOwner          = "only the jar owner can withdraw"
	errNothingToWithdraw = "nothing to withdraw"
)

type tipEntry struct {
	from    address
	name    string
	message string
	amount  int64
}

// Jar is one tip jar.
type Jar struct {
	id          int
	owner       address
	title       string
	description string
	total       int64 // ugnot ever tipped
	withdrawn   int64 // ugnot already paid out
	tips        []*tipEntry
	tippers     avl.Tree // tipper address string -> true (counts distinct tippers)
	tipperCount int
}

// jars[i] has id i+1.
var jars []*Jar

// CreateJar opens a tip jar owned by the caller and returns its id.
func CreateJar(cur realm, title, description string) int {
	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitleLen || !cleanText(title) {
		panic(errTitle)
	}
	if len(description) > maxDescLen || !cleanText(description) {
		panic(errDescription)
	}
	id := len(jars) + 1
	jars = append(jars, &Jar{id: id, owner: cur.Previous().Address(), title: title, description: description})
	return id
}

// Tip adds the ugnot attached to this call to jar id. name and message are optional.
func Tip(cur realm, id int, name, message string) {
	// These two checks must stay together: OriginSend() describes the coins attached to the
	// transaction, which reach this realm only when the caller is a plain user account.
	if !cur.Previous().IsUserCall() {
		panic(errNotUserCall)
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) <= 0 {
		panic(errPayment)
	}
	amount := sent.AmountOf(denom)

	name = strings.TrimSpace(name)
	message = strings.TrimSpace(message)
	if len(name) > maxNameLen || !cleanText(name) {
		panic(errName)
	}
	if len(message) > maxMessageLen || !cleanText(message) {
		panic(errMessage)
	}

	j := mustGet(id)
	who := cur.Previous().Address()
	key := who.String()
	if j.tippers.Get(key) == nil {
		j.tippers.Set(key, true)
		j.tipperCount++
	}
	j.tips = append(j.tips, &tipEntry{from: who, name: name, message: message, amount: amount})
	j.total += amount
}

// Withdraw pays everything not yet withdrawn to the jar's owner.
func Withdraw(cur realm, id int) {
	j := mustGet(id)
	if cur.Previous().Address() != j.owner {
		panic(errNotOwner)
	}
	amount := j.total - j.withdrawn
	if amount <= 0 {
		panic(errNothingToWithdraw)
	}
	j.withdrawn = j.total // effects before the transfer
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), j.owner, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// JarCount returns how many jars exist.
func JarCount() int {
	return len(jars)
}

// JarJSON returns jar id as a JSON object string (read-only).
func JarJSON(id int) string {
	return mustGet(id).json()
}

// ListJSON returns the newest jars (at most 20) as a JSON array string.
func ListJSON() string {
	out := "["
	shown := 0
	for i := len(jars) - 1; i >= 0 && shown < listLimit; i-- {
		if shown > 0 {
			out += ","
		}
		out += jars[i].json()
		shown++
	}
	return out + "]"
}

// Render shows the jar list at the root path and one jar at "<id>".
func Render(path string) string {
	if path == "" {
		return renderList()
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(jars) {
		return "# Tip jar not found\n\nUse a numeric jar id, for example `:1`.\n"
	}
	return renderJar(jars[id-1])
}

// ---- internals ----------------------------------------------------------

func mustGet(id int) *Jar {
	if id < 1 || id > len(jars) {
		panic(errUnknown)
	}
	return jars[id-1]
}

func (j *Jar) json() string {
	return "{" +
		`"id":` + strconv.Itoa(j.id) + "," +
		`"owner":` + jsonString(j.owner.String()) + "," +
		`"title":` + jsonString(j.title) + "," +
		`"description":` + jsonString(j.description) + "," +
		`"total":` + strconv.FormatInt(j.total, 10) + "," +
		`"available":` + strconv.FormatInt(j.total-j.withdrawn, 10) + "," +
		`"tips":` + strconv.Itoa(len(j.tips)) + "," +
		`"tippers":` + strconv.Itoa(j.tipperCount) +
		"}"
}

func renderList() string {
	out := "# Tip jars\n\n"
	if len(jars) == 0 {
		return out + "No tip jars yet.\n"
	}
	shown := 0
	for i := len(jars) - 1; i >= 0 && shown < listLimit; i-- {
		j := jars[i]
		out += "- **#" + strconv.Itoa(j.id) + "** " + escape(j.title) + " - " + formatGnot(j.total) + " GNOT from " + strconv.Itoa(len(j.tips)) + " tip(s)\n"
		shown++
	}
	return out
}

func renderJar(j *Jar) string {
	out := "# " + escape(j.title) + "\n\n"
	if j.description != "" {
		out += escape(j.description) + "\n\n"
	}
	out += "- Received: " + formatGnot(j.total) + " GNOT from " + strconv.Itoa(j.tipperCount) + " tipper(s)\n"
	out += "- Waiting to be withdrawn: " + formatGnot(j.total-j.withdrawn) + " GNOT\n"
	out += "- Owner: " + j.owner.String() + "\n\n"
	if len(j.tips) == 0 {
		return out + "No tips yet.\n"
	}
	out += "## Latest tips\n\n"
	shown := 0
	for i := len(j.tips) - 1; i >= 0 && shown < recentTips; i-- {
		t := j.tips[i]
		who := "Anonymous"
		if t.name != "" {
			who = escape(t.name)
		}
		out += "- **" + who + "** tipped " + formatGnot(t.amount) + " GNOT"
		if t.message != "" {
			out += ": " + escape(t.message)
		}
		out += "\n"
		shown++
	}
	return out
}

// formatGnot renders an ugnot amount as GNOT with up to 6 decimals.
func formatGnot(ugnot int64) string {
	whole := ugnot / ugnotPerGnot
	frac := ugnot % ugnotPerGnot
	out := strconv.FormatInt(whole, 10)
	if frac == 0 {
		return out
	}
	digits := strconv.FormatInt(frac, 10)
	digits = strings.Repeat("0", 6-len(digits)) + digits
	return out + "." + strings.TrimRight(digits, "0")
}

// cleanText rejects control characters (and DEL), so values can sit safely in JSON and Markdown.
func cleanText(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			return false
		}
	}
	return true
}

// escape stops user text from turning into Markdown formatting or links.
func escape(s string) string {
	out := ""
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '\\', '`', '*', '_', '[', ']', '<', '>', '#', '|':
			out += "\\"
		}
		out += s[i : i+1] // copy the raw byte so multi-byte UTF-8 stays intact
	}
	return out
}

// jsonString quotes s as a JSON string. Input has already passed cleanText.
func jsonString(s string) string {
	out := `"`
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '"':
			out += `\"`
		case '\\':
			out += `\\`
		default:
			out += s[i : i+1]
		}
	}
	return out + `"`
}
