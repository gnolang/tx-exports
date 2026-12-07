// Package deposit gives every (fund, earmark, refund address) its own plain-transfer
// deposit address, minted with cur.Sub(). Coins sent there with an ordinary bank send
// are swept into the treasury as an earmarked contribution. When the fund closes, the
// contribution's pro-rata share is redeemed and forwarded to the refund address.
//
// The realm never holds funds of its own and has no admin. Every call is permissionless
// except an early exit during a team's exit window, which only the refund address may
// trigger. Coins can only ever move into the named fund and bucket, or to refundTo.
package deposit

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v6"
)

const treasuryPath = "gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v6"

// What a sweep does with the coins waiting at a deposit address.
const (
	stateFund   = "fund"   // the bucket accepts deposits: sweep into the treasury
	stateWait   = "wait"   // the bucket may accept deposits later: leave the coins in place
	stateRefund = "refund" // the bucket will never accept deposits again: send them to refundTo
)

var realmPath = unsafe.CurrentRealm().PkgPath()

// Subpath is the cur.Sub() path behind a deposit address:
// "<programID>/general/<refundTo>" or "<programID>/<lane>.lane/<refundTo>".
// Lane names cannot contain '.', so the two forms never collide.
func Subpath(programID int64, earmark string, refundTo address) string {
	if programID <= 0 {
		panic("program ID must be positive")
	}
	slug := "general"
	if earmark != "" {
		budget.RequireLaneName(earmark)
		slug = earmark + ".lane"
	}
	budget.RequireAddress(refundTo)
	return strconv.FormatInt(programID, 10) + "/" + slug + "/" + string(refundTo)
}

// DepositAddress returns where to send coins for programID's bucket (earmark "" is the
// general fund) so that the share left at close comes back to refundTo. It is pure: the
// same address can be derived off-chain with chain.DerivePkgSubAddr(realm path, Subpath).
func DepositAddress(programID int64, earmark string, refundTo address) address {
	view := treasury.GetProgram(programID)
	requireNativeAsset(view)
	if earmark != "" && findLane(view, earmark) == nil {
		panic("unknown earmark")
	}
	requireRefundTo(refundTo)
	return chain.DerivePkgSubAddr(realmPath, Subpath(programID, earmark, refundTo))
}

// Sweep moves the fund's asset waiting at a deposit address into the treasury as a
// contribution to the bucket. If the fund or bucket will never take deposits again,
// the coins go straight to refundTo instead, so nothing can be stranded. Anyone may
// call it. It returns the amount added to the fund (0 when the coins were sent back).
func Sweep(cur realm, programID int64, earmark string, refundTo address) int64 {
	caller := callerAddress(cur)
	requireRefundTo(refundTo)
	sub := cur.Sub(Subpath(programID, earmark, refundTo))
	view := treasury.GetProgram(programID)
	asset := view.Asset
	if isTokenAsset(asset) {
		panic("this fund holds a GRC20 token; deposit addresses accept native coins only")
	}
	amount := banker.NewReadonlyBanker().GetCoin(sub.Address(), asset)
	if amount <= 0 {
		panic("nothing to sweep")
	}
	state, reason := depositState(view, earmark)
	switch state {
	case stateWait:
		panic(reason)
	case stateRefund:
		send(refundTo, asset, amount, sub)
		chain.Emit("DepositRefunded", "program", number(programID), "earmark", earmark,
			"deposit", string(sub.Address()), "refund_to", string(refundTo), "asset", asset,
			"amount", number(amount), "reason", reason, "actor", string(caller))
		return 0
	}
	funds := banker.NewBanker(banker.BankerTypeRealmSend, sub)
	treasury.FundFromBanker(cross(sub), programID, earmark, funds, amount)
	chain.Emit("DepositSwept", "program", number(programID), "earmark", earmark,
		"deposit", string(sub.Address()), "refund_to", string(refundTo), "asset", asset,
		"amount", number(amount), "actor", string(caller))
	return amount
}

