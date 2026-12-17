// Package tipjar is a non-custodial Croft widget realm for tipping GNOT.
// Every tip is forwarded 100% to the page owner in the same transaction;
// the realm retains zero balance after any call.
//
// Tipjar never imports the host realm (zero import cycles).
package tipjar

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
)

const (
	realmPath        = "gno.land/r/nym-croft001/tipjar/v1"
	ugnotPerGnot     = int64(1_000_000)
	MinTipUgnot      = int64(100_000)         // 0.1 GNOT
	MaxPresetUgnot   = int64(10_000_000_000)  // 10,000 GNOT
	MaxGoalUgnot                  = int64(100_000_000_000) // 100,000 GNOT
	DefaultCampaignDeadlineBlocks = int64(518_400)         // ~30 days at 5s/block
	MaxCampaignDeadlineBlocks     = int64(6_307_200)       // ~1 year at 5s/block
	MaxLabelBytes    = 60
	MaxPresets       = 3
	MaxNoteBytes     = 80
	MaxRecentStored  = 20
	MaxRecentRender  = 5
	MaxTopRender     = 5
)

type jarConfig struct {
	Presets     []int64
	GoalUgnot   int64
	Label       string
	Beneficiary address
}

// TipRecord records one forwarded tip.
type TipRecord struct {
	Tipper    address
	Amount    int64
	Note      string
	Height    int64
	Anonymous bool // hides donor address from Top Tippers & Recent Tips UI
}

type jar struct {
	totalUgnot   int64
	capUgnot     int64   // optional on-chain hard cap (0 = uncapped); when > 0, funds escrow until target met
	escrowUgnot  int64   // funds currently held in contract escrow awaiting target completion
	beneficiary  address // optional chosen payout wallet (defaults to owner if empty)
	paidOut        bool    // true once escrowed goal funds have been automatically paid out
	closed         bool    // optional owner manual close
	deadlineHeight int64   // block height after which unpaid escrowed backers can self-refund
	count        int
	privateCount int
	byTipper       avl.Tree // public tipper address string -> int64 total ugnot
	escrowByBacker avl.Tree // backer address string (public & private) -> int64 escrowed ugnot
	recent         []TipRecord
}

var (
	jars             avl.Tree // owner address string -> *jar
	totalTips        int
	totalVolumeUgnot int64
	uniqueTippers    avl.Tree // tipper address string -> bool
)

// Stats returns aggregate non-owner tipjar interaction counts.
func Stats() (tips int, tippers int, volumeUgnot int64) {
	return totalTips, uniqueTippers.Size(), totalVolumeUgnot
}

// Tip forwards the attached ugnot coins directly to owner's default jar (pageID == "").
func Tip(cur realm, owner address, note string) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("user EOA call required; realm callers are rejected")
	}
	tipPage(cur, cur.Previous().Address(), owner, "", note, false)
}

// TipPage forwards the attached ugnot coins directly to owner in the same
// transaction and records the tip metadata scoped to (owner, pageID).
//
// Security (V6 / FL-003 / FL-009): pairs runtime.AssertOriginCall() directly in
// the exported crossing entrypoint with cur.Previous().IsUserCall() before
// reading unsafe.OriginSend(), and forwards 100% immediately so the realm
// retains 0 balance.
func TipPage(cur realm, owner address, pageID, note string) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("user EOA call required; realm callers are rejected")
	}
	tipPage(cur, cur.Previous().Address(), owner, pageID, note, false)
}

// TipPrivate forwards 100% of attached ugnot to owner (zero custody) and
// increments the campaign total, while excluding the donor's address from
// public Top Tippers & Recent Tips displays (tx sender remains visible on-chain).
func TipPrivate(cur realm, owner address, pageID, note string) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("user EOA call required; realm callers are rejected")
	}
	tipPage(cur, cur.Previous().Address(), owner, pageID, note, true)
}

// SetGoalCap sets an on-chain hard funding cap (in ugnot) on the caller's
// pageID so contributions that exceed the target are rejected on-chain (0 removes cap).
func SetGoalCap(cur realm, pageID string, capUgnot int64) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("user EOA call required; realm callers are rejected")
	}
	if err := croftkit.ValidatePageID(pageID); err != nil {
		panic("invalid pageID: " + err.Error())
	}
	if capUgnot < 0 || capUgnot > MaxGoalUgnot {
		panic("capUgnot out of range")
	}
	j := getOrCreateJar(caller.Address(), pageID)
	if j.paidOut {
		panic("cannot change goal cap after campaign payout")
	}
	if j.escrowUgnot > 0 {
		panic("cannot change goal cap while funds are held in escrow")
	}
	if capUgnot > 0 && capUgnot <= j.totalUgnot {
		panic("goal cap must exceed already received total")
	}
	j.capUgnot = capUgnot
	if capUgnot == 0 {
		j.deadlineHeight = 0
	} else if j.deadlineHeight == 0 || j.deadlineHeight <= runtime.ChainHeight() {
		j.deadlineHeight = runtime.ChainHeight() + DefaultCampaignDeadlineBlocks
	}
}

