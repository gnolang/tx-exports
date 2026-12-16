package vault

import (
	"strconv"
	"strings"

	"gno.land/p/nt/mdalert/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/svg/v0"

	"gno.land/r/g1sxp3p0hkwr6kx8tl59qfx4chk0gs0vgqr79m4j/xorealm/v1/hub"
)

// ---- reads (non-crossing; free with vm/qeval) ----

// Count returns the number of vaults.
func Count() int { return vaults.Size() }

// Status returns vault id's balance, lifetime total paid, strikes, whether
// it is frozen, and whether a payment is held for review and still within
// ReviewTTL (an expired hold reports false; the next proposal clears it).
// Panics: "vault: unknown vault".
func Status(id int) (balance, lifetimePaid int64, strikes int, frozen, held bool) {
	v := get(id)
	return v.balance, v.LifetimePaid, v.strikes, v.frozen, v.heldNow(now())
}

// Preview returns the 64 feature bits (hex) and the verdict the vault would
// give now for paying amount ugnot to to, without checking limits or
// changing state. Panics: "vault: unknown vault", "vault: bad amount/balance"
// (amount must be between 1 and the balance), "vault: wallet model not registered".
func Preview(id int, to address, amount int64) (featuresHex string, verdict string) {
	v := get(id)
	f := v.featuresFor(canon(to).String(), amount, now())
	_, d := judge(walletModel(), f)
	return toHex(f), verdictNames[d]
}

// ReceiptInfo returns receipt n of vault id: verdict, outcome, amount,
// recipient, feature bits (hex), scores and counterfactual.
// Panics: "vault: unknown vault", "vault: receipt not found".
func ReceiptInfo(id, n int) (verdict, outcome string, amount int64, to, featuresHex, scores, counterfactual string) {
	r := receiptOf(get(id), n)
	return verdictNames[r.verdict], r.outcome, r.amount, r.to.String(), toHex(r.feat), hub.JoinInts(r.scores), r.cf
}

// Replay re-runs the pinned wallet model and the vault policy on receipt n's
// stored feature bits and returns "verdict=<V> scores=<a>,<r>,<b>". It equals
// the receipt's verdict whenever the model is unchanged, which the pin
// guarantees. Panics: "vault: unknown vault", "vault: receipt not found".
func Replay(id, n int) string {
	r := receiptOf(get(id), n)
	scores, d := judge(r.modelID, r.feat)
	return "verdict=" + verdictNames[d] + " scores=" + hub.JoinInts(scores)
}

func receiptOf(v *vault, n int) *receipt {
	if n < 1 || n > v.nReceipt || n <= v.nReceipt-MaxReceipts {
		panic("vault: receipt not found")
	}
	return v.receipts[(n-1)%MaxReceipts]
}

func toHex(s string) string {
	const digits = "0123456789abcdef"
	b := make([]byte, 2*len(s))
	for i := 0; i < len(s); i++ {
		b[2*i] = digits[s[i]>>4]
		b[2*i+1] = digits[s[i]&15]
	}
	return string(b)
}

func i64(x int64) string { return strconv.FormatInt(x, 10) }

// ---- Render ----

var (
	router   = mux.NewRouter()
	selfPath string
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	router.HandleFunc("", renderHome)
	router.HandleFunc("vault/{id}", renderVault)
	router.HandleFunc("vault/{id}/receipt/{n}", renderReceipt)
}

// Render returns the home page (""), a vault dashboard ("vault/<id>") or a
// receipt ("vault/<id>/receipt/<n>").
func Render(path string) string { return router.Render(path) }

