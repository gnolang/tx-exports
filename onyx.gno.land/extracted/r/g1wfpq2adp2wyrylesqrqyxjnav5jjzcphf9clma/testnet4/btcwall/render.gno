package btcwall

import (
	"strings"

	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcrelay/v2"
)

// Render shows the paid messages, newest first.
func Render(_ string) string {
	tip, _ := btcrelay.Tip()
	var b strings.Builder
	b.WriteString("# Bitcoin wall\n\n")
	b.WriteString("Every message here was paid for in bitcoin. This realm checked each payment itself, ")
	b.WriteString("against Bitcoin headers verified on Gno.land by the relay realm: no bridge, no oracle.\n\n")
	b.WriteString("To post: call `Post(message, sats)`, then pay exactly that many sats to `" + payTo + "` within " +
		u64(PayWindow) + " blocks. Once the payment is in a block the relay knows, anyone calls `Confirm` with its proof.\n\n")
	b.WriteString("Network **" + btcrelay.Network() + "** · relay tip **" + u64(tip) + "** · " + u64(paidCount) + " paid of " +
		u64(count) + " posted\n\n")
	n := 0
	posts.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Note)
		if p.PaidTx == "" {
			return false
		}
		b.WriteString("> " + escape(p.Message) + "\n>\n> — " + u64(p.Sats) + " sats in block " + u64(p.Height) +
			" · tx `" + p.PaidTx[:16] + "…` · post #" + u64(p.ID) + "\n\n")
		n++
		return n >= 50
	})
	if n == 0 {
		b.WriteString("_No paid messages yet._\n")
	}
	return b.String()
}

// escape keeps a message as plain text inside the Markdown page.
func escape(s string) string {
	var b strings.Builder
	for _, r := range s {
		if strings.ContainsRune("\\`*_{}[]()<>#+-.!|~", r) {
			b.WriteByte('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}
