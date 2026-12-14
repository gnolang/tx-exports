package vouchpool8

import (
	"strconv"
	"strings"
	"time"
)

// This file serves JSON through Render so a website can read the realm.
//
//	Render("api/posts")        newest posts first, at most 50
//	Render("api/post/<id>")    one post with its deposits, vouchers, flags and proof hash
//	Render("api/me/<address>") eligibility and points for an address
//	Render("api/id/<hash>")    whether a keyed Telegram hash is linked, and to which address

const maxFeedPosts = 50

func renderAPI(path string) string {
	rest := strings.TrimPrefix(path, "api/")

	if rest == "posts" {
		return apiPosts()
	}
	if strings.HasPrefix(rest, "post/") {
		id, err := strconv.Atoi(strings.TrimPrefix(rest, "post/"))
		if err != nil || id < 0 || id >= len(posts) {
			return `{"error":"unknown post"}`
		}
		return apiPost(posts[id])
	}
	if strings.HasPrefix(rest, "id/") {
		h := strings.TrimPrefix(rest, "id/")
		if !validHash(h) {
			return `{"error":"not a valid hash"}`
		}
		a, ok := holderOf[h]
		return `{"linked":` + boolStr(ok) + `,"address":` + jsonStr(a) + `}`
	}
	if strings.HasPrefix(rest, "me/") {
		addr := strings.TrimPrefix(rest, "me/")
		return `{"address":` + jsonStr(addr) +
			`,"eligible":` + boolStr(eligible[addr]) +
			`,"points":` + strconv.FormatInt(points[addr], 10) + `}`
	}
	return `{"error":"unknown route"}`
}

func apiPosts() string {
	now := time.Now().Unix()
	out := `{"now":` + strconv.FormatInt(now, 10) +
		`,"total":` + strconv.Itoa(len(posts)) +
		`,"eligible":` + strconv.Itoa(len(eligible)) +
		`,"posts":[`
	shown := 0
	for i := len(posts) - 1; i >= 0 && shown < maxFeedPosts; i-- {
		p := posts[i]
		if shown > 0 {
			out += ","
		}
		out += `{"id":` + strconv.Itoa(p.ID) +
			`,"author":` + jsonStr(p.Author.String()) +
			`,"title":` + jsonStr(p.Title) +
			`,"vouches":` + strconv.Itoa(p.Vouches) +
			`,"live":` + strconv.Itoa(liveCount(p, now)) +
			`,"released":` + strconv.Itoa(releasedCount(p)) +
			`,"goal":` + strconv.FormatInt(p.Goal, 10) +
			`,"raised":` + strconv.FormatInt(releasedTotal(p), 10) +
			`,"canFund":` + boolStr(fundingBlock(p, now) == "") +
			`,"flags":` + strconv.Itoa(p.Flags) +
			`,"frozen":` + boolStr(p.Frozen) +
			`,"closed":` + boolStr(p.Closed) +
			`,"created":` + strconv.FormatInt(p.CreatedAt, 10) + `}`
		shown++
	}
	return out + "]}"
}

func apiPost(p *Post) string {
	now := time.Now().Unix()
	out := `{"now":` + strconv.FormatInt(now, 10) +
		`,"post":{"id":` + strconv.Itoa(p.ID) +
		`,"author":` + jsonStr(p.Author.String()) +
		`,"title":` + jsonStr(p.Title) +
		`,"body":` + jsonStr(p.Body) +
		`,"proof":` + jsonStr(p.Proof) +
		`,"proofHash":` + jsonStr(p.ProofHash) +
		`,"name":` + jsonStr(p.Name) +
		`,"contact":` + jsonStr(p.Contact) +
		`,"goal":` + strconv.FormatInt(p.Goal, 10) +
		`,"raised":` + strconv.FormatInt(releasedTotal(p), 10) +
		`,"remaining":` + strconv.FormatInt(remainingFor(p), 10) +
		`,"feeBps":` + strconv.FormatInt(FeeBps, 10) +
		`,"locked":` + boolStr(proofLocked(p)) +
		`,"flags":` + strconv.Itoa(p.Flags) +
		`,"flagsNeeded":` + strconv.Itoa(FlagsToFreeze) +
		`,"reviewer":` + jsonStr(verifier.String()) +
		`,"appeal":` + jsonStr(appealName(p.AppealState)) +
		`,"appealReason":` + jsonStr(p.AppealReason) +
		`,"frozen":` + boolStr(p.Frozen) +
		`,"created":` + strconv.FormatInt(p.CreatedAt, 10) +
		`,"vouches":` + strconv.Itoa(p.Vouches) +
		`,"closed":` + boolStr(p.Closed) +
		`,"released":` + strconv.Itoa(releasedCount(p)) +
		`,"maxDeposits":` + strconv.Itoa(MaxReleasedDeposits) +
		`,"canFund":` + boolStr(fundingBlock(p, now) == "") +
		`,"vouchers":[`
	first := true
	for k := range p.Vouchers {
		if !first {
			out += ","
		}
		first = false
		out += jsonStr(k)
	}
	out += `],"flaggers":[`
	firstFlag := true
	for k := range p.Flaggers {
		if !firstFlag {
			out += ","
		}
		firstFlag = false
		out += jsonStr(k)
	}
	out += `],"deposits":[`
	for i, d := range p.Deposits {
		if i > 0 {
			out += ","
		}
		out += `{"id":` + strconv.Itoa(d.ID) +
			`,"donor":` + jsonStr(d.Donor.String()) +
			`,"amount":` + strconv.FormatInt(d.Amount, 10) +
			`,"fee":` + strconv.FormatInt(feeFor(d.Amount), 10) +
			`,"threshold":` + strconv.Itoa(d.Threshold) +
			`,"created":` + strconv.FormatInt(d.CreatedAt, 10) +
			`,"expires":` + strconv.FormatInt(d.CreatedAt+ExpirySeconds, 10) +
			`,"status":` + jsonStr(statusName(d.Status)) + `}`
	}
	return out + "]}}"
}

func statusName(s int) string {
	if s == statusReleased {
		return "released"
	}
	if s == statusReclaimed {
		return "reclaimed"
	}
	return "active"
}

func boolStr(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

// jsonStr returns s as a quoted JSON string. It copies unescaped runs in one
// piece, so multi-byte UTF-8 characters pass through unchanged.
func jsonStr(s string) string {
	out := `"`
	start := 0
	for i := 0; i < len(s); i++ {
		esc := ""
		switch s[i] {
		case '"':
			esc = `\"`
		case '\\':
			esc = `\\`
		case '\n':
			esc = `\n`
		case '\r':
			esc = `\r`
		case '\t':
			esc = `\t`
		default:
			if s[i] < 0x20 {
				esc = " "
			}
		}
		if esc != "" {
			out += s[start:i] + esc
			start = i + 1
		}
	}
	return out + s[start:] + `"`
}
