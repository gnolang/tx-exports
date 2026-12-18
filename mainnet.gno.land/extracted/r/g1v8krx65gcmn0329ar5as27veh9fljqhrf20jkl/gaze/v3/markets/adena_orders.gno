package markets

import (
	"strconv"

	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pmrouter"
)

func configureWallet(d *walletDraft, pkg string) bool {
	if pkg != "pmrouter" {
		return d.configure(pkg, "BuyUnified", "SellUnified", 40000000)
	}
	m := d.market
	if m.Collateral != "ugnot" || !pmrouter.IsRegistered(m.Id) {
		return false
	}
	d.storageLimit = 500000
	switch d.method {
	case "MakeOrder", "PruneExpiredOrders":
		if !pamm.TradingOpen(m.Id) || len(d.tags) != 2 || !isBool(d.tags[0]) || !isBool(d.tags[1]) {
			return false
		}
		d.bind("marketId", m.Id)
		d.bind("isYes", d.tags[0])
		d.bind("isBuy", d.tags[1])
		if d.method == "PruneExpiredOrders" {
			d.bind("cursor", "")
			d.number("limit", "Listings to check from the best price (1–100)", 1, pmrouter.MaxPruneScan)
			return true
		}
		d.orderTerms(d.tags[1] == "true", 0)
		d.toSigner("to")
		return true
	case "CancelOrder", "ClaimProceeds", "ReplaceOrder":
		if len(d.tags) < 2 || !isMarketID(d.tags[1]) {
			return false
		}
		// GetOrder panics for a missing hash. Verify this exact, immutable
		// market index entry before reading a user-supplied order ID.
		index, err := strconv.Atoi(d.tags[0])
		if err != nil || index < 0 || strconv.Itoa(index) != d.tags[0] {
			return false
		}
		ids := pmrouter.GetMarketOrderHashes(m.Id, index, 1)
		if len(ids) != 1 || ids[0] != d.tags[1] {
			return false
		}
		o := pmrouter.GetOrder(ids[0])
		d.bind("orderHash", o.Hash)
		d.summary.WriteString("- " + orderLabel(o.IsYes, o.IsBuy) + " · Owner: `" + o.Owner.String() + "`\n")
		if d.method == "ReplaceOrder" {
			if len(d.tags) != 3 || !pmrouter.IsOrderActive(o.Hash) {
				return false
			}
			escrow := o.EscrowShares
			if o.IsBuy {
				escrow = o.EscrowCollateral
			}
			if d.tags[2] != escrow.String() {
				return false
			}
			d.account = o.Owner.String()
			d.summary.WriteString("- Replacement loses queue priority. Claim earlier fills on the old order.\n")
			d.orderTerms(o.IsBuy, int64(escrow.Uint64()))
			d.bind("expectedEscrow", escrow.String())
			return true
		}
		if len(d.tags) != 2 {
			return false
		}
		if d.method == "CancelOrder" && o.EscrowShares.IsZero() && o.EscrowCollateral.IsZero() {
			return false
		}
		if d.method == "ClaimProceeds" && o.ClaimableShares.IsZero() && o.ClaimableColl.IsZero() {
			return false
		}
		// Only the owner can cancel or claim, and an empty recipient is the
		// signer, so another account's link fails on chain instead of paying.
		d.toSigner("to")
		d.account = o.Owner.String()
		return true
	}
	return false
}

func (d *walletDraft) orderTerms(bid bool, escrow int64) {
	d.storageLimit = 10000000
	shares := d.number("sharesIn", "New total in raw shares", 1, maxInput)
	collateral := d.number("collateralIn", "New total price in ugnot", 1, maxInput)
	d.deadline(d.market.Close)
	d.choice("partialFill", "Allow partial fills?")
	if d.values == nil {
		return
	}
	// One basis point, rounded up without overflowing the int64 input.
	tick := shares / 10000
	if shares%10000 != 0 {
		tick++
	}
	if collateral >= shares || (bid && collateral < tick) || (!bid && shares-collateral < tick) {
		d.problem = "Choose a price below par, with bids at least 1 bp or asks at most 9999 bps."
		return
	}
	if bid {
		if collateral > escrow {
			d.send = collateral - escrow
		} else if collateral < escrow {
			d.summary.WriteString("- Escrow refund: " + decimal(escrow-collateral) + " ugnot (" + gnot(escrow-collateral) + " GNOT)\n")
		}
	} else if shares > escrow {
		d.summary.WriteString("- Wallet debit: " + decimal(shares-escrow) + " raw shares\n")
	} else if shares < escrow {
		d.summary.WriteString("- Escrow refund: " + decimal(escrow-shares) + " raw shares\n")
	}
}
