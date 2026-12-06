package lutebox

// Royalty parameters: every generation passes UpstreamPercent of what it
// receives to the song it remixed, for at most MaxRoyaltyDepth generations.
const (
	UpstreamPercent = 25
	MaxRoyaltyDepth = 8
)

// Share is one payout of a tip.
type Share struct {
	SongID uint64
	To     address
	Amount int64
}

// Royalties computes how a tip of amount ugnot on song id is split along
// its lineage. The tipped song's composer keeps (100-UpstreamPercent)% and
// forwards the rest to the parent, which applies the same rule, and so on.
// The oldest reachable ancestor keeps everything that reaches it. Integer
// division rounds in favour of the nearer composer, and the shares always
// add up to exactly amount.
//
// Example, 1 GNOT tipped on a remix of a remix:
//
//	remix-of-remix composer  750_000
//	remix composer           187_500
//	original composer         62_500
func Royalties(id uint64, amount int64) []Share {
	if amount <= 0 {
		return nil
	}
	var out []Share
	s := mustGet(id)
	remaining := amount
	for depth := 0; ; depth++ {
		if s.Parent == 0 || depth == MaxRoyaltyDepth {
			out = append(out, Share{s.ID, s.Composer, remaining})
			return out
		}
		up := remaining * UpstreamPercent / 100
		if up == 0 {
			out = append(out, Share{s.ID, s.Composer, remaining})
			return out
		}
		out = append(out, Share{s.ID, s.Composer, remaining - up})
		remaining = up
		s = mustGet(s.Parent)
	}
}
