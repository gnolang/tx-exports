// Package bounty is a bounty board. Someone posts a task and locks a reward in native GNOT.
// Others submit their work before the deadline. The poster picks one submission and the reward
// is paid to its author. If nobody is picked, the poster can take the reward back after the deadline.
package bounty

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	denom            = "ugnot"
	ugnotPerGnot     = 1000000
	maxTitleLen      = 80
	maxDescLen       = 500
	maxSubmissionLen = 500
	minDurationSecs  = 60
	maxDurationSecs  = 30 * 24 * 3600
	maxSubmissions   = 25
	listLimit        = 20
)

// Panic messages. Kept as constants so tests and clients can match them.
const (
	errTitle         = "title must be 1-80 printable characters"
	errDescription   = "description must be at most 500 printable characters"
	errDuration      = "duration must be between 60 seconds and 30 days"
	errUnknown       = "unknown bounty"
	errNotUserCall   = "only direct user calls (maketx call) are accepted"
	errPayment       = "send exactly one coin denomination: ugnot, amount greater than zero"
	errClosed        = "this bounty is no longer accepting submissions"
	errPoster        = "the poster cannot submit to their own bounty"
	errAlreadySent   = "you already submitted to this bounty"
	errSubmission    = "submission must be 1-500 printable characters"
	errFull          = "this bounty already has the maximum number of submissions"
	errNotPoster     = "only the poster can do this"
	errSettled       = "this bounty has already been settled"
	errNoSubmission  = "unknown submission"
	errStillOpen     = "the deadline has not passed yet"
	errHasSubmission = "pick a winner instead: this bounty has submissions"
)

type submission struct {
	author address
	text   string
	at     int64
}

// Bounty is one task with a locked reward.
type Bounty struct {
	id          int
	poster      address
	title       string
	description string
	reward      int64 // ugnot locked in at creation
	deadline    int64 // unix seconds, block time
	subs        []*submission
	settled     string // "", "awarded" or "refunded"
	winner      address
}

// bounties[i] has id i+1.
var bounties []*Bounty

// Post creates a bounty and locks the ugnot attached to this call as its reward.
// durationSecs is how long people have to submit work.
func Post(cur realm, title, description string, durationSecs int64) int {
	// These two checks must stay together: OriginSend() describes the coins attached to the
	// transaction, which reach this realm only when the caller is a plain user account.
	if !cur.Previous().IsUserCall() {
		panic(errNotUserCall)
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) <= 0 {
		panic(errPayment)
	}
	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitleLen || !cleanText(title) {
		panic(errTitle)
	}
	if len(description) > maxDescLen || !cleanText(description) {
		panic(errDescription)
	}
	if durationSecs < minDurationSecs || durationSecs > maxDurationSecs {
		panic(errDuration)
	}
	id := len(bounties) + 1
	bounties = append(bounties, &Bounty{
		id:          id,
		poster:      cur.Previous().Address(),
		title:       title,
		description: description,
		reward:      sent.AmountOf(denom),
		deadline:    time.Now().Unix() + durationSecs,
	})
	return id
}

// Submit adds the caller's work to bounty id. One submission per account, before the deadline.
func Submit(cur realm, id int, text string) {
	b := mustGet(id)
	if b.state(time.Now().Unix()) != "open" {
		panic(errClosed)
	}
	who := cur.Previous().Address()
	if who == b.poster {
		panic(errPoster)
	}
	text = strings.TrimSpace(text)
	if text == "" || len(text) > maxSubmissionLen || !cleanText(text) {
		panic(errSubmission)
	}
	if len(b.subs) >= maxSubmissions {
		panic(errFull)
	}
	for _, s := range b.subs {
		if s.author == who {
			panic(errAlreadySent)
		}
	}
	b.subs = append(b.subs, &submission{author: who, text: text, at: time.Now().Unix()})
}

// Award pays the reward to the author of submission number n (1 is the first) and settles the bounty.
// Only the poster can do this, and only while the bounty is not settled.
func Award(cur realm, id int, n int) {
	b := mustGet(id)
	if cur.Previous().Address() != b.poster {
		panic(errNotPoster)
	}
	if b.settled != "" {
		panic(errSettled)
	}
	if n < 1 || n > len(b.subs) {
		panic(errNoSubmission)
	}
	winner := b.subs[n-1].author
	b.settled = "awarded" // effects before the transfer
	b.winner = winner
	pay(cur, winner, b.reward)
}

