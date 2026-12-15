package coalcore3

import (
	"strconv"
	"strings"
)

// RenderCtx carries the realm-side facts a page needs, read live at render time.
type RenderCtx struct {
	RealmPath   string // e.g. gno.land/r/<addr>/coalmine3
	QrcPath     string // gno.land/r/<addr>/coalqrc
	Network     string // e.g. "TESTNET (onyx-1)"
	ChainID     string
	Height      int64
	Bank        int64  // realm ugnot balance (banker, live)
	TripSource  string // human text: where the trip height comes from
	PendingTrip int64  // trip height seen at the source but not yet synced (0 = none)
	Banner      string // optional banner line (DRILL warning)
	SealOf      func(addr address) SealInfo
}

func i64(n int64) string  { return strconv.FormatInt(n, 10) }
func u64(n uint64) string { return strconv.FormatUint(n, 10) }

func gnot(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	f := strconv.FormatInt(ugnot%1000000, 10)
	for len(f) < 6 {
		f = "0" + f
	}
	f = strings.TrimRight(f, "0")
	s := strconv.FormatInt(ugnot/1000000, 10)
	if f != "" {
		s += "." + f
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}

func short(s string) string {
	if len(s) <= 16 {
		return s
	}
	return s[:8] + "…" + s[len(s)-6:]
}

// pageArg parses "<name>" or "<name>/<n>" (n >= 1) into a zero-based page.
func pageArg(path, name string) (int, bool) {
	if path == name {
		return 0, true
	}
	if !strings.HasPrefix(path, name+"/") {
		return 0, false
	}
	n, err := strconv.Atoi(strings.TrimPrefix(path, name+"/"))
	if err != nil || n < 1 || n > 1000000 {
		return 0, false
	}
	return n - 1, true
}

// Render dispatches Render(path). Paths:
//
//	""  overview · account/<addr> · outflow/<id> · thieves[/page] · outflows[/page]
//	accounts[/page] · ai (JSON) · ai/account/<addr> (JSON)
//
// Every list is paged (PageSize rows) through avl offsets: no unbounded loops.
func (v *Vault) Render(path string, ctx RenderCtx) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return v.renderHome(ctx)
	case path == "ai":
		return v.JSON(ctx)
	case strings.HasPrefix(path, "ai/account/"):
		return v.AccountJSON(address(strings.TrimPrefix(path, "ai/account/")), ctx)
	case strings.HasPrefix(path, "account/"):
		return v.renderAccount(address(strings.TrimPrefix(path, "account/")), ctx)
	case strings.HasPrefix(path, "outflow/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "outflow/"), 10, 64)
		if err != nil {
			return "# Not found\n\nBad outflow id.\n"
		}
		return v.renderOutflow(id, ctx)
	}
	if p, ok := pageArg(path, "thieves"); ok {
		return v.renderThieves(ctx, p)
	}
	if p, ok := pageArg(path, "outflows"); ok {
		return v.renderOutflows(ctx, p)
	}
	if p, ok := pageArg(path, "accounts"); ok {
		return v.renderAccounts(ctx, p)
	}
	return "# Not found\n\nUnknown path `" + path + "`. Try [the overview](" + v.link(ctx, "") + ").\n"
}

func (v *Vault) link(ctx RenderCtx, sub string) string {
	p := ctx.RealmPath
	if i := strings.Index(p, "/"); i >= 0 {
		p = p[i:] // gnoweb paths start at /r/...
	}
	if sub == "" {
		return p
	}
	return p + ":" + sub
}

func (v *Vault) qrcLink(ctx RenderCtx, sub string) string {
	p := ctx.QrcPath
	if i := strings.Index(p, "/"); i >= 0 {
		p = p[i:]
	}
	if sub == "" {
		return p
	}
	return p + ":" + sub
}