// SetDeadline updates the campaign refund deadline (blocks from now) while no funds are escrowed.
func SetDeadline(cur realm, pageID string, durationBlocks int64) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("user EOA call required; realm callers are rejected")
	}
	if err := croftkit.ValidatePageID(pageID); err != nil {
		panic("invalid pageID: " + err.Error())
	}
	if durationBlocks < 1 || durationBlocks > MaxCampaignDeadlineBlocks {
		panic("durationBlocks out of range")
	}
	j := getOrCreateJar(caller.Address(), pageID)
	if j.paidOut {
		panic("cannot change deadline after campaign payout")
	}
	if j.escrowUgnot > 0 {
		panic("cannot change deadline while funds are held in escrow")
	}
	j.deadlineHeight = runtime.ChainHeight() + durationBlocks
}

const croftHostPkgPath = "gno.land/r/nym-croft001/croft/v1"

// SyncGoalCapFromHost synchronizes the on-chain hard funding cap (capUgnot) from
// a Croft page's validated tipjar slot config whenever the Croft host realm
// creates or updates a page. Strictly gated to the Croft host realm.
func SyncGoalCapFromHost(cur realm, owner address, pageID, cfg string) {
	if cur.Previous().PkgPath() != croftHostPkgPath {
		panic("unauthorized: SyncGoalCapFromHost may only be called by croft host realm")
	}
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	if err := croftkit.ValidatePageID(pageID); err != nil {
		panic("invalid pageID: " + err.Error())
	}
	parsed, err := parseConfig(cfg)
	if err != nil {
		return
	}
	if parsed.GoalUgnot <= 0 && !parsed.Beneficiary.IsValid() {
		if j := getJar(owner, pageID); j != nil && !j.paidOut && j.escrowUgnot == 0 {
			j.capUgnot = 0
			j.deadlineHeight = 0
			j.beneficiary = ""
		}
		return
	}
	j := getOrCreateJar(owner, pageID)
	if !j.paidOut {
		if j.escrowUgnot > 0 {
			// Freeze payout beneficiary and funding goal once backer funds are escrowed.
			return
		}
		if parsed.GoalUgnot > 0 && parsed.GoalUgnot <= j.totalUgnot {
			// R-09: never lock a campaign by setting cap <= prior received total.
			return
		}
		j.capUgnot = parsed.GoalUgnot
		if parsed.GoalUgnot == 0 {
			j.deadlineHeight = 0
		} else if j.deadlineHeight == 0 || j.deadlineHeight <= runtime.ChainHeight() {
			j.deadlineHeight = runtime.ChainHeight() + DefaultCampaignDeadlineBlocks
		}
		if parsed.Beneficiary.IsValid() {
			j.beneficiary = parsed.Beneficiary
		} else {
			j.beneficiary = ""
		}
	}
}

// SetClosed manually closes or reopens contributions on the caller's pageID.
func SetClosed(cur realm, pageID string, closed bool) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("user EOA call required; realm callers are rejected")
	}
	if err := croftkit.ValidatePageID(pageID); err != nil {
		panic("invalid pageID: " + err.Error())
	}
	j := getOrCreateJar(caller.Address(), pageID)
	if !closed && j.closed && j.escrowUgnot > 0 {
		panic("cannot reopen a closed campaign while escrowed funds await refund")
	}
	j.closed = closed
}

// ClaimRefund lets a backer reclaim their escrowed GNOT contribution if a goal
// campaign was closed before reaching its funding target.
func ClaimRefund(cur realm, owner address, pageID string) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("user EOA call required; realm callers are rejected")
	}
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	if err := croftkit.ValidatePageID(pageID); err != nil {
		panic("invalid pageID: " + err.Error())
	}
	j := getJar(owner, pageID)
	isExpired := j != nil && j.deadlineHeight > 0 && runtime.ChainHeight() >= j.deadlineHeight
	if j == nil || j.paidOut || (!j.closed && !isExpired) {
		panic("refunds are only available on closed or expired, unpaid campaigns")
	}
	backerKey := caller.Address().String()
	v := j.escrowByBacker.Get(backerKey)
	if v == nil {
		panic("no refundable escrow balance for caller")
	}
	amt := v.(int64)
	if amt <= 0 || j.escrowUgnot < amt {
		panic("no refundable escrow balance for caller")
	}
	// Checks-effects-interactions: update state before transferring coins.
	j.escrowByBacker.Remove(backerKey)
	j.escrowUgnot -= amt
	if j.totalUgnot >= amt {
		j.totalUgnot -= amt
	} else {
		j.totalUgnot = 0
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller.Address(), chain.Coins{{Denom: "ugnot", Amount: amt}})
}