// Refund returns the reward to the poster after the deadline, when no submission was picked.
func Refund(cur realm, id int) {
	b := mustGet(id)
	if cur.Previous().Address() != b.poster {
		panic(errNotPoster)
	}
	if b.settled != "" {
		panic(errSettled)
	}
	if time.Now().Unix() < b.deadline {
		panic(errStillOpen)
	}
	if len(b.subs) > 0 {
		panic(errHasSubmission)
	}
	b.settled = "refunded" // effects before the transfer
	pay(cur, b.poster, b.reward)
}

// BountyCount returns how many bounties exist.
func BountyCount() int {
	return len(bounties)
}

// BountyJSON returns bounty id as a JSON object string (read-only).
func BountyJSON(id int) string {
	return mustGet(id).json(time.Now().Unix())
}

// SubmissionsJSON returns the submissions of bounty id as a JSON array string (read-only).
func SubmissionsJSON(id int) string {
	b := mustGet(id)
	out := "["
	for i, s := range b.subs {
		if i > 0 {
			out += ","
		}
		out += "{" +
			`"number":` + strconv.Itoa(i+1) + "," +
			`"author":` + jsonString(s.author.String()) + "," +
			`"text":` + jsonString(s.text) +
			"}"
	}
	return out + "]"
}

// ListJSON returns the newest bounties (at most 20) as a JSON array string.
func ListJSON() string {
	now := time.Now().Unix()
	out := "["
	shown := 0
	for i := len(bounties) - 1; i >= 0 && shown < listLimit; i-- {
		if shown > 0 {
			out += ","
		}
		out += bounties[i].json(now)
		shown++
	}
	return out + "]"
}

// Render shows the bounty list at the root path and one bounty at "<id>".
func Render(path string) string {
	if path == "" {
		return renderList()
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(bounties) {
		return "# Bounty not found\n\nUse a numeric bounty id, for example `:1`.\n"
	}
	return renderBounty(bounties[id-1])
}

// ---- internals ----------------------------------------------------------

func mustGet(id int) *Bounty {
	if id < 1 || id > len(bounties) {
		panic(errUnknown)
	}
	return bounties[id-1]
}

func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// state is "open", "expired" (deadline passed, nothing decided yet), "awarded" or "refunded".
func (b *Bounty) state(now int64) string {
	if b.settled != "" {
		return b.settled
	}
	if now < b.deadline {
		return "open"
	}
	return "expired"
}

func (b *Bounty) json(now int64) string {
	remaining := int64(0)
	if now < b.deadline {
		remaining = b.deadline - now
	}
	winner := ""
	if b.settled == "awarded" {
		winner = b.winner.String()
	}
	return "{" +
		`"id":` + strconv.Itoa(b.id) + "," +
		`"poster":` + jsonString(b.poster.String()) + "," +
		`"title":` + jsonString(b.title) + "," +
		`"description":` + jsonString(b.description) + "," +
		`"reward":` + strconv.FormatInt(b.reward, 10) + "," +
		`"deadline":` + strconv.FormatInt(b.deadline, 10) + "," +
		`"secondsRemaining":` + strconv.FormatInt(remaining, 10) + "," +
		`"submissions":` + strconv.Itoa(len(b.subs)) + "," +
		`"status":` + jsonString(b.state(now)) + "," +
		`"winner":` + jsonString(winner) +
		"}"
}

func renderList() string {
	out := "# Bounties\n\n"
	if len(bounties) == 0 {
		return out + "No bounties yet.\n"
	}
	now := time.Now().Unix()
	shown := 0
	for i := len(bounties) - 1; i >= 0 && shown < listLimit; i-- {
		b := bounties[i]
		out += "- **#" + strconv.Itoa(b.id) + "** " + escape(b.title) + " - " + formatGnot(b.reward) + " GNOT, " +
			strconv.Itoa(len(b.subs)) + " submission(s), " + b.state(now) + "\n"
		shown++
	}
	return out
}

func renderBounty(b *Bounty) string {
	now := time.Now().Unix()
	out := "# " + escape(b.title) + "\n\n"
	if b.description != "" {
		out += escape(b.description) + "\n\n"
	}
	out += "- **Reward:** " + formatGnot(b.reward) + " GNOT\n"
	out += "- **Status:** " + b.state(now) + "\n"
	if b.state(now) == "open" {
		out += "- Time left: " + strconv.FormatInt(b.deadline-now, 10) + " seconds\n"
	}
	out += "- Poster: " + b.poster.String() + "\n"
	if b.settled == "awarded" {
		out += "- Winner: " + b.winner.String() + "\n"
	}
	out += "\n"
	if len(b.subs) == 0 {
		return out + "No submissions yet.\n"
	}
	out += "## Submissions\n\n"
	for i, s := range b.subs {
		out += strconv.Itoa(i+1) + ". " + escape(s.text) + " - " + s.author.String() + "\n"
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
