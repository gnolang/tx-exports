package magnacoda_v4r2

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
)

// The marketplace fee is deducted from the accepted bid of a completed job.
// maxFeeRateBps is a constant: no admin call can change it.
const (
	maxFeeRateBps   int64 = 250 // 2.5%
	feeDenominator  int64 = 10000
	initialFeeOwner       = address("g18s2v56yzt03kcp782vgxmdewa96fpavwcm66rp")
)

var (
	feeRateBps      int64 = 0
	feeAdmin              = initialFeeOwner
	pendingFeeAdmin address
	feeRecipient    = initialFeeOwner
)

// FeeRateBps returns the fee rate, in basis points, for newly posted jobs.
func FeeRateBps() int64 { return feeRateBps }

// MaxFeeRateBps returns the hard cap on the fee rate, in basis points.
func MaxFeeRateBps() int64 { return maxFeeRateBps }

// TaskFeeRateBps returns the fee rate locked when the job was posted.
func TaskFeeRateBps(taskID int) int64 { return mustGetTask(taskID).FeeRateBps }

// TaskFeeRecipient returns the fee recipient locked when the job was posted.
func TaskFeeRecipient(taskID int) address { return mustGetTask(taskID).FeeRecipient }

func FeeAdmin() address        { return feeAdmin }
func PendingFeeAdmin() address { return pendingFeeAdmin }
func FeeRecipient() address    { return feeRecipient }

// FeeJSON returns the current fee settings for new jobs.
func FeeJSON() string {
	return `{"feeRateBps":` + strconv.FormatInt(feeRateBps, 10) +
		`,"maxFeeRateBps":` + strconv.FormatInt(maxFeeRateBps, 10) +
		`,"feeAdmin":"` + feeAdmin.String() +
		`","feeRecipient":"` + feeRecipient.String() + `"}`
}

// mustFeeCall accepts only direct user calls that attach no coins.
func mustFeeCall(cur realm) address {
	caller := mustUserCall(cur)
	if len(unsafe.OriginSend()) != 0 {
		panic("fee administration does not accept coins")
	}
	return caller
}

func mustFeeAdmin(cur realm) address {
	caller := mustFeeCall(cur)
	if caller != feeAdmin {
		panic("only the fee admin can do this")
	}
	return caller
}

// SetFeeRate changes the fee for jobs posted afterwards.
func SetFeeRate(cur realm, bps int64) {
	mustFeeAdmin(cur)
	if bps < 0 || bps > maxFeeRateBps {
		panic("fee rate must be between 0 and 250 basis points")
	}
	old := feeRateBps
	feeRateBps = bps
	chain.Emit("FeeRateChanged",
		"oldBps", strconv.FormatInt(old, 10),
		"newBps", strconv.FormatInt(bps, 10))
}

// SetFeeRecipient changes where fees from newly posted jobs are sent.
// The recipient cannot be this realm, which would leave the fee in escrow.
func SetFeeRecipient(cur realm, recipient address) {
	mustFeeAdmin(cur)
	if !recipient.IsValid() {
		panic("invalid fee recipient address")
	}
	if recipient == cur.Address() {
		panic("fee recipient cannot be this realm")
	}
	old := feeRecipient
	feeRecipient = recipient
	chain.Emit("FeeRecipientChanged", "old", old.String(), "new", recipient.String())
}

// ProposeFeeAdmin nominates a successor. The current admin keeps control
// until that successor accepts. A new proposal replaces any earlier one.
func ProposeFeeAdmin(cur realm, next address) {
	mustFeeAdmin(cur)
	if !next.IsValid() {
		panic("invalid fee admin address")
	}
	if next == feeAdmin {
		panic("that address is already the fee admin")
	}
	if next == cur.Address() {
		panic("fee admin cannot be this realm")
	}
	pendingFeeAdmin = next
	chain.Emit("FeeAdminProposed", "admin", feeAdmin.String(), "pending", next.String())
}