func tipPage(cur realm, tipper, owner address, pageID, note string, anonymous bool) {
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	if err := croftkit.ValidatePageID(pageID); err != nil {
		panic("invalid pageID: " + err.Error())
	}

	existing := getJar(owner, pageID)
	isGoalCampaign := existing != nil && existing.capUgnot > 0
	// Creators can contribute to their own funding goal campaigns (escrowed on-chain),
	// while plain personal tip jars still block self-tipping.
	if tipper == owner && !isGoalCampaign {
		panic("owner cannot tip themselves")
	}

	n := strings.TrimSpace(note)
	if len(n) > MaxNoteBytes {
		panic("note exceeds max size of " + strconv.Itoa(MaxNoteBytes) + " bytes")
	}
	if n != "" {
		if err := croftkit.CheckPrintableSingleLine(n); err != nil {
			panic("invalid note: " + err.Error())
		}
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" {
		panic("only ugnot coins are accepted")
	}
	amt := sent[0].Amount
	// Enforce on-chain campaign close, deadline & hard cap before accepting funds.
	rem := int64(0)
	if existing != nil {
		if existing.closed {
			panic("campaign is closed")
		}
		if existing.capUgnot > 0 {
			if existing.paidOut {
				panic("campaign goal already reached")
			}
			if existing.deadlineHeight > 0 && runtime.ChainHeight() >= existing.deadlineHeight {
				panic("campaign deadline has passed; refunds are open")
			}
			if existing.totalUgnot >= existing.capUgnot {
				panic("campaign goal already reached")
			}
			rem = existing.capUgnot - existing.totalUgnot
			if amt > rem {
				panic("contribution exceeds remaining campaign goal (" + formatGnot(rem) + " GNOT left)")
			}
		}
	}
	// Allow exact remainder contribution even if remaining goal < MinTipUgnot.
	if amt < MinTipUgnot && !(isGoalCampaign && rem > 0 && rem < MinTipUgnot && amt == rem) {
		panic("minimum tip is 0.1 GNOT (100000ugnot)")
	}

	j := getOrCreateJar(owner, pageID)
	payoutAddr := owner
	if j.beneficiary.IsValid() {
		payoutAddr = j.beneficiary
	}

	j.totalUgnot += amt
	j.count++

	if j.capUgnot > 0 {
		// Goal campaign escrow: hold funds in the realm until target is met, then
		// automatically pay out the entire escrowed balance to the chosen wallet.
		j.escrowUgnot += amt
		prevEscrow := int64(0)
		if ev := j.escrowByBacker.Get(tipper.String()); ev != nil {
			prevEscrow = ev.(int64)
		}
		j.escrowByBacker.Set(tipper.String(), prevEscrow+amt)
		if j.totalUgnot >= j.capUgnot && j.escrowUgnot > 0 {
			payoutAmt := j.escrowUgnot
			j.escrowUgnot = 0
			j.escrowByBacker = avl.Tree{}
			j.paidOut = true
			b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
			b.SendCoins(cur.Address(), payoutAddr, chain.Coins{{Denom: "ugnot", Amount: payoutAmt}})
		}
	} else {
		// Plain tip jar / donate: non-custodial immediate forward of exact sent coins via RealmSend.
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), payoutAddr, sent)
	}
	if anonymous {
		j.privateCount++
	} else {
		prev := int64(0)
		if v := j.byTipper.Get(tipper.String()); v != nil {
			prev = v.(int64)
		}
		j.byTipper.Set(tipper.String(), prev+amt)
	}

	rec := TipRecord{
		Tipper:    tipper,
		Amount:    amt,
		Note:      n,
		Height:    runtime.ChainHeight(),
		Anonymous: anonymous,
	}
	j.recent = append(j.recent, rec)
	if len(j.recent) > MaxRecentStored {
		j.recent = j.recent[len(j.recent)-MaxRecentStored:]
	}
	totalTips++
	totalVolumeUgnot += amt
	uniqueTippers.Set(tipper.String(), true)
}

// TotalReceived returns the total ugnot forwarded to owner's default jar.
func TotalReceived(owner address) int64 {
	return TotalReceivedPage(owner, "")
}