// canonical parses a decimal ID and rejects other spellings ("+1", "01").
func canonical(s string) (int, bool) {
	n, err := strconv.Atoi(s)
	return n, err == nil && strconv.Itoa(n) == s && n > 0
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# XORealm vault\n\n")
	b.WriteString("Agent payments with hard limits and an on-chain AI reviewer. The owner sets per-payment, daily and lifetime caps, confirms recipients and leases an agent. Inside those limits, a neural net (the Model Hub's wallet model, pinned by SHA-256 `" + WalletModelSha256[:16] + "…`) sorts each proposal: **ALLOW** pays, **REVIEW** waits for the owner, **BLOCK** refuses. Every decision has a receipt you can replay for free.\n\n")
	b.WriteString(strconv.Itoa(vaults.Size()) + " vault(s). Latest:\n\n| Vault | Owner | Balance (ugnot) | Paid | Status |\n|---|---|---|---|---|\n")
	vaults.ReverseIterateByOffset(0, 20, func(k string, x any) bool {
		v := x.(*vault)
		b.WriteString("| [" + strconv.Itoa(v.id) + "](" + strings.TrimPrefix(selfPath, "gno.land") + ":vault/" + strconv.Itoa(v.id) + ") | " + v.owner.String() + " | " +
			i64(v.balance) + " | " + i64(v.LifetimePaid) + " | " + statusWord(v) + " |\n")
		return false
	})
	res.Write(b.String())
}

// outcomeOf returns a receipt's outcome as of time t: a held payment past
// ReviewTTL reads as expired before the next proposal records it.
func (v *vault) outcomeOf(r *receipt, t int64) string {
	if v.pending != nil && v.pending.receiptNo == r.no && !v.heldNow(t) {
		return "expired without owner approval"
	}
	return r.outcome
}

func statusWord(v *vault) string {
	switch {
	case v.frozen:
		return "frozen"
	case v.heldNow(now()):
		return "payment held for review"
	case v.agent == "":
		return "no agent"
	}
	return "active"
}

// meter draws a used/limit bar as an SVG image.
func meter(label string, used, limit int64) string {
	w := int64(0)
	if limit > 0 {
		w = used * 300 / limit
	}
	if w > 300 {
		w = 300
	}
	c := svg.NewCanvas(300, 14)
	c.Append(svg.NewRectangle(0, 0, 300, 14, "#e5e7eb"))
	c.Append(svg.NewRectangle(0, 0, int(w), 14, "#2563eb"))
	return "**" + label + "**: " + i64(used) + " / " + i64(limit) + " ugnot  \n" + c.Render(label) + "\n\n"
}

func renderVault(res *mux.ResponseWriter, req *mux.Request) {
	id, ok := canonical(req.GetVar("id"))
	if !ok || !vaults.Has(key(id)) {
		res.Write("# Vault not found\n")
		return
	}
	v := get(id)
	t := now()
	_, daySum, newSum, _ := v.Window(t, "")
	var b strings.Builder
	b.WriteString("# Vault " + strconv.Itoa(id) + "\n\n")
	b.WriteString("| | |\n|---|---|\n| Owner | " + v.owner.String() + " |\n")
	agent := "none"
	if v.agent != "" {
		agent = v.agent.String() + " (lease until unix " + i64(v.leaseUntil) + ")"
	}
	b.WriteString("| Agent | " + agent + " |\n| Balance | " + i64(v.balance) + " ugnot |\n| Status | " + statusWord(v) +
		" |\n| Strikes | " + strconv.Itoa(v.strikes) + " of " + strconv.Itoa(StrikeLimit) + " |\n\n")
	b.WriteString("## Limits\n\n")
	b.WriteString("Per payment: " + i64(v.PerTx) + " ugnot. Recipients per 24h: " + strconv.Itoa(v.RecipientsPerDay) + ".\n\n")
	b.WriteString(meter("Paid in the last 24h", daySum, v.PerDay))
	b.WriteString(meter("Paid to unconfirmed recipients in the last 24h", newSum, v.NewPerDay))
	b.WriteString(meter("Paid in total (lifetime cap)", v.LifetimePaid, v.Lifetime))
	b.WriteString("## Confirmed recipients\n\n")
	if len(v.Confirmed) == 0 {
		b.WriteString("None yet.\n\n")
	}
	for _, x := range v.Confirmed {
		b.WriteString("- " + x + "\n")
	}
	if v.pending != nil && !v.heldNow(t) {
		b.WriteString("\nA held payment (receipt " + strconv.Itoa(v.pending.receiptNo) + ") passed its 24 hours without approval; the next proposal clears it.\n")
	}
	if v.heldNow(t) {
		p := v.pending
		b.WriteString("\n" + mdalert.Warning("Payment held for your review",
			i64(p.amount)+" ugnot to "+p.to.String()+" (receipt "+strconv.Itoa(p.receiptNo)+"). "+
				"[Approve]("+selfPath+"$help&func=Approve&id="+strconv.Itoa(id)+"&receiptNo="+strconv.Itoa(p.receiptNo)+") · "+
				"[Cancel]("+selfPath+"$help&func=Cancel&id="+strconv.Itoa(id)+"&receiptNo="+strconv.Itoa(p.receiptNo)+")") + "\n")
	}
	b.WriteString("\n## Decisions\n\n| Receipt | Verdict | Amount | To | Outcome |\n|---|---|---|---|---|\n")
	for n := v.nReceipt; n > 0 && n > v.nReceipt-MaxReceipts; n-- {
		r := receiptOf(v, n)
		b.WriteString("| [" + strconv.Itoa(n) + "](" + strings.TrimPrefix(selfPath, "gno.land") + ":vault/" + strconv.Itoa(id) + "/receipt/" + strconv.Itoa(n) + ") | " +
			verdictNames[r.verdict] + " | " + i64(r.amount) + " | " + r.to.String() + " | " + v.outcomeOf(r, t) + " |\n")
	}
	res.Write(b.String())
}

