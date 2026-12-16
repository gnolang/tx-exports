package almanacdb2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanactypes"
)

// Closed series are tracked in the journal under X/<id> so the shared
// almanactypes Series struct needs no new field.
func closedKey(id string) string { return "X/" + id }

func isClosed(id string) bool {
	return journal.Get(closedKey(id)) != nil
}

// IsClosed reports whether a series has been closed by its creator.
func IsClosed(id string) bool { return isClosed(id) }

// CloseSeries ends a series and refunds its remaining reserve
// (Paid - Claimed, which includes the unspent registration deposit) to
// the Creator, so series funds are never locked forever. Only the
// Creator may close. After closing, Submit panics but all canonical
// readings stay readable forever (GetCanonical/GetLatest/Corrections),
// and the slug can never be re-registered (the series record remains).
// The refund is exactly the series liability, never derived from the
// realm balance, so unsolicited sends (surplus) and other series'
// reserves are untouched. Returns the refunded amount.
func CloseSeries(cur realm, id string) int64 {
	if !cur.Previous().IsUserCall() {
		panic("almanac: CloseSeries requires a direct user call")
	}
	if !unsafe.OriginSend().IsZero() {
		panic("almanac: CloseSeries accepts no attached coins")
	}
	s, ok := getSeries(id)
	if !ok {
		panic("almanac: unknown series")
	}
	if cur.Previous().Address() != s.Creator {
		panic("almanac: only the series creator may close it")
	}
	if isClosed(id) {
		panic("almanac: series already closed")
	}
	refund := s.Paid - s.Claimed
	if refund < 0 {
		panic("almanac: corrupt series accounting")
	}
	journal.Set(closedKey(id), true)
	s.Claimed = s.Paid
	totalClaimed += refund
	saveSeries(s)
	if refund > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), s.Creator,
			chain.NewCoins(chain.NewCoin(almanactypes_v1.DenomUgnot, refund)))
	}
	return refund
}