// TotalReceivedPage returns the total ugnot forwarded to (owner, pageID).
func TotalReceivedPage(owner address, pageID string) int64 {
	j := getJar(owner, pageID)
	if j == nil {
		return 0
	}
	return j.totalUgnot
}

// TipCountPage returns the number of tips forwarded to (owner, pageID).
func TipCountPage(owner address, pageID string) int {
	j := getJar(owner, pageID)
	if j == nil {
		return 0
	}
	return j.count
}

// EscrowBalancePage returns the ugnot currently held in on-chain escrow for (owner, pageID).
func EscrowBalancePage(owner address, pageID string) int64 {
	j := getJar(owner, pageID)
	if j == nil {
		return 0
	}
	return j.escrowUgnot
}

// IsPaidOutPage reports whether a funded goal campaign has automatically paid out its escrow.
func IsPaidOutPage(owner address, pageID string) bool {
	j := getJar(owner, pageID)
	return j != nil && j.paidOut
}

// BeneficiaryPage returns the chosen payout wallet for (owner, pageID) (defaults to owner).
func BeneficiaryPage(owner address, pageID string) address {
	j := getJar(owner, pageID)
	if j != nil && j.beneficiary.IsValid() {
		return j.beneficiary
	}
	return owner
}

// IsGoalReached reports whether the tipjar for (owner, pageID) has met its
// configured cfg goal, its on-chain hard cap, or has been manually closed.
func IsGoalReached(owner address, pageID, cfg string) bool {
	j := getJar(owner, pageID)
	if j == nil {
		return false
	}
	if j.paidOut {
		return true
	}
	if j.capUgnot > 0 {
		return j.totalUgnot >= j.capUgnot
	}
	if j.closed {
		return false
	}
	if parsed, err := parseConfig(cfg); err == nil && parsed.GoalUgnot > 0 && j.totalUgnot >= parsed.GoalUgnot {
		return true
	}
	return false
}

// Render renders a standalone view of owner's tip jar at /r/.../tipjar/v0:<owner>[/<pageID>].
func Render(path string) string {
	p := strings.TrimSpace(path)
	if p == "" {
		return "# Croft Tip Jar\n\nNon-custodial GNOT tip jar — every tip is forwarded directly to the page owner in the same transaction."
	}
	ownerStr := p
	pageID := ""
	if idx := strings.IndexByte(p, '/'); idx >= 0 {
		ownerStr = p[:idx]
		pageID = p[idx+1:]
	}
	owner := address(ownerStr)
	if !owner.IsValid() {
		return "# Invalid address\n\n`" + croftkit.SanitizeInline(p) + "` is not a valid Gno address."
	}
	return (adapter{}).Render(croftkit.RenderCtx{Owner: owner, PageID: pageID})
}

// Widget returns the croftkit.Widget adapter for registration in the host realm
// or in Mode B standalone realms.
func Widget() croftkit.Widget {
	return adapter{donateMode: false}
}

// DonateWidget returns a project-friendly "donate" widget backed by the same
// non-custodial tipjar engine (buttons: 1 GNOT, 5 GNOT, Donate privately).
func DonateWidget() croftkit.Widget {
	return adapter{donateMode: true}
}

type adapter struct {
	donateMode bool
}

func (a adapter) Kind() string {
	if a.donateMode {
		return "donate"
	}
	return "tipjar"
}

func (a adapter) Describe() string {
	if a.donateMode {
		return "Non-custodial GNOT project donations (cfg: amounts=1,5)"
	}
	return "Non-custodial GNOT tip jar & funding goal (cfg: amounts=1,5 [; goal=100 ; label=Title])"
}

func (adapter) ValidateCfg(cfg string) error {
	_, err := parseConfig(cfg)
	return err
}