func renderReceipt(res *mux.ResponseWriter, req *mux.Request) {
	id, ok1 := canonical(req.GetVar("id"))
	n, ok2 := canonical(req.GetVar("n"))
	if !ok1 || !ok2 || !vaults.Has(key(id)) {
		res.Write("# Receipt not found\n")
		return
	}
	v := get(id)
	if n > v.nReceipt || n <= v.nReceipt-MaxReceipts {
		res.Write("# Receipt not found\n")
		return
	}
	r := receiptOf(v, n)
	var b strings.Builder
	b.WriteString("# Vault " + strconv.Itoa(id) + ", receipt " + strconv.Itoa(n) + "\n\n")
	msg := i64(r.amount) + " ugnot to " + r.to.String() + ": " + v.outcomeOf(r, now()) + "."
	switch r.verdict {
	case Allow:
		b.WriteString(mdalert.Success("ALLOW", msg))
	case Review:
		b.WriteString(mdalert.Warning("REVIEW", msg))
	default:
		b.WriteString(mdalert.Caution("BLOCK", msg))
	}
	b.WriteString("\n\n| | |\n|---|---|\n")
	b.WriteString("| Scores (ALLOW, REVIEW, BLOCK) | " + hub.JoinInts(r.scores) + " |\n")
	b.WriteString("| Policy | BLOCK or REVIEW win ties; ALLOW needs a lead of " + strconv.Itoa(AllowMargin) + "; a lookalike recipient is never ALLOWed |\n")
	b.WriteString("| Recipient confirmed | " + strconv.FormatBool(r.confirmed) + " |\n")
	b.WriteString("| Model | hub model " + strconv.Itoa(r.modelID) + ", SHA-256 `" + WalletModelSha256 + "` |\n")
	b.WriteString("| Time / height | unix " + i64(r.time) + " / " + i64(r.height) + " |\n")
	if r.cf != "" {
		b.WriteString("| What would change the verdict | " + r.cf + " (measured by re-running the model) |\n")
	}
	b.WriteString("\n## Features that were on\n\n")
	var on []string
	for i := 0; i < NFeatures; i++ {
		if (r.feat[i/8]>>uint(i%8))&1 == 1 {
			on = append(on, featureNames[i])
		}
	}
	if len(on) == 0 {
		b.WriteString("None.\n")
	}
	for _, x := range on {
		b.WriteString("- " + x + "\n")
	}
	b.WriteString("\n## Replay it\n\nFree, read-only, from any RPC node:\n\n```\n" +
		"gnokey query vm/qeval -remote <RPC> -data '" + selfPath + ".Replay(" + strconv.Itoa(id) + ", " + strconv.Itoa(n) + ")'\n" +
		"gnokey query vm/qeval -remote <RPC> -data '" + hubPath() + ".Eval(" + strconv.Itoa(r.modelID) + ", \"" + toHex(r.feat) + "\")'\n```\n")
	res.Write(b.String())
}

func hubPath() string {
	return strings.TrimSuffix(selfPath, "/apps/vault") + "/hub"
}
