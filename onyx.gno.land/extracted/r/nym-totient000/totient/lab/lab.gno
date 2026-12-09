// Package lab is Totient's Attack Lab. Each attack is a crafted token aimed at
// one rule; TryAttack runs it through the login realm's own Verify, the same
// code Login uses, and records the chain's answer with the block height.
//
// The tokens are signed by a lab key that is not in the key registry, so they
// can never open a session. Attack 0 is an honest token: a control that must
// pass. Attacks are evaluated at the moment they were crafted (labNow), so
// expiry rules test the tokens' own timestamps.
package lab

import (
	"chain/runtime"
	"encoding/hex"
	"strconv"
	"strings"

	totient "gno.land/r/nym-totient000/totient/v1"
)

const loginRealm = "gno.land/r/nym-totient000/totient/v1"

type attack struct {
	Name, What, Expect, Token string
	SessionExpiry             int64
}

type result struct {
	Text   string
	Height int64
	Runs   int
}

var (
	results   = make([]result, len(attacks))
	totalRuns int
	forgeries int // attacks (not the control) that passed: must stay 0
)

// TryAttack runs attack id against the live verifier and returns the result:
// "accepted" or "rejected: <the rule that stopped it>".
func TryAttack(cur realm, id int) string {
	if id < 0 || id >= len(attacks) {
		panic("lab: no attack " + strconv.Itoa(id) + "; ids run from 0 to " + strconv.Itoa(len(attacks)-1))
	}
	text := evaluate(id)
	r := &results[id]
	r.Text = text
	r.Height = runtime.ChainHeight()
	r.Runs++
	totalRuns++
	if id != 0 && text == "accepted" {
		forgeries++
	}
	return text
}

// Evaluate returns what attack id would get, without recording it.
func Evaluate(id int) string {
	if id < 0 || id >= len(attacks) {
		return "no such attack"
	}
	return evaluate(id)
}

func evaluate(id int) string {
	a := attacks[id]
	n, _ := hex.DecodeString(labModulus)
	pub, _ := hex.DecodeString(labSessionPub)
	if err := totient.Verify(a.Token, n, runtime.ChainID(), loginRealm, pub, a.SessionExpiry, labNow); err != nil {
		return "rejected: " + err.Error()
	}
	return "accepted"
}

// passed reports whether a recorded result is what the attack expects.
func passed(id int, text string) bool {
	if id == 0 {
		return text == "accepted"
	}
	return strings.HasPrefix(text, "rejected: ") && strings.Contains(text, attacks[id].Expect)
}

// Count is the number of attacks; ids run from 0 to Count()-1.
func Count() int { return len(attacks) }

// JSON describes every attack and its last recorded run, for apps.
func JSON() string {
	out := `{"chain":` + jsonString(runtime.ChainID()) + `,"labNow":` + strconv.FormatInt(labNow, 10) +
		`,"runs":` + strconv.Itoa(totalRuns) + `,"forgeries":` + strconv.Itoa(forgeries) + `,"attacks":[`
	for i, a := range attacks {
		if i > 0 {
			out += ","
		}
		r := results[i]
		ok := "null"
		if r.Runs > 0 {
			ok = strconv.FormatBool(passed(i, r.Text))
		}
		out += `{"id":` + strconv.Itoa(i) + `,"name":` + jsonString(a.Name) + `,"what":` + jsonString(a.What) +
			`,"expect":` + jsonString(a.Expect) + `,"last":` + jsonString(r.Text) +
			`,"height":` + strconv.FormatInt(r.Height, 10) + `,"runs":` + strconv.Itoa(r.Runs) + `,"ok":` + ok + `}`
	}
	return out + `]}`
}

// Render shows the lab as a table on gnoweb.
func Render(path string) string {
	out := "# Totient Attack Lab\n\n" +
		"Each row is a crafted token run through the login realm's own `Verify`, the code `Login` uses. " +
		"Run one with `TryAttack(id)`; the result and block are recorded here.\n\n" +
		"Forgeries accepted: **" + strconv.Itoa(forgeries) + "** · runs: " + strconv.Itoa(totalRuns) + "\n\n" +
		"| id | Attack | Chain's answer | Block |\n| --- | --- | --- | --- |\n"
	for i, a := range attacks {
		r := results[i]
		ans, blk := "not run yet", "–"
		if r.Runs > 0 {
			ans, blk = r.Text, strconv.FormatInt(r.Height, 10)
		}
		out += "| " + strconv.Itoa(i) + " | " + mdEscape(a.Name) + " | " + mdEscape(ans) + " | " + blk + " |\n"
	}
	return out
}

func mdEscape(s string) string {
	return strings.ReplaceAll(strings.ReplaceAll(s, "|", "\\|"), "\n", " ")
}

func jsonString(s string) string {
	const hexd = "0123456789abcdef"
	out := make([]byte, 0, len(s)+2)
	out = append(out, '"')
	for _, r := range s {
		switch {
		case r == '"' || r == '\\':
			out = append(out, '\\', byte(r))
		case r < 0x20 || r == 0x7f:
			out = append(out, '\\', 'u', '0', '0', hexd[r>>4], hexd[r&0xf])
		default:
			out = append(out, string(r)...)
		}
	}
	return string(append(out, '"'))
}