func (a adapter) Render(ctx croftkit.RenderCtx) string {
	parsed, err := parseConfig(ctx.Cfg)
	if err != nil {
		parsed = jarConfig{Presets: defaultPresets()}
	}

	j := getJar(ctx.Owner, ctx.PageID)
	raised := int64(0)
	supporters := 0
	if j != nil {
		raised = j.totalUgnot
		supporters = j.byTipper.Size() + j.privateCount
	}
	pid := strings.TrimSpace(ctx.PageID)
	btnVariant := croftkit.AccentButtonVariant(ctx.ButtonStyle, ctx.Accent)

	var sb strings.Builder
	hasOnChainCampaign := j != nil && (j.capUgnot > 0 || j.escrowUgnot > 0 || j.paidOut)
	if parsed.GoalUgnot > 0 || hasOnChainCampaign {
		// Two-column fundraising split card (inspired by UI/ref/fundraising.webp).
		// R-05: On-chain capUgnot, escrowUgnot, paidOut, and beneficiary are authoritative over slot.Cfg.
		effectiveGoal := parsed.GoalUgnot
		if j != nil && j.capUgnot > 0 {
			effectiveGoal = j.capUgnot
		}
		campaignRaised := raised
		heading := "Funding Goal"
		if parsed.Label != "" {
			heading = croftkit.SanitizeInline(parsed.Label)
		}
		pct := 0
		if effectiveGoal > 0 {
			pct = int((campaignRaised * 100) / effectiveGoal)
		}
		barPct := pct
		if barPct > 100 {
			barPct = 100
		}

		sb.WriteString("<gno-frame>\n\n")
		sb.WriteString("## " + croftkit.EmojiPrefix(ctx, "🎯"))
		sb.WriteString(heading)
		sb.WriteString("\n\n")
		sb.WriteString(croftkit.EmojiPrefix(ctx, "👥") + "**")
		sb.WriteString(strconv.Itoa(supporters))
		sb.WriteString(" backers** supported this campaign\n\n")
		sb.WriteString("**")
		sb.WriteString(strconv.Itoa(pct))
		sb.WriteString("% funded** · **")
		sb.WriteString(formatGnot(campaignRaised))
		sb.WriteString(" / ")
		sb.WriteString(formatGnot(effectiveGoal))
		sb.WriteString(" GNOT**")
		isClosed := j != nil && j.closed
		isExpired := j != nil && !j.paidOut && j.deadlineHeight > 0 && runtime.ChainHeight() >= j.deadlineHeight
		refundsAvailable := (isClosed || isExpired) && j != nil && !j.paidOut && j.escrowUgnot > 0
		isGoalReached := (j != nil && j.paidOut) || (!refundsAvailable && !isClosed && !isExpired && effectiveGoal > 0 && campaignRaised >= effectiveGoal)
		if isGoalReached {
			if croftkit.ShowWidgetEmojis(ctx) {
				sb.WriteString(" 🎉")
			}
		}
		sb.WriteString("\n\n`")
		sb.WriteString(progressBar(barPct))
		sb.WriteString("`\n\n")
		payoutWallet := ctx.Owner
		if j != nil && (j.escrowUgnot > 0 || j.paidOut) {
			if j.beneficiary.IsValid() {
				payoutWallet = j.beneficiary
			}
		} else if j != nil && j.beneficiary.IsValid() {
			payoutWallet = j.beneficiary
		} else if parsed.Beneficiary.IsValid() {
			payoutWallet = parsed.Beneficiary
		}
		if refundsAvailable {
			sb.WriteString("### Campaign Closed — Refunds Available\n\n")
			sb.WriteString("This campaign ended before reaching its goal. Backers can reclaim their escrowed GNOT below.\n\n")
			refundURL := txlink.Realm(realmPath).Call("ClaimRefund", "owner", ctx.Owner.String(), "pageID", pid)
			sb.WriteString(`<gno-button href="`)
			sb.WriteString(refundURL)
			sb.WriteString(`" label="` + croftkit.EmojiPrefix(ctx, "↩️") + `Claim Escrow Refund" variant="warning" />` + "\n\n")
		} else if isGoalReached {
			sb.WriteString("### " + croftkit.EmojiPrefix(ctx, "🎉") + "Campaign Funded!\n\n")
			sb.WriteString("This campaign has reached its target and is no longer accepting contributions.\n\n")
			if j != nil && j.paidOut {
				sb.WriteString("_" + croftkit.EmojiPrefix(ctx, "✅") + "Target met · Escrowed funds automatically paid out to `" + shortAddr(payoutWallet.String()) + "`._\n\n")
			} else {
				sb.WriteString("_" + croftkit.EmojiPrefix(ctx, "✅") + "Target met · Contributions reached the funding goal._\n\n")
			}
		} else if isClosed || isExpired {
			sb.WriteString("### Campaign Closed\n\n")
			sb.WriteString("This campaign is closed and is no longer accepting contributions.\n\n")
		} else {
			for i, amt := range parsed.Presets {
				if i > 0 {
					sb.WriteString(" ")
				}
				url := buildTipURL(ctx.Owner, pid, amt)
				sb.WriteString(`<gno-button href="`)
				sb.WriteString(url)
				sb.WriteString(`" label="`)
				sb.WriteString(croftkit.EmojiPrefix(ctx, "⚡")+"Fund "+formatGnot(amt)+" GNOT")
				sb.WriteString(`" variant="`)
				sb.WriteString(btnVariant)
				sb.WriteString(`" />`)
			}
			sb.WriteString("\n\n")
			customURL := buildTipURL(ctx.Owner, pid, 1*ugnotPerGnot)
			privURL := txlink.Realm(realmPath).NewLink("TipPrivate").
				AddArgs("owner", ctx.Owner.String(), "pageID", pid).
				SetSend("1000000ugnot").
				URL()
			sb.WriteString(`<gno-button href="`)
			sb.WriteString(customURL)
			sb.WriteString(`" label="`)
			sb.WriteString(croftkit.EmojiPrefix(ctx, "⚡")+"Custom Amount")
			sb.WriteString(`" variant="outline" /> `)
			sb.WriteString(`<gno-button href="`)
			sb.WriteString(privURL)
			sb.WriteString(`" label="`)
			sb.WriteString(croftkit.EmojiPrefix(ctx, "🕵️")+"Fund Privately")
			sb.WriteString(`" variant="outline" />`)
			deadlineNote := ""
			if j != nil && j.deadlineHeight > 0 {
				deadlineNote = " · Refund deadline: block #" + strconv.FormatInt(j.deadlineHeight, 10)
			}
			sb.WriteString("\n\n_" + croftkit.EmojiPrefix(ctx, "🔒") + "Escrowed on-chain · Auto-pays out to `" + shortAddr(payoutWallet.String()) + "` once target is met" + deadlineNote + " (`1000000ugnot` = 1 GNOT)._\n\n")
		}
		sb.WriteString("</gno-frame>\n\n")
	} else {
		isDonate := a.donateMode || ctx.PageType == croftkit.PageTypeProject
		if isDonate {
			sb.WriteString("### Donate\n\n")
		} else {
			sb.WriteString("### Tip Jar\n\n")
		}
		buttons := make([]string, 0, len(parsed.Presets)+1)
		for _, amt := range parsed.Presets {
			url := buildTipURL(ctx.Owner, pid, amt)
			var btn strings.Builder
			btn.WriteString(`<gno-button href="`)
			btn.WriteString(url)
			if isDonate {
				btn.WriteString(`" label="`)
				btn.WriteString(formatGnot(amt))
				btn.WriteString(` GNOT" variant="`)
			} else {
				btn.WriteString(`" label="` + croftkit.EmojiPrefix(ctx, "⚡") + `Tip `)
				btn.WriteString(formatGnot(amt))
				btn.WriteString(` GNOT" variant="`)
			}
			btn.WriteString(btnVariant)
			btn.WriteString(`" />`)
			buttons = append(buttons, btn.String())
		}
		privURL := txlink.Realm(realmPath).NewLink("TipPrivate").
			AddArgs("owner", ctx.Owner.String(), "pageID", pid).
			SetSend("1000000ugnot").
			URL()
		privLabel := croftkit.EmojiPrefix(ctx, "🕵️") + "Tip Privately"
		if isDonate {
			privLabel = croftkit.EmojiPrefix(ctx, "🕵️") + "Donate privately"
		}
		buttons = append(buttons, `<gno-button href="`+privURL+`" label="`+privLabel+`" variant="outline" />`)

		// Stack buttons vertically across strictly 2 columns (never exceeding 2 columns).
		var col1, col2 []string
		for i, b := range buttons {
			if i%2 == 0 {
				col1 = append(col1, b)
			} else {
				col2 = append(col2, b)
			}
		}
		sb.WriteString("<gno-columns>\n\n")
		sb.WriteString(strings.Join(col1, "\n\n"))
		if len(col2) > 0 {
			sb.WriteString("\n\n<gno-columns-sep />\n\n")
			sb.WriteString(strings.Join(col2, "\n\n"))
		}
		sb.WriteString("\n\n</gno-columns>\n\n")
	}

	if j == nil || j.count == 0 {
		if parsed.GoalUgnot > 0 {
			sb.WriteString("_No contributions yet. Funds are escrowed on-chain and paid out automatically once the target is met._\n")
		} else {
			sb.WriteString("_No contributions yet. 100% forwarded directly to the page owner in the same tx (non-custodial)._\n")
		}
		return sb.String()
	}

	if parsed.GoalUgnot == 0 {
		sb.WriteString("**Total received:** ")
		sb.WriteString(formatGnot(j.totalUgnot))
		sb.WriteString(" GNOT (")
		sb.WriteString(strconv.Itoa(j.count))
		sb.WriteString(" tips)\n\n")
	}

	// Top 5 tippers (bounded O(N*K) selection without full-slice allocation or O(N^2) sort)
	type tipperSum struct {
		addr string
		amt  int64
	}
	top := make([]tipperSum, 0, MaxTopRender)
	j.byTipper.Iterate("", "", func(key string, val any) bool {
		cand := tipperSum{addr: key, amt: val.(int64)}
		pos := len(top)
		for i := 0; i < len(top); i++ {
			if cand.amt > top[i].amt || (cand.amt == top[i].amt && cand.addr < top[i].addr) {
				pos = i
				break
			}
		}
		if pos >= MaxTopRender {
			return false
		}
		if len(top) < MaxTopRender {
			top = append(top, tipperSum{})
		}
		for k := len(top) - 1; k > pos; k-- {
			top[k] = top[k-1]
		}
		top[pos] = cand
		return false
	})

	isDonate := a.donateMode || ctx.PageType == croftkit.PageTypeProject
	topHdr := "**Top tippers:**\n\n"
	recHdr := "**Recent tips:**\n\n"
	verb := " tipped **"
	if isDonate {
		topHdr = "**Top donors:**\n\n"
		recHdr = "**Recent donations:**\n\n"
		verb = " donated **"
	}

	// Render Top Tippers/Donors and Recent Tips/Donations side-by-side in 2 columns.
	sb.WriteString("<gno-columns>\n\n")
	sb.WriteString(topHdr)
	for _, t := range top {
		label, av := resolveTipper(ctx, address(t.addr))
		sb.WriteString("- ")
		if av != "" {
			sb.WriteString("[![" + label + "](" + croftkit.SmallAvatarURL(av) + ")](" + ctx.PagePath + ") ")
		}
		sb.WriteString(label)
		sb.WriteString(" — **")
		sb.WriteString(formatGnot(t.amt))
		sb.WriteString(" GNOT**\n")
	}
	sb.WriteString("\n<gno-columns-sep />\n\n")
	sb.WriteString(recHdr)
	shown := 0
	for i := len(j.recent) - 1; i >= 0 && shown < MaxRecentRender; i-- {
		rec := j.recent[i]
		shown++
		if rec.Anonymous {
			sb.WriteString("- _" + croftkit.EmojiPrefix(ctx, "🕵️") + "Anonymous backer_ contributed **")
		} else {
			label, av := resolveTipper(ctx, rec.Tipper)
			sb.WriteString("- ")
			if av != "" {
				sb.WriteString("[![" + label + "](" + croftkit.SmallAvatarURL(av) + ")](" + ctx.PagePath + ") ")
			}
			sb.WriteString(label)
			sb.WriteString(verb)
		}
		sb.WriteString(formatGnot(rec.Amount))
		sb.WriteString(" GNOT**")
		if rec.Note != "" {
			sb.WriteString(": ")
			sb.WriteString(croftkit.SanitizeInline(rec.Note))
		}
		sb.WriteByte('\n')
	}
	sb.WriteString("\n</gno-columns>\n")
	return sb.String()
}

