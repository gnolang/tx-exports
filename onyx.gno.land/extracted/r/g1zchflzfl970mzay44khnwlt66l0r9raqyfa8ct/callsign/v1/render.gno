package callsign

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/g1zchflzfl970mzay44khnwlt66l0r9raqyfa8ct/xid"
)

// Render serves gnoweb pages:
//
//	""            home: totals, latest links and tips
//	"x/<handle>"  an X account's page, with a one-click tip link
//	"tip/<id>"    one tip
//	"attestors"   who can sign attestations
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 2 && parts[0] == "x":
		return renderProfile(parts[1])
	case len(parts) == 2 && parts[0] == "tip":
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return "# Not found"
		}
		return renderTip(id)
	case path == "attestors":
		return renderAttestors()
	}
	return "# Not found\n\n[Back home](" + home() + ")"
}

func home() string { return ":" }

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Callsign\n\n")
	b.WriteString("**Send GNOT to any X account. They claim it with one tweet.**\n\n")
	b.WriteString("Your X handle becomes your Gno.land name (`alice@x`). Tips to accounts that are not on Gno.land yet wait here, ")
	b.WriteString("addressed to the account's permanent X id, until the owner links it.\n\n")

	b.WriteString("| Linked accounts | Tips sent | Volume |\n|---:|---:|---:|\n")
	b.WriteString("| " + strconv.Itoa(linkCount) + " | " + strconv.FormatInt(totalTips, 10) + " | " + formatGNOT(totalValue) + " |\n\n")

	b.WriteString("## Latest links\n\n")
	if len(recent) == 0 {
		b.WriteString("_No one yet. Be the first._\n\n")
	}
	for i := len(recent) - 1; i >= 0 && i >= len(recent)-10; i-- {
		v, ok := get(byUID, recent[i])
		if !ok {
			continue
		}
		id := v.(*Identity)
		if id.Handle == "" {
			continue
		}
		b.WriteString("- [" + xid.Name(id.Handle) + "](" + home() + "x/" + id.Handle + ")\n")
	}

	b.WriteString("\n## Latest tips\n\n")
	n := 0
	tips.ReverseIterate("", "", func(_ string, v any) bool {
		t := v.(Tip)
		b.WriteString("- [" + formatGNOT(t.Amount) + "](" + home() + "tip/" + strconv.FormatUint(t.ID, 10) + ") to @" + t.Handle + ", " + t.Status.String() + "\n")
		n++
		return n >= 10
	})
	if n == 0 {
		b.WriteString("_No tips yet._\n")
	}

	b.WriteString("\n## For builders\n\n")
	b.WriteString("Any realm can use Callsign as an identity and sybil filter:\n\n")
	b.WriteString("```go\nimport \"" + pkgPath() + "\"\n\n")
	b.WriteString("addr := callsign.Resolve(\"alice@x\")       // address or \"\"\n")
	b.WriteString("name := callsign.NameOf(caller)           // \"alice@x\"\n")
	b.WriteString("ok   := callsign.IsVerified(caller, 90)   // linked X account at least 90 days old\n```\n\n")
	b.WriteString("Account age is read from the X id itself, so no oracle is involved in that check. ")
	b.WriteString("See the [attestors](" + home() + "attestors).\n")
	return b.String()
}