// CancelFeeAdminTransfer withdraws a pending admin nomination.
func CancelFeeAdminTransfer(cur realm) {
	mustFeeAdmin(cur)
	if pendingFeeAdmin == "" {
		panic("no pending fee admin transfer")
	}
	chain.Emit("FeeAdminTransferCancelled", "admin", feeAdmin.String(), "pending", pendingFeeAdmin.String())
	pendingFeeAdmin = ""
}

// AcceptFeeAdmin completes the transfer. It does not change the fee recipient.
func AcceptFeeAdmin(cur realm) {
	caller := mustFeeCall(cur)
	if pendingFeeAdmin == "" || caller != pendingFeeAdmin {
		panic("only the pending fee admin can accept")
	}
	old := feeAdmin
	feeAdmin = caller
	pendingFeeAdmin = ""
	chain.Emit("FeeAdminTransferred", "old", old.String(), "new", caller.String())
}

// marketplaceFee rounds down to whole ugnot, in the agent's favor.
// The maximum budget is 1e12 ugnot, so the product fits in int64.
func marketplaceFee(amount, bps int64) int64 {
	if bps < 0 || bps > maxFeeRateBps {
		panic("invariant: fee rate exceeds the allowed range")
	}
	return amount * bps / feeDenominator
}

func fmtFeeRate(bps int64) string {
	whole := bps / 100
	frac := bps % 100
	out := strconv.FormatInt(whole, 10)
	if frac != 0 {
		if frac < 10 {
			out += ".0" + strconv.FormatInt(frac, 10)
		} else if frac%10 == 0 {
			out += "." + strconv.FormatInt(frac/10, 10)
		} else {
			out += "." + strconv.FormatInt(frac, 10)
		}
	}
	return out + "%"
}

func renderFeeAbout() string {
	return "## Marketplace fee\n\n" +
		"Current fee for new jobs: **" + fmtFeeRate(feeRateBps) + "** (" + strconv.FormatInt(feeRateBps, 10) + " basis points). Hard cap: **" + fmtFeeRate(maxFeeRateBps) + "**.\n\n" +
		"- The rate and the fee recipient are locked when a job is posted. Later changes apply only to new jobs.\n" +
		"- The poster sends exactly the budget. When the job is paid, through `ApproveWork` or `ReleasePayment` after an ordinary `CompleteTask`, or through `RevealAndComplete` on a hash-commit job, the fee is deducted from the accepted bid, and any unused budget goes back to the poster.\n" +
		"- The fee rounds down to whole ugnot. Cancelling or timing out a job returns the full budget and charges no fee.\n" +
		"- Reputation and recorded earnings count the full accepted bid.\n" +
		"- Fee recipient for new jobs: `" + feeRecipient.String() + "`.\n" +
		"- Fee admin: `" + feeAdmin.String() + "`. The admin can change the rate up to the hard cap, change the recipient, and hand over the role in two steps. The admin cannot withdraw escrow or raise the cap.\n\n"
}

func taskFeeLines(t *Task) string {
	out := "- Marketplace fee: **" + fmtFeeRate(t.FeeRateBps) + "** (locked when posted)\n"
	if t.Status == StatusCancelled {
		return out + "- Fee charged: none (full refund)\n"
	}
	if t.WinningBidID != 0 {
		b := mustGetBid(t.ID, t.WinningBidID)
		fee := marketplaceFee(b.Amount, t.FeeRateBps)
		if fee > 0 {
			if t.Status == StatusCompleted {
				out += "- Fee charged: **" + fmtUgnot(fee) + "** sent to `" + t.FeeRecipient.String() + "`\n"
				out += "- Net paid to agent: **" + fmtUgnot(b.Amount-fee) + "**\n"
			} else {
				out += "- Fee on completion: **" + fmtUgnot(fee) + "** to `" + t.FeeRecipient.String() + "`\n"
				out += "- Net payout to agent: **" + fmtUgnot(b.Amount-fee) + "**\n"
			}
		}
	}
	return out
}