func buildTipURL(owner address, pid string, amt int64) string {
	if pid == "" {
		link := txlink.Realm(realmPath).NewLink("Tip").AddArgs("owner", owner.String())
		if amt > 0 {
			link = link.SetSend(strconv.FormatInt(amt, 10) + "ugnot")
		}
		return link.URL()
	}
	link := txlink.Realm(realmPath).NewLink("TipPage").AddArgs("owner", owner.String(), "pageID", pid)
	if amt > 0 {
		link = link.SetSend(strconv.FormatInt(amt, 10) + "ugnot")
	}
	return link.URL()
}

// --- Internal helpers ---

func getJar(owner address, pageID string) *jar {
	v := jars.Get(croftkit.ScopeKey(owner, pageID))
	if v == nil {
		return nil
	}
	return v.(*jar)
}

func getOrCreateJar(owner address, pageID string) *jar {
	if j := getJar(owner, pageID); j != nil {
		return j
	}
	j := &jar{}
	jars.Set(croftkit.ScopeKey(owner, pageID), j)
	return j
}

func defaultPresets() []int64 {
	return []int64{1 * ugnotPerGnot, 5 * ugnotPerGnot}
}

func parseConfig(cfg string) (jarConfig, error) {
	out := jarConfig{Presets: defaultPresets()}
	trimmed := strings.TrimSpace(cfg)
	if trimmed == "" {
		return out, nil
	}
	if err := croftkit.CheckPrintableSingleLine(trimmed); err != nil {
		return jarConfig{}, err
	}
	parts := strings.Split(trimmed, ";")
	seenAny := false
	for _, rp := range parts {
		p := strings.TrimSpace(rp)
		if p == "" {
			continue
		}
		seenAny = true
		switch {
		case strings.HasPrefix(p, "amounts="):
			presets, err := parseAmountList(strings.TrimPrefix(p, "amounts="))
			if err != nil {
				return jarConfig{}, err
			}
			out.Presets = presets
		case strings.HasPrefix(p, "goal="):
			amt, err := parseGnotDecimal(strings.TrimSpace(strings.TrimPrefix(p, "goal=")))
			if err != nil {
				return jarConfig{}, errors.New("invalid goal: " + err.Error())
			}
			if amt < MinTipUgnot || amt > MaxGoalUgnot {
				return jarConfig{}, errors.New("goal must be between 0.1 and 100000 GNOT")
			}
			out.GoalUgnot = amt
		case strings.HasPrefix(p, "label="):
			lbl := strings.TrimSpace(strings.TrimPrefix(p, "label="))
			if lbl == "" || len(lbl) > MaxLabelBytes {
				return jarConfig{}, errors.New("label must be 1.." + strconv.Itoa(MaxLabelBytes) + " bytes")
			}
			out.Label = lbl
		case strings.HasPrefix(p, "beneficiary="):
			addrStr := strings.TrimSpace(strings.TrimPrefix(p, "beneficiary="))
			addr := address(addrStr)
			if !addr.IsValid() {
				return jarConfig{}, errors.New("invalid beneficiary address: " + addrStr)
			}
			out.Beneficiary = addr
		default:
			return jarConfig{}, errors.New("tipjar config keys must be amounts=..., goal=..., label=..., or beneficiary=...")
		}
	}
	if !seenAny {
		return out, nil
	}
	return out, nil
}