func renderProfile(handle string) string {
	h, err := xid.NormalizeHandle(handle)
	if err != nil {
		return "# Not a valid X handle"
	}
	var b strings.Builder
	b.WriteString("# " + xid.Name(h) + "\n\n")
	v, ok := get(byHandle, h)
	if !ok {
		b.WriteString("@" + h + " has not linked an address yet. ")
		b.WriteString("Tips sent from the Callsign app wait for them for 30 days.\n")
		return b.String()
	}
	uid := v.(string)
	idv, _ := get(byUID, uid)
	id := idv.(*Identity)
	n, _ := xid.ParseID(uid)
	now := time.Now().Unix()

	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| X account | [@" + h + "](https://x.com/" + h + ") |\n")
	b.WriteString("| Address | `" + id.Addr.String() + "` |\n")
	b.WriteString("| X account age | " + strconv.FormatInt(xid.AgeDays(n, now), 10) + " days |\n")
	if id.Blue {
		b.WriteString("| X badge | yes |\n")
	}
	b.WriteString("| Received | " + formatGNOT(id.Received) + " in " + strconv.Itoa(id.ReceivedCount) + " tips |\n")
	b.WriteString("| Sent | " + formatGNOT(id.Sent) + " in " + strconv.Itoa(id.SentCount) + " tips |\n")
	b.WriteString("| Proof | [tweet](https://x.com/" + h + "/status/" + id.Tweet + ") |\n\n")

	if to, ready := PendingMove(uid); to != "" {
		b.WriteString("> This account is moving to `" + to.String() + "`. The move can finish after " +
			time.Unix(ready, 0).UTC().Format("2006-01-02 15:04 UTC") + ". Tips wait until then.\n\n")
	}

	b.WriteString("[Tip @" + h + " 1 GNOT](" + txlink.NewLink("SendToHandle").AddArgs("handle", h, "memo", "").SetSend("1000000ugnot").URL() + ")\n")
	return b.String()
}

func renderTip(id uint64) string {
	v, ok := get(tips, tipKey(id))
	if !ok {
		return "# Tip not found"
	}
	t := v.(Tip)
	var b strings.Builder
	b.WriteString("# Tip #" + strconv.FormatUint(t.ID, 10) + "\n\n")
	b.WriteString("**" + formatGNOT(t.Amount) + "** to [@" + t.Handle + "](" + home() + "x/" + t.Handle + "), " + t.Status.String() + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| From | `" + t.From.String() + "` |\n")
	b.WriteString("| X id | " + t.UID + " |\n")
	b.WriteString("| Sent | " + time.Unix(t.CreatedAt, 0).UTC().Format("2006-01-02 15:04 UTC") + " |\n")
	if t.Status == TipHeld {
		b.WriteString("| Refundable after | " + time.Unix(t.ExpiresAt, 0).UTC().Format("2006-01-02 15:04 UTC") + " |\n")
	} else {
		b.WriteString("| Settled | " + time.Unix(t.SettledAt, 0).UTC().Format("2006-01-02 15:04 UTC") + " |\n")
	}
	if t.Memo != "" {
		b.WriteString("\n> " + escape(t.Memo) + "\n")
	}
	return b.String()
}

func renderAttestors() string {
	var b strings.Builder
	b.WriteString("# Attestors\n\n")
	b.WriteString("An attestor checks a public tweet and signs what it saw. The realm accepts a link or a resolve only with ")
	b.WriteString(strconv.Itoa(threshold) + " valid signature(s) from the keys below. Anyone can re-check a link: its proof tweet id is stored on chain.\n\n")
	b.WriteString("Admin: `" + admin.String() + "`\n\n")
	if attestors.Size() == 0 {
		b.WriteString("_None yet._\n")
	}
	attestors.Iterate("", "", func(_ string, v any) bool {
		a := v.(*Attestor)
		b.WriteString("- **" + escape(a.Name) + "** `" + a.PubKey + "`\n")
		return false
	})
	return b.String()
}

// escape keeps user text from injecting markdown links, headings or gnoweb tags.
func escape(s string) string {
	r := strings.NewReplacer("\n", " ", "\r", " ", "[", "\\[", "]", "\\]", "(", "\\(", ")", "\\)", "<", "&lt;", ">", "&gt;", "#", "\\#", "*", "\\*", "_", "\\_", "`", "\\`", "|", "\\|")
	return r.Replace(s)
}

func pkgPath() string { return "gno.land/r/g1zchflzfl970mzay44khnwlt66l0r9raqyfa8ct/callsign/v1" }