// Return redeems the deposit address's share of the bucket and forwards it to refundTo.
// Anyone may call it once the fund is closed or the team is retired. During a team's
// exit window, staying or leaving is the donor's choice, so only refundTo may call it.
func Return(cur realm, programID int64, earmark string, refundTo address) int64 {
	caller := callerAddress(cur)
	requireRefundTo(refundTo)
	sub := cur.Sub(Subpath(programID, earmark, refundTo))
	view := treasury.GetProgram(programID)
	if isTokenAsset(view.Asset) {
		panic("this fund holds a GRC20 token; deposit addresses accept native coins only")
	}
	if view.Status != treasury.Closed && earmark != "" {
		rule := findLane(view, earmark)
		if rule != nil && !rule.Retired && rule.PendingCapsETA > 0 && caller != refundTo {
			panic("during an exit window only the refund address can leave early")
		}
	}
	redeemed := treasury.Redeem(cross(sub), programID, earmark)
	held := banker.NewReadonlyBanker().GetCoin(sub.Address(), view.Asset)
	if held > 0 {
		send(refundTo, view.Asset, held, sub)
	}
	chain.Emit("DepositReturned", "program", number(programID), "earmark", earmark,
		"deposit", string(sub.Address()), "refund_to", string(refundTo), "asset", view.Asset,
		"redeemed", number(redeemed), "forwarded", number(held), "actor", string(caller))
	return redeemed
}

// Rescue forwards any other denomination sent to a deposit address by mistake to refundTo.
// The fund's own asset always goes through Sweep or Return.
func Rescue(cur realm, programID int64, earmark string, refundTo address, denom string) int64 {
	caller := callerAddress(cur)
	requireRefundTo(refundTo)
	sub := cur.Sub(Subpath(programID, earmark, refundTo))
	if denom == treasury.GetProgram(programID).Asset {
		panic("use Sweep or Return for the fund's own asset")
	}
	budget.RequireAsset(denom)
	if isTokenAsset(denom) {
		panic("only native coins can be rescued")
	}
	amount := banker.NewReadonlyBanker().GetCoin(sub.Address(), denom)
	if amount <= 0 {
		panic("nothing to rescue")
	}
	send(refundTo, denom, amount, sub)
	chain.Emit("DepositRescued", "program", number(programID), "earmark", earmark,
		"deposit", string(sub.Address()), "refund_to", string(refundTo), "asset", denom,
		"amount", number(amount), "actor", string(caller))
	return amount
}

// DepositView describes a deposit address and what a sweep would do right now.
type DepositView struct {
	Address     address
	Subpath     string
	Asset       string
	Waiting     int64  // coins of the fund's asset not yet swept
	State       string // "fund", "wait" or "refund"
	Reason      string // why the coins would wait or go back
	Contributed int64  // live contribution recorded for the address in the bucket
	Redeemed    int64  // already paid back to the address and forwarded
	Redeemable  bool   // Return would pay something now
}

func GetDeposit(programID int64, earmark string, refundTo address) DepositView {
	addr := DepositAddress(programID, earmark, refundTo)
	view := treasury.GetProgram(programID)
	state, reason := depositState(view, earmark)
	out := DepositView{
		Address: addr, Subpath: Subpath(programID, earmark, refundTo), Asset: view.Asset,
		Waiting: banker.NewReadonlyBanker().GetCoin(addr, view.Asset), State: state, Reason: reason,
	}
	for _, stake := range treasury.GetDonor(programID, addr).Stakes {
		if stake.Earmark == earmark {
			out.Contributed, out.Redeemed, out.Redeemable = stake.Contributed, stake.Redeemed, stake.Redeemable
		}
	}
	return out
}

// depositState decides what a sweep does with the fund's asset waiting at an address.
func depositState(view treasury.ProgramView, earmark string) (string, string) {
	switch view.Status {
	case treasury.Draft:
		return stateWait, "the fund is still a draft; sweep after it opens"
	case treasury.Active:
	default:
		return stateRefund, "the fund no longer accepts deposits"
	}
	if earmark == "" {
		return stateFund, ""
	}
	rule := findLane(view, earmark)
	switch {
	case rule == nil:
		return stateRefund, "the fund has no such earmark"
	case rule.Retired:
		return stateRefund, "the team is retired"
	case rule.PendingCapsETA > 0:
		return stateWait, "this team has a queued limit change; sweep after it is applied or canceled"
	}
	return stateFund, ""
}

