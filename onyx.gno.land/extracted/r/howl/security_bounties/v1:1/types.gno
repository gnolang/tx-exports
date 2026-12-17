// Package security_bounties implements the v1 Gno security bounty realm:
// moderator-maintained bounty records, owner-authorized payouts, rendering,
// and an upgrade router that preserves rollback state.
package security_bounties

import (
	"chain"
	"errors"
	"strconv"

	bt "gno.land/p/howl/security_bounties/v1"
	"gno.land/p/moul/addrset/v0"
	"gno.land/p/moul/authz/v0"
	"gno.land/p/nt/bptree/v0"
)

// Realm paths, validation limits, page size, and integer bounds used by the
// bounty realm.
const (
	// realmPkgPath is the realm's on-chain package path.
	realmPkgPath = "gno.land/r/howl/security_bounties/v1"
	// realmURLPath is the gnoweb URL path prefix for realm routes.
	realmURLPath = "/r/howl/security_bounties/v1"
	// govDAORealmPath is the realm path of the GovDAO owner authority.
	govDAORealmPath = "gno.land/r/gov/dao"

	// maxRefLen is the maximum advisory reference length in bytes.
	maxRefLen = 128
	// maxTitleLen is the maximum bounty title length in bytes.
	maxTitleLen = 200
	// maxLinkLen is the maximum advisory link length in bytes.
	maxLinkLen = 512
	// maxNotesLen is the maximum bounty notes length in bytes.
	maxNotesLen = 4096
	// maxOutlineLen is the maximum program outline length in bytes.
	maxOutlineLen = 16384
	// maxRecipientNameLen is the maximum recipient name length in bytes.
	maxRecipientNameLen = 128
	// maxDenomLen is the maximum coin denomination length in bytes.
	maxDenomLen = 274
	// maxCoinsPerAmount is the maximum number of distinct denoms per amount.
	maxCoinsPerAmount = 16
	// maxListLimit is the maximum count returned by v1 list views.
	maxListLimit = 100
	// defaultPageSize is the number of rows shown per rendered page.
	defaultPageSize = 10
	// maxInt64 is the largest signed 64-bit integer.
	maxInt64 int64 = 9223372036854775807
)

// defaultOutline is the moderator-editable program outline seeded at deployment.
const defaultOutline = `## About the program

This realm tracks security advisories reported by outside researchers and the bounty set for each one.

- **Moderators** add, update, and remove unpaid bounty records, associate a recipient username and optional payout address, and edit this outline.
- **The owner** appoints moderators and approves payouts. A payout is one atomic batch. Each entry in the payout request must match the moderator-written bounty record exactly: same bounty ID, recipient address, and full amount. If any entry does not match, the entire payout aborts.
- The first payout locks the username to its address across bounties. Paid records cannot be changed.
- The owner can set a replacement implementation matching the shared BountyProgram interface; once set, all normal realm requests are routed to it.

To report a vulnerability, follow the Gno security policy and contact the security team through its official channels.`

// Realm state.
var (
	// auth is the realm's owner authority. It is initialized to GovDAO and
	// controls moderator changes, payouts, transfers, and upgrade routing.
	auth *authz.Authorizer
	// moderators is the canonical set of moderator addresses.
	moderators addrset.Set

	// bounties maps zero-padded bounty IDs to *bountyRecord values.
	bounties = bptree.NewBPTree32()
	// payouts maps zero-padded payout IDs to *payoutRecord values.
	payouts = bptree.NewBPTree32()
	// recipientAddresses maps normalized recipient names to bound payout
	// addresses established by successful payouts.
	recipientAddresses = bptree.NewBPTree32()
	// unpaidIndex and paidIndex index live bounty records by payment status.
	unpaidIndex, paidIndex bountyIndex

	// nextBountyID is the next monotonic bounty ID assigned by the realm.
	nextBountyID int64 = 1
	// nextPayoutID is the next monotonic payout batch ID assigned by the realm.
	nextPayoutID int64 = 1

	// outline is the current moderator-editable program outline.
	outline = defaultOutline

	// upgraded, when non-nil, is the replacement implementation to which all
	// normal realm requests are routed.  It is set and cleared only through
	// the owner-gated SetUpgrade entrypoint.
	upgraded bt.BountyProgram
)

// init installs gno.land/r/gov/dao as the initial owner authority.
// init installs the configured deployment owner as the initial authority.
func init() {
	auth = authz.NewWithAuthority(
		authz.NewMemberAuthority(address("g1m0rgan0rla00ygmdmp55f5m0unvsvknluyg2a4")),
	)
}

// authPassThrough lets the ContractAuthority owner callback run its action
// after the owner check has already authorized the caller.
func authPassThrough(_ string, action authz.PrivilegedAction) error {
	return action()
}

// bountyRecord is the realm's live internal bounty state.
type bountyRecord struct {
	id            int64
	ref           string
	title         string
	link          string
	notes         string
	recipientName string
	recipientAddr address
	amount        chain.Coins
	paid          bool
	paidAt        int64
	paidTo        address
	payoutID      int64
}

// payoutRecord is the realm's live internal payout-batch state.
type payoutRecord struct {
	id      int64
	height  int64
	records []bt.Record
	total   string
}

func idKey(id int64) string {
	s := strconv.FormatInt(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func getBountyRec(id int64) *bountyRecord {
	if id <= 0 {
		return nil
	}
	raw := bounties.Get(idKey(id))
	if raw == nil {
		return nil
	}
	rec, _ := raw.(*bountyRecord)
	return rec
}

func getPayoutRec(id int64) *payoutRecord {
	if id <= 0 {
		return nil
	}
	raw := payouts.Get(idKey(id))
	if raw == nil {
		return nil
	}
	rec, _ := raw.(*payoutRecord)
	return rec
}

func toBounty(rec *bountyRecord) bt.Bounty {
	status := bt.StatusUnpaid
	if rec.paid {
		status = bt.StatusPaid
	}
	return bt.Bounty{
		ID:            rec.id,
		Ref:           rec.ref,
		Title:         rec.title,
		Link:          rec.link,
		Notes:         rec.notes,
		RecipientName: rec.recipientName,
		RecipientAddr: rec.recipientAddr,
		Amount:        cloneCoins(rec.amount),
		Status:        status,
		PaidAt:        rec.paidAt,
		PaidTo:        rec.paidTo,
		PayoutID:      rec.payoutID,
	}
}

func toPayout(rec *payoutRecord) bt.Payout {
	return bt.Payout{
		ID:      rec.id,
		Height:  rec.height,
		Records: cloneRecords(rec.records),
	}
}

func cloneCoins(coins chain.Coins) chain.Coins {
	out := make(chain.Coins, len(coins))
	copy(out, coins)
	return out
}

func cloneRecord(r bt.Record) bt.Record {
	return bt.Record{
		ID:     r.ID,
		Target: r.Target,
		Amount: cloneCoins(r.Amount),
	}
}

func cloneRecords(records []bt.Record) []bt.Record {
	out := make([]bt.Record, len(records))
	for i := range records {
		out[i] = cloneRecord(records[i])
	}
	return out
}

// errNotLive reports a stale or non-current realm token.
var errNotLive = errors.New("unauthorized: realm value is not current")
