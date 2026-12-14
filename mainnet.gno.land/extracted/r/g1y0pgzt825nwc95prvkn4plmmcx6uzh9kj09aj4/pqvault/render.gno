package pqvault

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/pager/v0"
	"gno.land/r/g1y0pgzt825nwc95prvkn4plmmcx6uzh9kj09aj4/pqid"
)

const pageSize = 20 // balances per page; there is no size parameter

const warning = "**Read before depositing.** Revoking an identity in pqid, or losing its key, leaves its balance " +
	"here for good: nothing and nobody can withdraw it. Coins sent to this realm's address by a plain " +
	"transfer, not through `Deposit`, are not credited to any identity and cannot be withdrawn.\n\n"

// Render serves "" or "?page=N" (overview, balances 20 per page) and
// "<ID>" (one identity).
func Render(path string) string {
	if path != "" && path[0] != '?' {
		return renderIdentity(path)
	}
	var b strings.Builder
	b.WriteString("# pqvault: ugnot released only by a post-quantum signature\n\n")
	b.WriteString("Each identity's ugnot can leave only with a signature by its current SLH-DSA key in ")
	b.WriteString("[pqid](" + strings.TrimPrefix(pqid.RealmPath(), runtime.ChainDomain()) + "), checked by ")
	b.WriteString("`pqid.Authorize`. Anyone may deposit to any active identity, including a standalone one ")
	b.WriteString("with no account. An account key alone cannot withdraw. Not audited.\n\n")
	b.WriteString(warning)

	b.WriteString("## Totals\n\n| | |\n|---|---|\n")
	b.WriteString("| held | " + amt(totalHeld) + " |\n")
	b.WriteString("| deposited (all time) | " + amt(totalDeposited) + " in " + strconv.Itoa(nDeposits) + " deposits |\n")
	b.WriteString("| withdrawn (all time) | " + amt(totalWithdrawn) + " in " + strconv.Itoa(nWithdrawals) + " withdrawals |\n")
	b.WriteString("| identities with a balance | " + strconv.Itoa(balances.Size()) + " |\n\n")

	b.WriteString("## Balances\n\n")
	p := pager.NewPager(balances, pageSize, false)
	p.SizeQueryParam = ""
	page, err := p.GetPageByPath(path)
	if err != nil {
		page = p.GetPage(1)
	}
	if len(page.Items) == 0 {
		b.WriteString("None on this page.\n\n")
	} else {
		b.WriteString("| identity (full ID) | balance | pqid status |\n|---|---|---|\n")
		for _, it := range page.Items {
			b.WriteString("| [" + it.Key + "](" + webPath(it.Key) + ") | " + amt(it.Value.(int64)) + " | " +
				pqid.Status(it.Key) + " |\n")
		}
		b.WriteString("\n" + page.Picker(path) + "\n\n")
	}

	b.WriteString("## Recent activity\n\n")
	writeHistory(&b, "")

	b.WriteString("## How to withdraw\n\n")
	b.WriteString("1. Query `DigestWithdraw(id, to, amount, deadline)` with `vm/qeval`. It returns, in base64, the ")
	b.WriteString("pqid message for payload `withdraw|<to>|<amount>ugnot`, this realm as caller, the identity's ")
	b.WriteString("next nonce for this realm, and the deadline (last valid block height).\n")
	b.WriteString("2. Sign it with the identity's SLH-DSA key, context string `" + pqid.Context + "` ")
	b.WriteString("(`tools/pqsign withdraw` does 1-3).\n")
	b.WriteString("3. Call `Withdraw(id, to, amount, deadline, sig)` from any account, with `sig` base64-encoded.\n")
	return b.String()
}

func renderIdentity(id string) string {
	if pqid.Status(id) == "none" && balanceOf(id) == 0 {
		return "# pqvault\n\nNo such identity. Use `:<g1... address or pq1... ID>`.\n" // the path is not echoed
	}
	var b strings.Builder
	b.WriteString("# pqvault: " + id + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| balance | " + amt(balanceOf(id)) + " |\n")
	b.WriteString("| pqid status | " + pqid.Status(id) + " |\n")
	b.WriteString("| next withdrawal nonce | " + strconv.FormatUint(pqid.RealmNonceOf(id, selfPath), 10) + " |\n\n")
	b.WriteString(warning)
	b.WriteString("## Recent activity\n\n")
	writeHistory(&b, id)
	return b.String()
}

func writeHistory(b *strings.Builder, only string) {
	n := 0
	for _, e := range recentEntries() {
		if only != "" && e.id != only {
			continue
		}
		if n == 0 {
			b.WriteString("| height | kind | identity (full ID) | from / to | amount | authorised by key | nonce |\n|---|---|---|---|---|---|---|\n")
		}
		n++
		key, nonce := "-", "-"
		if e.kind == "withdraw" {
			key = "`" + e.key + "`"
			nonce = strconv.FormatUint(e.nonce, 10)
		}
		b.WriteString("| " + strconv.FormatInt(e.height, 10) + " | " + e.kind + " | [" + e.id + "](" + webPath(e.id) + ") | " +
			string(e.other) + " | " + amt(e.amount) + " | " + key + " | " + nonce + " |\n")
	}
	if n == 0 {
		b.WriteString("None yet.\n")
	}
	b.WriteString("\n")
}

func amt(v int64) string { return strconv.FormatInt(v, 10) + denom }

// webPath returns the gnoweb link to this realm's page for one identity.
func webPath(id string) string {
	return strings.TrimPrefix(selfPath, runtime.ChainDomain()) + ":" + id
}