func Render(path string) string {
	path = strings.TrimPrefix(path, ":")
	if path == "" {
		return renderHome()
	}
	parts := strings.SplitN(path, "/", 4)
	id, err := strconv.ParseInt(parts[0], 10, 64)
	if err != nil || id <= 0 || id > treasury.LatestProgramID() || len(parts) > 3 {
		return "# Deposit addresses\n\nFund not found. " + homeLink()
	}
	view := treasury.GetProgram(id)
	if isTokenAsset(view.Asset) {
		return "# Deposit addresses\n\n" + fundTitle(view) + " holds a GRC20 token. Deposit addresses accept native coins only; " +
			"use the treasury's `FundToken`. [Back to the fund](" + fundURL(id) + ")"
	}
	if len(parts) == 1 {
		return renderFund(view)
	}
	earmark := parts[1]
	if earmark == "general" {
		earmark = ""
	} else if findLane(view, earmark) == nil {
		return "# Deposit addresses\n\nThis fund has no earmark named `" + budget.MarkdownText(parts[1]) + "`. [Back to the fund](" + fundURL(id) + ")"
	}
	if len(parts) == 2 || parts[2] == "" {
		return renderFund(view) + "\nAdd your refund address to the URL: `:" + number(id) + "/" + parts[1] + "/<your g1 address>`.\n"
	}
	refundTo := address(parts[2])
	if !isValidAddress(refundTo) || refundTo == chain.PackageAddress(realmPath) || refundTo == chain.PackageAddress(treasuryPath) {
		return "# Deposit address\n\nInvalid refund address. [Back to the fund](" + fundURL(id) + ")"
	}
	return renderDeposit(view, earmark, refundTo)
}

func renderHome() string {
	var out strings.Builder
	out.WriteString("# Deposit addresses\n\n")
	out.WriteString("Fund an Earmarked bucket with a plain bank send. Each deposit address belongs to one fund, one " +
		"bucket (the general fund or a team's earmark) and one **refund address**. Coins sent to it are swept into " +
		"the treasury as that bucket's contribution. When the fund closes, the address's pro-rata share is redeemed " +
		"and forwarded to the refund address, so a DAO treasury that can only `Send` still gets its leftovers back.\n\n")
	out.WriteString("1. Open `:<fund>/<bucket>/<refund address>` (bucket is `general` or a team name) to see your address.\n" +
		"2. Send the fund's asset to it from any wallet or realm.\n" +
		"3. Anyone calls `Sweep`. If the fund no longer takes deposits, the coins go back to the refund address instead.\n" +
		"4. After close (or if the team is retired), anyone calls `Return`. During a team's exit window only the refund address can.\n\n")
	out.WriteString("Addresses are `chain.DerivePkgSubAddr(\"" + realmPath + "\", Subpath(fund, earmark, refundTo))`, " +
		"so wallets and apps can compute them off-chain.\n\n## Open funds\n\n")
	latest := treasury.LatestProgramID()
	if latest == 0 {
		return out.String() + "No funds yet.\n"
	}
	limit := treasury.MaxPageSize
	listed := 0
	for _, p := range treasury.ListPrograms(0, limit) {
		if p.Status != treasury.Active || isTokenAsset(p.Asset) {
			continue
		}
		if listed == 0 {
			out.WriteString("| Fund | Asset | Buckets |\n| --- | --- | ---: |\n")
		}
		listed++
		out.WriteString(ufmt.Sprintf("| [%s](%s) | %s | %d |\n", fundTitle(p), localURL(p.ID, ""), budget.MarkdownText(p.Asset), len(p.Policies)+1))
	}
	if listed == 0 {
		out.WriteString("No open native-coin funds among the latest " + strconv.Itoa(limit) + ".\n")
	}
	return out.String()
}

func renderFund(view treasury.ProgramView) string {
	var out strings.Builder
	out.WriteString("# Deposit addresses · " + fundTitle(view) + "\n\n")
	out.WriteString("[Fund in the treasury](" + fundURL(view.ID) + ") · **Status** " + view.Status +
		" · **Asset** " + budget.MarkdownText(view.Asset) + "\n\n")
	out.WriteString("| Bucket | Deposits now | Open your address |\n| --- | --- | --- |\n")
	writeRow := func(label, slug, earmark string) {
		state, reason := depositState(view, earmark)
		now := "swept into the fund"
		if state == stateWait {
			now = "wait: " + reason
		} else if state == stateRefund {
			now = "sent back: " + reason
		}
		out.WriteString("| " + label + " | " + now + " | `:" + number(view.ID) + "/" + slug + "/<refund address>` |\n")
	}
	writeRow("General", "general", "")
	for _, rule := range view.Policies {
		writeRow(budget.MarkdownText(rule.Lane), rule.Lane, rule.Lane)
	}
	return out.String()
}

