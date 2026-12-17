package security_bounties

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	bt "gno.land/p/howl/security_bounties/v1"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/gov/dao"
)

// Payout executes an atomic payout batch. Only the current owner may call it.
// Every record is revalidated against the stored bounty and username binding;
// if any record mismatches, the whole transaction panics before coins move.
func Payout(cur realm, records []bt.Record) {
	if err := payoutDispatch(0, cur, records); err != nil {
		panic(err.Error())
	}
}

func payoutDispatch(_ int, rlm realm, records []bt.Record) error {
	return auth.DoByPrevious(0, rlm, "payout", func() error {
		return executePayout(0, rlm, records)
	})
}

// checkPayoutRecords validates a payout request against the current on-chain
// bounty records.  It performs no mutation.  It returns the matched bounty
// pointers, normalized request records, and per-denom totals.
func checkPayoutRecords(records []bt.Record) ([]*bountyRecord, []bt.Record, map[string]int64, error) {
	if len(records) == 0 {
		return nil, nil, nil, errors.New("payout request is empty")
	}
	seen := make(map[int64]bool, len(records))
	targets := make(map[string]address)
	recs := make([]*bountyRecord, len(records))
	norm := make([]bt.Record, len(records))
	totals := make(map[string]int64)
	for i, r := range records {
		if r.ID <= 0 {
			return nil, nil, nil, errors.New("invalid bounty ID in payout request")
		}
		if seen[r.ID] {
			return nil, nil, nil, errors.New("duplicate bounty ID in payout request: " + strconv.FormatInt(r.ID, 10))
		}
		seen[r.ID] = true
		rec := getBountyRec(r.ID)
		if rec == nil {
			return nil, nil, nil, errors.New("bounty not found: " + strconv.FormatInt(r.ID, 10))
		}
		if rec.paid {
			return nil, nil, nil, errors.New("bounty is already paid: " + strconv.FormatInt(r.ID, 10))
		}
		if rec.recipientAddr == "" {
			return nil, nil, nil, errors.New("bounty has no payout address: " + strconv.FormatInt(r.ID, 10))
		}
		target, err := recipientAddress(rec.recipientName, rec.recipientAddr)
		if err != nil {
			return nil, nil, nil, err
		}
		if r.Target != target {
			return nil, nil, nil, errors.New("recipient address mismatch for bounty: " + strconv.FormatInt(r.ID, 10))
		}
		key := recipientKey(rec.recipientName)
		if other, ok := targets[key]; ok && other != target {
			return nil, nil, nil, errors.New("conflicting addresses for the same recipient")
		}
		targets[key] = target
		if upgraded != nil {
			active, ok := upgraded.GetBounty(r.ID)
			if !ok || active.ID != r.ID || active.Status != bt.StatusUnpaid ||
				active.RecipientName != rec.recipientName || active.RecipientAddr != target || !coinsEqual(active.Amount, rec.amount) {
				return nil, nil, nil, errors.New("upgrade bounty differs from router record")
			}
		}
		reqAmount, err := copyValidatedCoins(r.Amount)
		if err != nil {
			return nil, nil, nil, errors.New("invalid payout amount for bounty " + strconv.FormatInt(r.ID, 10))
		}
		if !coinsEqual(reqAmount, rec.amount) {
			return nil, nil, nil, errors.New("amount mismatch for bounty: " + strconv.FormatInt(r.ID, 10))
		}
		for _, c := range rec.amount {
			if err := addToTotal(totals, c); err != nil {
				return nil, nil, nil, err
			}
		}
		recs[i] = rec
		norm[i] = bt.Record{ID: rec.id, Target: target, Amount: reqAmount}
	}
	return recs, norm, totals, nil
}

func executePayout(_ int, rlm realm, records []bt.Record) error {
	recs, norm, totals, err := checkPayoutRecords(records)
	if err != nil {
		return err
	}
	from := rlm.Address()
	sendBanker := banker.NewBanker(banker.BankerTypeRealmSend, rlm)
	for denom, total := range totals {
		bal := sendBanker.GetCoin(from, denom)
		if bal < total {
			return errors.New("insufficient realm balance for denom: " + denom)
		}
	}
	if upgraded != nil {
		// Pass only the live proxy token and an independent copy. Both direct
		// and GovDAO calls spend from the same bank and journal once in v1.
		if err := upgraded.Payout(0, rlm, cloneRecords(norm)); err != nil {
			return err
		}
	} else {
		for _, record := range norm {
			sendBanker.SendCoins(from, record.Target, record.Amount)
		}
	}
	payoutID := nextPayoutID
	nextPayoutID++
	height := runtime.ChainHeight()
	payoutRec := &payoutRecord{
		id:      payoutID,
		height:  height,
		records: norm,
		total:   totalsString(totals),
	}
	payouts.Set(idKey(payoutID), payoutRec)
	for i := range recs {
		rec := recs[i]
		unpaidIndex.remove(rec)
		recipientAddresses.Set(recipientKey(rec.recipientName), norm[i].Target)
		rec.paid = true
		rec.paidAt = height
		rec.paidTo = norm[i].Target
		rec.payoutID = payoutID
		paidIndex.add(rec)
		emitAmount("BountyPaid", rec.amount,
			"id", strconv.FormatInt(rec.id, 10),
			"payout", strconv.FormatInt(payoutID, 10),
			"target", rec.paidTo.String(),
		)
	}
	chain.Emit("PayoutExecuted",
		"id", strconv.FormatInt(payoutID, 10),
		"height", strconv.FormatInt(height, 10),
		"count", strconv.Itoa(len(recs)),
	)
	return nil
}

// NewPayoutProposal builds a GovDAO proposal that, when executed, performs a
// payout only if the passed records still exactly match the moderator-written
// bounty records. On any mismatch the executor returns an error and no state
// or coins move.
//
// The description renders each recipient through r/sys/users when registered,
// otherwise using the stored recipient name. This proposal executes only while
// the realm's owner authority is still gno.land/r/gov/dao; after ownership is
// transferred elsewhere, GovDAO is no longer authorized to execute it.
func NewPayoutProposal(cur realm, records []bt.Record) dao.ProposalRequest {
	// Validate now for early feedback and build an owned snapshot so the
	// proposal never aliases the caller's slice.
	recs, norm, _, err := checkPayoutRecords(records)
	if err != nil {
		panic(err.Error())
	}
	var desc strings.Builder
	desc.WriteString("Approve the following security bounty payments:\n\n")
	for i, r := range norm {
		rec := recs[i]
		desc.WriteString("- Bounty #")
		desc.WriteString(strconv.FormatInt(r.ID, 10))
		desc.WriteString(": ")
		desc.WriteString(sanitize.InlineCode(r.Amount.String()))
		desc.WriteString(" to ")
		desc.WriteString(sanitize.InlineCode(r.Target.String()))
		desc.WriteString(" (recipient: ")
		desc.WriteString(recipientDisplay(rec))
		desc.WriteString(")\n")
	}
	desc.WriteString("\nAt execution, every ID must still be unpaid with the exact target address and full coin amount shown. A missing bounty, mismatch or conflicting username binding cancels the entire batch. Names are shown for context; editing a name or other descriptive field alone does not cancel payment.")

	cb := func(cur realm) error {
		return payoutDispatch(0, cur, norm)
	}
	e := dao.NewSimpleExecutor(0, cur, cb, "Security bounty payout")
	return dao.NewProposalRequest("Pay Security Bounties", desc.String(), e)
}
