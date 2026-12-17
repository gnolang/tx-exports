package security_bounties

import (
	bt "gno.land/p/howl/security_bounties/v1"
)

// BountyCount returns the number of live bounty records, forwarding to the
// active upgrade implementation when set.
func BountyCount() int64 {
	if upgraded != nil {
		return upgraded.BountyCount()
	}
	return int64(bounties.Size())
}

// GetBounty returns a copied snapshot of bounty id and reports whether it
// exists. It forwards to the active upgrade implementation when set.
func GetBounty(id int64) (bt.Bounty, bool) {
	if upgraded != nil {
		return upgraded.GetBounty(id)
	}
	rec := getBountyRec(id)
	if rec == nil {
		return bt.Bounty{}, false
	}
	return toBounty(rec), true
}

// ListBounties returns copied bounty snapshots starting at offset, using the
// v1 listing limit. It forwards to the active upgrade implementation when set.
func ListBounties(offset, count int) []bt.Bounty {
	if upgraded != nil {
		return upgraded.ListBounties(offset, count)
	}
	if offset < 0 {
		offset = 0
	}
	if count <= 0 {
		return []bt.Bounty{}
	}
	if count > maxListLimit {
		count = maxListLimit
	}
	total := bounties.Size()
	if offset >= total {
		return []bt.Bounty{}
	}
	if offset+count > total {
		count = total - offset
	}
	out := make([]bt.Bounty, 0, count)
	bounties.IterateByOffset(offset, count, func(_ string, v any) bool {
		rec, _ := v.(*bountyRecord)
		if rec != nil {
			out = append(out, toBounty(rec))
		}
		return false
	})
	return out
}

// PayoutCount returns the number of payout batches, forwarding to the active
// upgrade implementation when set.
func PayoutCount() int64 {
	if upgraded != nil {
		return upgraded.PayoutCount()
	}
	return int64(payouts.Size())
}

// GetPayout returns a copied snapshot of payout batch id and reports whether
// it exists. It forwards to the active upgrade implementation when set.
func GetPayout(id int64) (bt.Payout, bool) {
	if upgraded != nil {
		return upgraded.GetPayout(id)
	}
	rec := getPayoutRec(id)
	if rec == nil {
		return bt.Payout{}, false
	}
	return toPayout(rec), true
}

// ListPayouts returns copied payout snapshots starting at offset, using the
// v1 listing limit. It forwards to the active upgrade implementation when set.
func ListPayouts(offset, count int) []bt.Payout {
	if upgraded != nil {
		return upgraded.ListPayouts(offset, count)
	}
	if offset < 0 {
		offset = 0
	}
	if count <= 0 {
		return []bt.Payout{}
	}
	if count > maxListLimit {
		count = maxListLimit
	}
	total := payouts.Size()
	if offset >= total {
		return []bt.Payout{}
	}
	if offset+count > total {
		count = total - offset
	}
	out := make([]bt.Payout, 0, count)
	payouts.IterateByOffset(offset, count, func(_ string, v any) bool {
		rec, _ := v.(*payoutRecord)
		if rec != nil {
			out = append(out, toPayout(rec))
		}
		return false
	})
	return out
}

// ModeratorCount returns the number of configured moderators, forwarding to
// the active upgrade implementation when set.
func ModeratorCount() int64 {
	if upgraded != nil {
		return upgraded.ModeratorCount()
	}
	return int64(moderators.Size())
}

// GetModerators returns configured moderator addresses, forwarding to the
// active upgrade implementation when set.
func GetModerators() []address {
	if upgraded != nil {
		return upgraded.GetModerators()
	}
	out := make([]address, 0, moderators.Size())
	moderators.IterateByOffset(0, moderators.Size(), func(addr address) bool {
		out = append(out, addr)
		return false
	})
	return out
}

// IsModerator reports whether addr is a configured moderator. The address is
// normalized to canonical lowercase Bech32 before lookup; the query forwards
// to the active upgrade implementation when set.
func IsModerator(addr address) bool {
	addr = canonicalAddress(addr)
	if addr == "" {
		return false
	}
	if upgraded != nil {
		return upgraded.IsModerator(addr)
	}
	return moderators.Has(addr)
}

// Outline returns the current program outline, forwarding to the active
// upgrade implementation when set.
func Outline() string {
	if upgraded != nil {
		return upgraded.Outline()
	}
	return outline
}

// Authority returns a human-readable description of the owner authority,
// forwarding to the active upgrade implementation when set.
func Authority() string {
	if upgraded != nil {
		return upgraded.Authority()
	}
	return auth.String()
}