func renderDeposit(view treasury.ProgramView, earmark string, refundTo address) string {
	id := view.ID
	addr := chain.DerivePkgSubAddr(realmPath, Subpath(id, earmark, refundTo))
	label := "General fund"
	if earmark != "" {
		label = "Earmark · " + budget.MarkdownText(earmark)
	}
	waiting := banker.NewReadonlyBanker().GetCoin(addr, view.Asset)
	state, reason := depositState(view, earmark)
	var out strings.Builder
	out.WriteString("# Deposit address\n\n[" + fundTitle(view) + "](" + fundURL(id) + ") · " + label + "\n\n")
	out.WriteString("**Send " + budget.MarkdownText(view.Asset) + " to** `" + string(addr) + "`\n\n")
	out.WriteString("| | |\n| --- | --- |\n")
	out.WriteString("| Refund address | " + string(refundTo) + " |\n")
	out.WriteString("| Waiting to be swept | " + budget.MarkdownText(view.FormatAmount(waiting)) + " |\n")
	var contributed, redeemed int64
	var redeemable bool
	for _, stake := range treasury.GetDonor(id, addr).Stakes {
		if stake.Earmark == earmark {
			contributed, redeemed, redeemable = stake.Contributed, stake.Redeemed, stake.Redeemable
		}
	}
	out.WriteString("| In the fund | " + budget.MarkdownText(view.FormatAmount(contributed)) + " |\n")
	out.WriteString("| Returned so far | " + budget.MarkdownText(view.FormatAmount(redeemed)) + " |\n")
	out.WriteString("| Donor receipt | [" + string(addr) + "](" + fundURL(id) + "/donor/" + string(addr) + ") |\n\n")
	tx := txlink.Realm(realmPath)
	args := []string{"programID", number(id), "earmark", earmark, "refundTo", string(refundTo)}
	var actions []string
	switch {
	case waiting > 0 && state == stateFund:
		actions = append(actions, "[Sweep into the fund]("+tx.Call("Sweep", args...)+")")
	case waiting > 0 && state == stateRefund:
		actions = append(actions, "[Send back to the refund address]("+tx.Call("Sweep", args...)+") ("+reason+")")
	case waiting > 0:
		out.WriteString("Coins are waiting: " + reason + ".\n\n")
	}
	if redeemable {
		actions = append(actions, "[Return my share]("+tx.Call("Return", args...)+")")
	}
	if len(actions) > 0 {
		out.WriteString(strings.Join(actions, " · ") + "\n\n")
	}
	if state == stateFund {
		out.WriteString("Any wallet can send here, including a realm that can only call `Send`. The fund records the deposit address as the donor, and its share at close comes back to the refund address.\n")
	}
	return out.String()
}

func findLane(view treasury.ProgramView, lane string) *treasury.PolicyView {
	for i := range view.Policies {
		if view.Policies[i].Lane == lane {
			return &view.Policies[i]
		}
	}
	return nil
}

func requireNativeAsset(view treasury.ProgramView) {
	if isTokenAsset(view.Asset) {
		panic("this fund holds a GRC20 token; deposit addresses accept native coins only")
	}
}

func requireRefundTo(refundTo address) {
	budget.RequireAddress(refundTo)
	if refundTo == chain.PackageAddress(realmPath) || refundTo == chain.PackageAddress(treasuryPath) {
		panic("refund address must be outside Earmarked")
	}
}

// send moves coins from a deposit address (the live sub-realm token from) to its refund address.
func send(to address, denom string, amount int64, from realm) {
	coins := chain.NewCoins(chain.NewCoin(denom, amount))
	banker.NewBanker(banker.BankerTypeRealmSend, from).SendCoins(from.Address(), to, coins)
}

func isTokenAsset(asset string) bool {
	return strings.HasPrefix(asset, budget.GRC20Prefix)
}

// isValidAddress mirrors budget.RequireAddress without panicking, so Render never aborts.
func isValidAddress(addr address) bool {
	s := string(addr)
	return len(s) == 40 && strings.HasPrefix(s, "g1") && strings.ToLower(s) == s && addr.IsValid()
}

func callerAddress(cur realm) address {
	if !cur.IsCurrent() || cur.PkgPath() != realmPath {
		panic("invalid deposit context")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("send coins to the deposit address with a bank transfer, not attached to this call")
	}
	return cur.Previous().Address()
}

func fundTitle(view treasury.ProgramView) string {
	if view.Title == "" {
		return "Fund " + number(view.ID)
	}
	return budget.MarkdownText(view.Title)
}

func fundURL(id int64) string {
	return strings.TrimPrefix(treasuryPath, "gno.land") + ":" + number(id)
}

func localURL(id int64, rest string) string {
	url := strings.TrimPrefix(realmPath, "gno.land") + ":" + number(id)
	if rest != "" {
		url += "/" + rest
	}
	return url
}

func homeLink() string {
	return "[All deposit addresses](" + strings.TrimPrefix(realmPath, "gno.land") + ")"
}

func number(n int64) string {
	return strconv.FormatInt(n, 10)
}
