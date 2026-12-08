package invoices

import (
	"gno.land/p/onbloc/json/v0"
	storage "gno.land/r/g16dkfhygf8ud3r3hn30dpw3vzh2yurxmqzqtt37/invoices"
)

// JSON for apps. Render is for people; these are for code. Rules:
//   - amounts (int64) are strings: the package stores numbers as float64, and
//     JS clients lose precision past 2^53 anyway;
//   - ids, bps, heights and enums are numbers (small enough for float64);
//   - derived facts (expired, remaining, status text) are included so the app
//     does not have to re-implement the rules.

// InvoiceJSON is one invoice, or "null" if it is not stored.
func (reader) InvoiceJSON(id uint64) string {
	inv, ok := storage.Get(id)
	if !ok {
		return "null"
	}
	return encode(invoiceNode(inv))
}

// StateJSON is the realm-wide state: version, config, assets, counters.
func (reader) StateJSON() string {
	cfg := storage.GetConfig()
	return encode(json.Builder().
		WriteString("version", storage.CurrentVersion()).
		WriteBool("paused", storage.IsPaused()).
		WriteNumber("count", float64(storage.Count())).
		WriteString("lastId", itoa(storage.LastID())).
		WriteObject("config", func(c *json.NodeBuilder) {
			c.WriteNumber("feeBps", float64(cfg.FeeBps)).
				WriteString("feeRecipient", string(cfg.FeeRecipient)).
				WriteNumber("maxOperatorBps", float64(cfg.MaxOperatorBps)).
				WriteNumber("cleanupWindow", float64(cfg.CleanupWindow))
		}).
		WriteArray("assets", func(a *json.ArrayBuilder) {
			for _, d := range storage.AllowedDenoms() {
				a.WriteString(d)
			}
		}).
		Node())
}

func invoiceNode(inv storage.Invoice) *json.Node {
	exp := expired(inv)
	open := inv.Status == storage.StatusOpen
	remaining := inv.Amount - inv.Paid
	payable := open && !exp && remaining > 0

	b := json.Builder().
		WriteNumber("id", float64(inv.ID)).
		WriteString("merchant", string(inv.Merchant)).
		WriteString("denom", inv.Denom).
		WriteBool("isToken", isToken(inv.Denom)).
		WriteString("amount", i64(inv.Amount)).
		WriteString("paid", i64(inv.Paid)).
		WriteString("remaining", i64(remaining)).
		WriteString("minPay", i64(inv.MinPay)).
		WriteNumber("status", float64(inv.Status)).
		WriteString("statusText", inv.Status.String()).
		WriteBool("expired", exp).
		WriteBool("payable", payable)
	if payable {
		b.WriteString("payRest", i64(rates(inv).Gross(remaining)))
	} else {
		b.WriteNull("payRest")
	}
	return b.
		WriteObject("deadline", func(d *json.NodeBuilder) {
			d.WriteNumber("kind", float64(inv.DeadlineKind)).
				WriteNumber("value", float64(inv.Deadline))
		}).
		WriteNumber("feeMode", float64(inv.FeeMode)).
		WriteNumber("protocolBps", float64(inv.ProtocolBps)).
		WriteString("operator", string(inv.Operator)).
		WriteNumber("operatorBps", float64(inv.OperatorBps)).
		WriteArray("payTo", func(a *json.ArrayBuilder) {
			for i, to := range inv.PayTo {
				a.WriteObject(func(o *json.NodeBuilder) {
					o.WriteString("address", string(to)).
						WriteNumber("bps", float64(inv.PayBps[i]))
				})
			}
		}).
		WriteArray("payers", func(a *json.ArrayBuilder) {
			for _, p := range inv.Payers {
				a.WriteString(string(p))
			}
		}).
		WriteObject("details", func(d *json.NodeBuilder) {
			for _, k := range sortedKeys(inv.Details) {
				d.WriteString(k, jsonSafe(inv.Details[k]))
			}
		}).
		WriteNumber("closedAt", float64(inv.ClosedAt)).
		Node()
}

// jsonSafe works around a quirk of the json package: it writes control
// characters (below 0x20) as Go escapes like \x01, which is not valid JSON, and
// a merchant's detail values are free text. Replace them with a space. (Quotes,
// backslashes, newlines and UTF-8 are encoded correctly by the package.)
func jsonSafe(s string) string {
	b := []byte(s)
	for i, c := range b {
		if c < 0x20 {
			b[i] = ' '
		}
	}
	return string(b)
}

func encode(n *json.Node) string {
	out, err := json.Marshal(n)
	if err != nil {
		panic("v0: json: " + err.Error())
	}
	return string(out)
}
