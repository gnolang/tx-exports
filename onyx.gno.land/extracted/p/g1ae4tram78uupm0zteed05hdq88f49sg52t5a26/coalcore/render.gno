package coalcore

import (
	"strconv"
	"strings"
)

// RenderCtx carries the realm-side facts a page needs. Everything here is
// read live by the realm at render time.
type RenderCtx struct {
	RealmPath   string // e.g. gno.land/r/<addr>/coalmine
	Network     string // e.g. "TESTNET (onyx-1)"
	ChainID     string
	Height      int64  // current block height
	Bank        int64  // realm ugnot balance (banker, live)
	TripSource  string // human text: where the trip height comes from
	PendingTrip int64  // trip height seen at the source but not yet synced into state (0 = none)
	Banner      string // optional banner line (DRILL warning)
}

func i64(n int64) string  { return strconv.FormatInt(n, 10) }
func u64(n uint64) string { return strconv.FormatUint(n, 10) }

func gnot(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	f := strconv.FormatInt(frac, 10)
	for len(f) < 6 {
		f = "0" + f
	}
	f = strings.TrimRight(f, "0")
	s := strconv.FormatInt(whole, 10)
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

// Render dispatches a Render(path) call. Paths:
//
//	""                 overview
//	"account/<addr>"   one account
//	"outflow/<id>"     one outflow
//	"commit/<hex>"     one commit
//	"thieves"          Hall of Thieves
//	"rescues"          binding (rescue) log
//	"ai"               JSON overview
//	"ai/account/<addr>" JSON account
func (v *Vault) Render(path string, ctx RenderCtx) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return v.renderHome(ctx)
	case path == "thieves":
		return v.renderThieves(ctx)
	case path == "rescues":
		return v.renderRescues(ctx)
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
	case strings.HasPrefix(path, "commit/"):
		return v.renderCommit(strings.TrimPrefix(path, "commit/"), ctx)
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

func (v *Vault) renderHome(ctx RenderCtx) string {
	t := v.Totals()
	var b strings.Builder
	b.WriteString(v.header(ctx, "Coalmine vault: my key is public, my coins are not"))
	b.WriteString("Coins held here leave only two ways: a curve-key withdrawal that waits " + i64(v.cfg.W) +
		" blocks and can be vetoed by the seed holder, or a hash-key (Lamport) spend after the seed holder has bound the account.\n\n")
	b.WriteString("## Status (LIVE)\n\n")
	b.WriteString("| | |\n|---|---|\n")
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
	b.WriteString("| Accounts / bound / published keys | " + strconv.Itoa(t.Accounts) + " / " + strconv.Itoa(t.Bound) + " / " + strconv.Itoa(t.Published) + " |\n")
	b.WriteString("| Commits / rescues / thief attempts | " + strconv.Itoa(t.Commits) + " / " + strconv.Itoa(t.Rescues) + " / " + strconv.Itoa(t.Thieves) + " |\n\n")
	b.WriteString("Parameters: settle delay W = " + i64(v.cfg.W) + " blocks, commit age N = " + i64(v.cfg.N) +
		" blocks, dispute window D2 = " + i64(v.cfg.D2) + " blocks, at most " + strconv.Itoa(v.cfg.MaxPending) + " pending outflows per account.\n\n")

	pubs := v.PublishedAccounts()
	if len(pubs) > 0 {
		b.WriteString("## Published keys\n\nThese private keys are public on purpose. Try to take the coins: [how](" + v.link(ctx, "thieves") + ").\n\n")
		for _, a := range pubs {
			av := v.Account(a, ctx.Height)
			state := "unbound"
			if av.Binding.Bound {
				state = "bound (" + av.Binding.Kind + ")"
			}
			b.WriteString("- [" + string(a) + "](" + v.link(ctx, "account/"+string(a)) + "): " + gnot(av.Balance) + ", " + state +
				", " + strconv.Itoa(av.Attempts) + " attempts, " + strconv.Itoa(av.Refused) + " with the valid key, all refused\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Recent outflows (RECORDED)\n\n")
	outs := v.RecentOutflows(10)
	if len(outs) == 0 {
		b.WriteString("None yet.\n\n")
	} else {
		b.WriteString("| id | kind | from | to | amount | status |\n|---|---|---|---|---|---|\n")
		for _, o := range outs {
			b.WriteString("| [" + u64(o.ID) + "](" + v.link(ctx, "outflow/"+u64(o.ID)) + ") | " + o.Kind + " | " + short(string(o.From)) +
				" | " + short(string(o.To)) + " | " + gnot(o.Amount) + " | " + o.Status + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Pages\n\n")
	b.WriteString("- [Hall of Thieves](" + v.link(ctx, "thieves") + ")\n")
	b.WriteString("- [Rescues (bindings)](" + v.link(ctx, "rescues") + ")\n")
	b.WriteString("- Your account: `" + v.link(ctx, "account/<your g1 address>") + "`\n")
	b.WriteString("- Machine-readable: [ai](" + v.link(ctx, "ai") + ")\n")
	b.WriteString("- All functions with forms: [$help](" + v.link(ctx, "") + "$help)\n\n")

	b.WriteString("## Settle a matured outflow\n\nAnyone may settle. A bound account or a tripped vault voids instead of paying.\n\n")
	b.WriteString("<gno-form exec=\"Settle\">\n<gno-input name=\"id\" placeholder=\"outflow id\" />\n</gno-form>\n\n")
	b.WriteString("## Commit (step 1 of a rescue)\n\n`h = sha256(addr_ascii || root32 || salt32 || sha256(pub33 || chain32))`, hex. Wait " +
		i64(v.cfg.N) + " blocks, then call Claim or Escalate.\n\n")
	b.WriteString("<gno-form exec=\"Commit\">\n<gno-input name=\"hHex\" placeholder=\"64 hex chars\" />\n</gno-form>\n")
	return b.String()
}

func (v *Vault) renderAccount(addr address, ctx RenderCtx) string {
	av := v.Account(addr, ctx.Height)
	var b strings.Builder
	b.WriteString(v.header(ctx, "Account "+string(addr)))
	if !av.Exists {
		b.WriteString("No record for this address in this vault.\n")
		return b.String()
	}
	b.WriteString("| | (LIVE) |\n|---|---|\n")
	b.WriteString("| Free balance | " + gnot(av.Balance) + " |\n")
	b.WriteString("| Pending outflows | " + gnot(av.PendingSum) + " (" + strconv.Itoa(len(av.Pending)) + ") |\n")
	b.WriteString("| Deposited / settled / Lamport-spent | " + gnot(av.Deposited) + " / " + gnot(av.Settled) + " / " + gnot(av.Spent) + " |\n")
	if av.Binding.Bound {
		state := "provisional until block " + i64(av.Binding.FinalHeight)
		if av.Binding.Final {
			state = "final since block " + i64(av.Binding.FinalHeight)
		}
		b.WriteString("| Binding | " + av.Binding.Kind + " proof, " + state + " |\n")
		b.WriteString("| Lamport root | `" + av.Binding.RootHex + "` |\n")
		b.WriteString("| Commit height / bind height | " + i64(av.Binding.CommitHeight) + " / " + i64(av.Binding.BindHeight) + " |\n")
		b.WriteString("| Leaves used | " + strconv.Itoa(av.LeavesUsed) + " of " + strconv.Itoa(LamportLeaves) + " |\n")
	} else {
		b.WriteString("| Binding | none: curve-key withdrawals wait " + i64(v.cfg.W) + " blocks |\n")
	}
	b.WriteString("\n")
	if av.Published {
		b.WriteString("## Published key (public on purpose)\n\n")
		b.WriteString("- public key: `" + av.PubHex + "`\n")
		b.WriteString("- private key: `" + av.PrivHex + "`\n")
		b.WriteString("- attempts recorded: " + strconv.Itoa(av.Attempts) + ", with a valid signature: " + strconv.Itoa(av.Refused) + " (all refused)\n\n")
		b.WriteString("Sign `sha256(\"coalmine:withdraw:" + ctx.ChainID + ":" + string(addr) + ":<to>:<amount>:<nonce>\")` with this key and call Attempt from any address.\n\n")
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

func (v *Vault) renderCommit(hHex string, ctx RenderCtx) string {
	c := v.GetCommit(hHex)
	var b strings.Builder
	b.WriteString(v.header(ctx, "Commit"))
	if !c.Found {
		b.WriteString("No commit `" + hHex + "`.\n")
		return b.String()
	}
	b.WriteString("- hash: `" + c.HHex + "`\n- first seen at block " + i64(c.Height) + " (RECORDED) from " + string(c.Committer) +
		"\n- reveal allowed from block " + i64(c.Height+v.cfg.N) + "\n")
	return b.String()
}

func (v *Vault) renderThieves(ctx RenderCtx) string {
	var b strings.Builder
	b.WriteString(v.header(ctx, "Hall of Thieves"))
	b.WriteString("Each row is a real transaction that tried to withdraw from a published-key account. A valid signature by the published key is recorded as **" +
		VerdictValidRefused + "**: the key works, the coins do not move. Total attempts: " + strconv.Itoa(v.thieves.Size()) + " (LIVE).\n\n")
	rs := v.RecentThieves(50)
	if len(rs) == 0 {
		b.WriteString("No attempts yet.\n")
		return b.String()
	}
	b.WriteString("| # | block | caller | target | amount | verdict |\n|---|---|---|---|---|---|\n")
	for _, r := range rs {
		b.WriteString("| " + u64(r.Seq) + " | " + i64(r.Height) + " | " + string(r.Caller) + " | " + short(string(r.Target)) +
			" | " + gnot(r.Amount) + " | " + r.Verdict + " |\n")
	}
	return b.String()
}

func (v *Vault) renderRescues(ctx RenderCtx) string {
	var b strings.Builder
	b.WriteString(v.header(ctx, "Rescues"))
	b.WriteString("Each row binds an account to a hash-based (Lamport) key. A binding is provisional for " + i64(v.cfg.D2) +
		" blocks: an earlier commit, or an ancestor proof over an xpub proof, replaces it.\n\n")
	rs := v.RecentRescues(50)
	if len(rs) == 0 {
		b.WriteString("No rescues yet.\n")
		return b.String()
	}
	b.WriteString("| # | block | account | proof | root | commit | replaced | voided |\n|---|---|---|---|---|---|---|---|\n")
	for _, r := range rs {
		rep := "-"
		if r.ReplacedRoot != "" {
			rep = r.ReplacedKind + " " + short(r.ReplacedRoot)
		}
		b.WriteString("| " + u64(r.Seq) + " | " + i64(r.Height) + " | [" + short(string(r.Addr)) + "](" + v.link(ctx, "account/"+string(r.Addr)) + ") | " +
			r.Kind + " | `" + short(r.RootHex) + "` | " + i64(r.CommitHeight) + " | " + rep + " | " + strconv.Itoa(r.Voided) + " |\n")
	}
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

func bindingJSON(b BindingView) string {
	if !b.Bound {
		return "null"
	}
	return "{\"kind\":" + js(b.Kind) + ",\"root\":" + js(b.RootHex) + ",\"final\":" + jb(b.Final) + ",\"commit\":" + js(b.CommitHex) +
		",\"commit_height\":" + i64(b.CommitHeight) + ",\"bind_height\":" + i64(b.BindHeight) + ",\"final_height\":" + i64(b.FinalHeight) +
		",\"claimer\":" + js(string(b.Claimer)) + ",\"digest\":" + js(b.DigestHex) + ",\"account\":" + strconv.FormatUint(uint64(b.Account), 10) +
		",\"index\":" + strconv.FormatUint(uint64(b.Index), 10) + ",\"overrides\":" + strconv.Itoa(b.Overrides) + "}"
}

func (v *Vault) accountJSONBody(av AccountView) string {
	var b strings.Builder
	b.WriteString("{\"addr\":" + js(string(av.Addr)) + ",\"exists\":" + jb(av.Exists) + ",\"balance\":" + i64(av.Balance) +
		",\"pending_sum\":" + i64(av.PendingSum) + ",\"deposited\":" + i64(av.Deposited) + ",\"settled\":" + i64(av.Settled) +
		",\"lamport_spent\":" + i64(av.Spent) + ",\"leaves_used\":" + strconv.Itoa(av.LeavesUsed) + ",\"leaf_mask\":" + u64(av.LeafMask) +
		",\"published\":" + jb(av.Published) + ",\"pub\":" + js(av.PubHex) + ",\"priv\":" + js(av.PrivHex) +
		",\"attempts\":" + strconv.Itoa(av.Attempts) + ",\"refused_valid\":" + strconv.Itoa(av.Refused) +
		",\"binding\":" + bindingJSON(av.Binding) + ",\"pending\":[")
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
	return "{\"height\":" + i64(ctx.Height) + ",\"account\":" + v.accountJSONBody(v.Account(addr, ctx.Height)) + "}"
}

// JSON renders the machine-readable overview (Render("ai")).
func (v *Vault) JSON(ctx RenderCtx) string {
	t := v.Totals()
	var b strings.Builder
	b.WriteString("{\"realm\":" + js(ctx.RealmPath) + ",\"label\":" + js(v.cfg.Label) + ",\"network\":" + js(ctx.Network) +
		",\"chain_id\":" + js(ctx.ChainID) + ",\"height\":" + i64(ctx.Height) + ",\"data\":\"LIVE\"" +
		",\"trip\":{\"height\":" + i64(v.tripHeight) + ",\"tripped\":" + jb(v.Tripped(ctx.Height)) + ",\"pending_source_height\":" + i64(ctx.PendingTrip) +
		",\"source\":" + js(ctx.TripSource) + "}" +
		",\"params\":{\"W\":" + i64(v.cfg.W) + ",\"N\":" + i64(v.cfg.N) + ",\"D2\":" + i64(v.cfg.D2) + ",\"max_pending\":" + strconv.Itoa(v.cfg.MaxPending) + ",\"lamport_leaves\":" + strconv.Itoa(LamportLeaves) + "}" +
		",\"totals\":{\"bank_ugnot\":" + i64(ctx.Bank) + ",\"liabilities\":" + i64(t.Liabilities) + ",\"balances\":" + i64(t.Balances) +
		",\"pending\":" + i64(t.Pending) + ",\"deposited\":" + i64(t.Deposited) + ",\"paid_out\":" + i64(t.PaidOut) +
		",\"backed\":" + jb(ctx.Bank >= t.Liabilities) + ",\"accounts\":" + strconv.Itoa(t.Accounts) + ",\"bound\":" + strconv.Itoa(t.Bound) +
		",\"outflows\":" + strconv.Itoa(t.Outflows) + ",\"commits\":" + strconv.Itoa(t.Commits) + ",\"thieves\":" + strconv.Itoa(t.Thieves) +
		",\"rescues\":" + strconv.Itoa(t.Rescues) + ",\"published\":" + strconv.Itoa(t.Published) + "}")
	b.WriteString(",\"published_accounts\":[")
	for i, a := range v.PublishedAccounts() {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(v.accountJSONBody(v.Account(a, ctx.Height)))
	}
	b.WriteString("],\"recent_outflows\":[")
	for i, o := range v.RecentOutflows(20) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(outflowJSON(o))
	}
	b.WriteString("],\"recent_thieves\":[")
	for i, r := range v.RecentThieves(20) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("{\"seq\":" + u64(r.Seq) + ",\"height\":" + i64(r.Height) + ",\"caller\":" + js(string(r.Caller)) + ",\"target\":" + js(string(r.Target)) +
			",\"to\":" + js(string(r.To)) + ",\"amount\":" + i64(r.Amount) + ",\"nonce\":" + i64(r.Nonce) + ",\"verdict\":" + js(r.Verdict) + ",\"msg_hash\":" + js(r.MsgHex) + "}")
	}
	b.WriteString("],\"recent_rescues\":[")
	for i, r := range v.RecentRescues(20) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("{\"seq\":" + u64(r.Seq) + ",\"height\":" + i64(r.Height) + ",\"addr\":" + js(string(r.Addr)) + ",\"kind\":" + js(r.Kind) +
			",\"root\":" + js(r.RootHex) + ",\"commit_height\":" + i64(r.CommitHeight) + ",\"claimer\":" + js(string(r.Claimer)) +
			",\"replaced_root\":" + js(r.ReplacedRoot) + ",\"replaced_kind\":" + js(r.ReplacedKind) + ",\"voided\":" + strconv.Itoa(r.Voided) + "}")
	}
	b.WriteString("],\"formats\":{\"commit\":" + js("sha256(addr_ascii || root32 || salt32 || sha256(pub33 || chain32))") +
		",\"root\":" + js("sha256(rootSha32 || rootKec32)") +
		",\"attempt\":" + js("sha256(\"coalmine:withdraw:<chain_id>:<addr>:<to>:<amount>:<nonce>\"), ECDSA r||s by the published key") +
		",\"lamport\":" + js("coalmine:lamport:<chain_id>:"+v.cfg.Instance+":<addr>:<to>:<amount>:<leaf>") + "}}")
	return b.String()
}