func parseAmountList(rawList string) ([]int64, error) {
	parts := strings.Split(rawList, ",")
	if len(parts) == 0 || len(parts) > MaxPresets {
		return nil, errors.New("tipjar supports 1 to 3 preset amounts")
	}
	res := make([]int64, 0, len(parts))
	for _, p := range parts {
		amt, err := parseGnotDecimal(strings.TrimSpace(p))
		if err != nil {
			return nil, err
		}
		if amt < MinTipUgnot || amt > MaxPresetUgnot {
			return nil, errors.New("each preset amount must be between 0.1 and 10,000 GNOT")
		}
		res = append(res, amt)
	}
	return res, nil
}

func progressBar(pct int) string {
	if pct < 0 {
		pct = 0
	}
	if pct > 100 {
		pct = 100
	}
	filled := pct / 10
	return strings.Repeat("█", filled) + strings.Repeat("░", 10-filled)
}

// parseGnotDecimal parses a positive GNOT amount (up to 6 decimal places, e.g. "0.5", "1", "2.25") into ugnot.
func parseGnotDecimal(s string) (int64, error) {
	if s == "" {
		return 0, errors.New("empty amount")
	}
	dot := strings.IndexByte(s, '.')
	if dot < 0 {
		whole, err := strconv.ParseInt(s, 10, 64)
		if err != nil || whole < 0 || whole > MaxGoalUgnot/ugnotPerGnot {
			return 0, errors.New("invalid GNOT amount: " + s)
		}
		return whole * ugnotPerGnot, nil
	}
	wholeStr := s[:dot]
	fracStr := s[dot+1:]
	if wholeStr == "" || fracStr == "" || len(fracStr) > 6 || strings.Contains(fracStr, ".") {
		return 0, errors.New("invalid GNOT decimal: " + s)
	}
	whole, err := strconv.ParseInt(wholeStr, 10, 64)
	if err != nil || whole < 0 || whole > MaxGoalUgnot/ugnotPerGnot {
		return 0, errors.New("invalid GNOT amount: " + s)
	}
	padded := fracStr + strings.Repeat("0", 6-len(fracStr))
	frac, err := strconv.ParseInt(padded, 10, 64)
	if err != nil || frac < 0 {
		return 0, errors.New("invalid GNOT fractional part: " + s)
	}
	return whole*ugnotPerGnot + frac, nil
}

func formatGnot(ugnot int64) string {
	whole := ugnot / ugnotPerGnot
	frac := ugnot % ugnotPerGnot
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fracStr := strconv.FormatInt(frac, 10)
	if len(fracStr) < 6 {
		fracStr = strings.Repeat("0", 6-len(fracStr)) + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr
}

func shortAddr(s string) string {
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func padButtonLabel(label string, width int) string {
	n := 0
	for range label {
		n++
	}
	if n >= width {
		return label
	}
	return label + strings.Repeat("\u00a0", width-n)
}

func resolveTipper(ctx croftkit.RenderCtx, a address) (string, string) {
	if ctx.LookupProfile != nil {
		dn, av := ctx.LookupProfile(a)
		if dn != "" {
			return "**" + croftkit.SanitizeInline(dn) + "**", av
		}
	}
	return "`" + shortAddr(a.String()) + "`", ""
}