func (v *Vault) header(ctx RenderCtx, title string) string {
	var b strings.Builder
	b.WriteString("# " + title + "\n\n")
	if ctx.Banner != "" {
		b.WriteString("> " + ctx.Banner + "\n\n")
	}
	b.WriteString("**" + v.cfg.Label + "** vault · network **" + ctx.Network + "** · block " + i64(ctx.Height) + " (LIVE)\n\n")
	return b.String()
}

func (v *Vault) tripLine(ctx RenderCtx) string {
	switch {
	case v.Tripped(ctx.Height):
		return "TRIPPED at block " + i64(v.tripHeight) + " (" + ctx.TripSource + "). Curve-key withdrawals are closed; every unsettled request voids on Settle."
	case ctx.PendingTrip > 0:
		return "TRIPPED at the source at block " + i64(ctx.PendingTrip) + " (" + ctx.TripSource + "); this vault records it on its next transaction."
	}
	return "not tripped (" + ctx.TripSource + ")."
}

func (v *Vault) sealOf(ctx RenderCtx, addr address) SealInfo {
	if ctx.SealOf == nil {
		return SealInfo{}
	}
	return ctx.SealOf(addr)
}

func (v *Vault) renderHome(ctx RenderCtx) string {
	t := v.Totals()
	var b strings.Builder
	b.WriteString(v.header(ctx, "Coalmine vault: my key is public, my coins are not"))
	b.WriteString("Coins held here leave only two ways: a curve-key withdrawal that waits " + i64(v.cfg.W) +
		" blocks and is voided if the seed holder seals the account in [coalqrc](" + v.qrcLink(ctx, "") +
		"), or a Lamport spend authorised by coalqrc after the seal is final. A curve-key Request on a sealed account or on a tripped vault " +
		"moves nothing and is recorded in the Hall of Thieves.\n\n")
	b.WriteString("## Status (LIVE)\n\n| | |\n|---|---|\n")
	b.WriteString("| Trip | " + v.tripLine(ctx) + " |\n")
	b.WriteString("| Bank balance (banker) | " + gnot(ctx.Bank) + " |\n")
	b.WriteString("| Owed to accounts (free + pending) | " + gnot(t.Liabilities) + " |\n")
	backed := "yes"
	if ctx.Bank < t.Liabilities {
		backed = "NO"
	}
	b.WriteString("| Fully backed | " + backed + " |\n")
	b.WriteString("| Pending outflows | " + gnot(t.Pending) + " |\n")
	b.WriteString("| Paid out (all time) | " + gnot(t.PaidOut) + " |\n")
	b.WriteString("| Accounts / published keys | " + strconv.Itoa(t.Accounts) + " / " + strconv.Itoa(t.Published) + " |\n")
	b.WriteString("| Hall of Thieves entries | " + strconv.Itoa(t.Thieves) + " |\n\n")
	b.WriteString("Parameters: settle delay W = " + i64(v.cfg.W) + " blocks, at most " + strconv.Itoa(v.cfg.MaxPending) + " pending outflows per account. Seals, commits and rescues live in [coalqrc](" + v.qrcLink(ctx, "") + ").\n\n")

	pubs := v.PublishedAccounts(0, 10)
	if len(pubs) > 0 {
		b.WriteString("## Published keys\n\nThese private keys are public on purpose. Try to take the coins: [how](" + v.link(ctx, "thieves") + ").\n\n")
		for _, a := range pubs {
			av := v.Account(a)
			s := v.sealOf(ctx, a)
			state := "unsealed"
			if s.Bound {
				state = "sealed (" + s.Kind + ")"
			}
			b.WriteString("- [" + string(a) + "](" + v.link(ctx, "account/"+string(a)) + "): " + gnot(av.Balance) + ", " + state +
				", " + strconv.Itoa(av.Attempts) + " attempts, " + strconv.Itoa(av.Refused) + " with the valid key, all refused\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Recent outflows (RECORDED)\n\n")
	outs := v.Outflows(0, 10)
	if len(outs) == 0 {
		b.WriteString("None yet.\n\n")
	} else {
		b.WriteString(outflowTable(v, ctx, outs))
		b.WriteString("[all outflows](" + v.link(ctx, "outflows") + ")\n\n")
	}

	b.WriteString("## Pages\n\n")
	b.WriteString("- [Hall of Thieves](" + v.link(ctx, "thieves") + ")\n")
	b.WriteString("- [Accounts](" + v.link(ctx, "accounts") + ")\n")
	b.WriteString("- [Seal an account in coalqrc](" + v.qrcLink(ctx, "") + ")\n")
	b.WriteString("- Your account: `" + v.link(ctx, "account/<your g1 address>") + "`\n")
	b.WriteString("- Machine-readable: [ai](" + v.link(ctx, "ai") + ")\n")
	b.WriteString("- All functions with forms: [$help](" + v.link(ctx, "") + "$help)\n\n")
	b.WriteString("## Settle a matured outflow\n\nAnyone may settle. A sealed account or a tripped vault voids instead of paying.\n\n")
	b.WriteString("<gno-form exec=\"Settle\">\n<gno-input name=\"id\" placeholder=\"outflow id\" />\n</gno-form>\n")
	return b.String()
}

func outflowTable(v *Vault, ctx RenderCtx, outs []OutflowView) string {
	var b strings.Builder
	b.WriteString("| id | kind | from | to | amount | status |\n|---|---|---|---|---|---|\n")
	for _, o := range outs {
		b.WriteString("| [" + u64(o.ID) + "](" + v.link(ctx, "outflow/"+u64(o.ID)) + ") | " + o.Kind + " | " + short(string(o.From)) +
			" | " + short(string(o.To)) + " | " + gnot(o.Amount) + " | " + o.Status + " |\n")
	}
	b.WriteString("\n")
	return b.String()
}

func (v *Vault) pager(ctx RenderCtx, name string, page, rows int) string {
	var b strings.Builder
	if page > 0 {
		b.WriteString("[newer](" + v.link(ctx, name+"/"+strconv.Itoa(page)) + ") ")
	}
	if rows >= PageSize {
		b.WriteString("[older](" + v.link(ctx, name+"/"+strconv.Itoa(page+2)) + ")")
	}
	if b.Len() > 0 {
		b.WriteString("\n")
	}
	return b.String()
}

func (v *Vault) renderOutflows(ctx RenderCtx, page int) string {
	var b strings.Builder
	b.WriteString(v.header(ctx, "Outflows, page "+strconv.Itoa(page+1)))
	outs := v.Outflows(page*PageSize, PageSize)
	if len(outs) == 0 {
		b.WriteString("None.\n")
		return b.String()
	}
	b.WriteString(outflowTable(v, ctx, outs))
	b.WriteString(v.pager(ctx, "outflows", page, len(outs)))
	return b.String()
}

func (v *Vault) renderAccounts(ctx RenderCtx, page int) string {
	var b strings.Builder
	b.WriteString(v.header(ctx, "Accounts, page "+strconv.Itoa(page+1)))
	as := v.Accounts(page*PageSize, PageSize)
	if len(as) == 0 {
		b.WriteString("None.\n")
		return b.String()
	}
	for _, a := range as {
		b.WriteString("- [" + string(a) + "](" + v.link(ctx, "account/"+string(a)) + ")\n")
	}
	b.WriteString("\n" + v.pager(ctx, "accounts", page, len(as)))
	return b.String()
}

func (v *Vault) renderAccount(addr address, ctx RenderCtx) string {
	av := v.Account(addr)
	s := v.sealOf(ctx, addr)
	var b strings.Builder
	b.WriteString(v.header(ctx, "Account "+string(addr)))
	if !av.Exists && !s.Bound {
		b.WriteString("No record for this address in this vault or in coalqrc.\n")
		return b.String()
	}
	b.WriteString("| | (LIVE) |\n|---|---|\n")
	b.WriteString("| Free balance | " + gnot(av.Balance) + " |\n")
	b.WriteString("| Pending outflows | " + gnot(av.PendingSum) + " (" + strconv.Itoa(len(av.Pending)) + ") |\n")
	b.WriteString("| Deposited / settled / Lamport-spent | " + gnot(av.Deposited) + " / " + gnot(av.Settled) + " / " + gnot(av.Spent) + " |\n")
	if s.Bound {
		state := "provisional until block " + i64(s.FinalAt)
		if s.Final {
			state = "final since block " + i64(s.FinalAt)
		}
		b.WriteString("| Seal (coalqrc) | " + s.Kind + " proof, " + state + " |\n")
		b.WriteString("| SHA-256 root | `" + s.RootShaHex + "` |\n| Keccak-256 root | `" + s.RootKecHex + "` |\n")
		b.WriteString("| Leaves used | " + strconv.Itoa(s.LeavesUsed) + " of 64 |\n")
	} else {
		b.WriteString("| Seal (coalqrc) | none: curve-key withdrawals wait " + i64(v.cfg.W) + " blocks, and the seed holder can still void them by sealing |\n")
	}
	b.WriteString("\n")
	if av.Published {
		b.WriteString("## Published key (public on purpose)\n\n")
		b.WriteString("- public key: `" + av.PubHex + "`\n- private key: `" + av.PrivHex + "`\n")
		b.WriteString("- attempts recorded: " + strconv.Itoa(av.Attempts) + ", with a valid signature: " + strconv.Itoa(av.Refused) + " (all refused)\n\n")
		b.WriteString("Sign `sha256(\"coalmine:withdraw:" + ctx.ChainID + ":" + string(addr) + ":<to>:<amount>:<nonce>\")` with this key and call Attempt from any address. The same valid message counts once.\n\n")
		b.WriteString("<gno-form exec=\"Attempt\">\n<gno-input name=\"addr\" value=\"" + string(addr) + "\" />\n<gno-input name=\"to\" placeholder=\"your g1 address\" />\n<gno-input name=\"amount\" placeholder=\"ugnot\" />\n<gno-input name=\"nonce\" placeholder=\"any number\" />\n<gno-input name=\"sigHex\" placeholder=\"r||s, 128 hex chars\" />\n</gno-form>\n\n")
	}
	if len(av.Pending) > 0 {
		b.WriteString("## Pending outflows\n\n| id | to | amount | settleable from |\n|---|---|---|---|\n")
		for _, o := range av.Pending {
			b.WriteString("| [" + u64(o.ID) + "](" + v.link(ctx, "outflow/"+u64(o.ID)) + ") | " + string(o.To) + " | " + gnot(o.Amount) + " | " + i64(o.SettleHeight) + " |\n")
		}
		b.WriteString("\n")
	}
	return b.String()
}

func (v *Vault) renderOutflow(id uint64, ctx RenderCtx) string {
	o, ok := v.Outflow(id)
	var b strings.Builder
	b.WriteString(v.header(ctx, "Outflow "+u64(id)))
	if !ok {
		b.WriteString("Not found.\n")
		return b.String()
	}
	b.WriteString("| | (RECORDED) |\n|---|---|\n")
	b.WriteString("| Kind | " + o.Kind + " |\n| From | " + string(o.From) + " |\n| To | " + string(o.To) + " |\n| Amount | " + gnot(o.Amount) + " |\n")
	b.WriteString("| Requested at | " + i64(o.ReqHeight) + " |\n")
	if o.Kind == OutRequest {
		b.WriteString("| Settleable from | " + i64(o.SettleHeight) + " |\n")
	} else {
		b.WriteString("| Leaf | " + strconv.Itoa(o.Leaf) + " |\n")
	}
	b.WriteString("| Status | " + o.Status + " |\n")
	if o.Reason != "" {
		b.WriteString("| Reason | " + o.Reason + " |\n")
	}
	if o.ClosedHeight > 0 {
		b.WriteString("| Closed at | " + i64(o.ClosedHeight) + " |\n")
	}
	return b.String()
}

func (v *Vault) renderThieves(ctx RenderCtx, page int) string {
	var b strings.Builder
	b.WriteString(v.header(ctx, "Hall of Thieves, page "+strconv.Itoa(page+1)))
	b.WriteString("Two kinds of rows. `request`: a real curve-key Request tx that the vault refused because the account is sealed or the vault is tripped " +
		"(the tx succeeded, nothing moved). `attempt`: a signature made with a published key, recorded by Attempt; a valid one reads **" +
		VerdictValidRefused + "**: the key works, the coins do not move. Each valid message counts once. Total entries: " + strconv.Itoa(v.thieves.Size()) + " (LIVE).\n\n")
	rs := v.Thieves(page*PageSize, PageSize)
	if len(rs) == 0 {
		b.WriteString("No entries.\n")
		return b.String()
	}
	b.WriteString("| # | kind | block | caller | to | amount | verdict |\n|---|---|---|---|---|---|---|\n")
	for _, r := range rs {
		b.WriteString("| " + u64(r.Seq) + " | " + r.Kind + " | " + i64(r.Height) + " | " + short(string(r.Caller)) + " | " + short(string(r.To)) +
			" | " + gnot(r.Amount) + " | " + r.Verdict + " |\n")
	}
	b.WriteString("\n" + v.pager(ctx, "thieves", page, len(rs)))
	return b.String()
}

// ---------------------------------------------------------------- JSON

func js(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString("\\\"")
		case r == '\\':
			b.WriteString("\\\\")
		case r == '\n':
			b.WriteString("\\n")
		case r < 0x20:
			b.WriteString("\\u00")
			b.WriteByte("0123456789abcdef"[r>>4])
			b.WriteByte("0123456789abcdef"[r&15])
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func jb(x bool) string {
	if x {
		return "true"
	}
	return "false"
}

func outflowJSON(o OutflowView) string {
	return "{\"id\":" + u64(o.ID) + ",\"kind\":" + js(o.Kind) + ",\"from\":" + js(string(o.From)) + ",\"to\":" + js(string(o.To)) +
		",\"amount\":" + i64(o.Amount) + ",\"req_height\":" + i64(o.ReqHeight) + ",\"settle_height\":" + i64(o.SettleHeight) +
		",\"status\":" + js(o.Status) + ",\"reason\":" + js(o.Reason) + ",\"closed_height\":" + i64(o.ClosedHeight) + ",\"leaf\":" + strconv.Itoa(o.Leaf) + "}"
}

func sealJSON(s SealInfo) string {
	if !s.Bound {
		return "null"
	}
	return "{\"kind\":" + js(s.Kind) + ",\"final\":" + jb(s.Final) + ",\"height\":" + i64(s.Height) + ",\"final_height\":" + i64(s.FinalAt) +
		",\"root_sha256\":" + js(s.RootShaHex) + ",\"root_keccak256\":" + js(s.RootKecHex) + ",\"leaves_used\":" + strconv.Itoa(s.LeavesUsed) + "}"
}

func (v *Vault) accountJSONBody(av AccountView, s SealInfo) string {
	var b strings.Builder
	b.WriteString("{\"addr\":" + js(string(av.Addr)) + ",\"exists\":" + jb(av.Exists) + ",\"balance\":" + i64(av.Balance) +
		",\"pending_sum\":" + i64(av.PendingSum) + ",\"deposited\":" + i64(av.Deposited) + ",\"settled\":" + i64(av.Settled) +
		",\"lamport_spent\":" + i64(av.Spent) + ",\"published\":" + jb(av.Published) + ",\"pub\":" + js(av.PubHex) + ",\"priv\":" + js(av.PrivHex) +
		",\"attempts\":" + strconv.Itoa(av.Attempts) + ",\"refused_valid\":" + strconv.Itoa(av.Refused) +
		",\"seal\":" + sealJSON(s) + ",\"pending\":[")
	for i, o := range av.Pending {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(outflowJSON(o))
	}
	b.WriteString("]}")
	return b.String()
}

// AccountJSON renders one account as JSON.
func (v *Vault) AccountJSON(addr address, ctx RenderCtx) string {
	return "{\"height\":" + i64(ctx.Height) + ",\"account\":" + v.accountJSONBody(v.Account(addr), v.sealOf(ctx, addr)) + "}"
}

// JSON renders the machine-readable overview (Render("ai")); lists are capped at 20.
func (v *Vault) JSON(ctx RenderCtx) string {
	t := v.Totals()
	var b strings.Builder
	b.WriteString("{\"realm\":" + js(ctx.RealmPath) + ",\"qrc\":" + js(ctx.QrcPath) + ",\"label\":" + js(v.cfg.Label) + ",\"network\":" + js(ctx.Network) +
		",\"chain_id\":" + js(ctx.ChainID) + ",\"height\":" + i64(ctx.Height) + ",\"data\":\"LIVE\"" +
		",\"trip\":{\"height\":" + i64(v.tripHeight) + ",\"tripped\":" + jb(v.Tripped(ctx.Height)) + ",\"pending_source_height\":" + i64(ctx.PendingTrip) +
		",\"source\":" + js(ctx.TripSource) + "}" +
		",\"params\":{\"W\":" + i64(v.cfg.W) + ",\"max_pending\":" + strconv.Itoa(v.cfg.MaxPending) + "}" +
		",\"totals\":{\"bank_ugnot\":" + i64(ctx.Bank) + ",\"liabilities\":" + i64(t.Liabilities) + ",\"balances\":" + i64(t.Balances) +
		",\"pending\":" + i64(t.Pending) + ",\"deposited\":" + i64(t.Deposited) + ",\"paid_out\":" + i64(t.PaidOut) +
		",\"backed\":" + jb(ctx.Bank >= t.Liabilities) + ",\"accounts\":" + strconv.Itoa(t.Accounts) +
		",\"outflows\":" + strconv.Itoa(t.Outflows) + ",\"thieves\":" + strconv.Itoa(t.Thieves) + ",\"published\":" + strconv.Itoa(t.Published) + "}")
	b.WriteString(",\"published_accounts\":[")
	for i, a := range v.PublishedAccounts(0, 20) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(v.accountJSONBody(v.Account(a), v.sealOf(ctx, a)))
	}
	b.WriteString("],\"recent_outflows\":[")
	for i, o := range v.Outflows(0, 20) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(outflowJSON(o))
	}
	b.WriteString("],\"recent_thieves\":[")
	for i, r := range v.Thieves(0, 20) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("{\"seq\":" + u64(r.Seq) + ",\"kind\":" + js(r.Kind) + ",\"height\":" + i64(r.Height) + ",\"caller\":" + js(string(r.Caller)) + ",\"target\":" + js(string(r.Target)) +
			",\"to\":" + js(string(r.To)) + ",\"amount\":" + i64(r.Amount) + ",\"nonce\":" + i64(r.Nonce) + ",\"verdict\":" + js(r.Verdict) + ",\"msg_hash\":" + js(r.MsgHex) + "}")
	}
	b.WriteString("],\"formats\":{\"attempt\":" + js("sha256(\"coalmine:withdraw:<chain_id>:<addr>:<to>:<amount>:<nonce>\"), ECDSA r||s by the published key") +
		",\"lamport_spend_payload\":" + js("spend:<to>:<amount>, authorised by coalqrc.Authorize (message coalqrc:authorize:v1:<chain_id>:<coalqrc path>:<this realm path>:<addr>:<leaf>:<payload>)") + "}}")
	return b.String()
}
