package hub

const (
	MaxHandleLen      = 24
	MinHandleLen      = 3
	MaxDisplayNameLen = 48
	MaxBioLen         = 280
	MaxLinks          = 8
	MaxLinkLabelLen   = 32
	MaxLinkURLLen     = 200
	MaxTitleLen       = 120
	MaxSlugLen        = 64
	MaxSummaryLen     = 240
	MaxBodyLen        = 24000
	MaxTags           = 4
	MaxTagLen         = 24
	MaxTipMsgLen      = 200
	MaxCoAuthorBps    = 5000 // Max 50% split to co-author
	ReferrerFeeBps    = 500  // 5% referral reward on paid edition collects
	BpsDenominator    = 10000
	DefaultDenom      = "ugnot"
)

// Link represents a verified external or gno.land link on a creator's hub.
type Link struct {
	Label string
	URL   string
}

// Profile is a creator's on-chain hub (Link-in-Bio + Tip Jar + Publishing identity).
type Profile struct {
	Handle          string
	Owner           address
	DisplayName     string
	Bio             string
	Links           []Link
	CreatedHeight   int64
	CreatedUnix     int64
	PostIDs         []uint64
	TotalTipsUgnot  int64
	TotalSalesUgnot int64
	TipCount        int
	EditionCount    int
}

// Post is an on-chain Markdown article with collectible edition settings.
type Post struct {
	ID               uint64
	Slug             string
	AuthorHandle     string
	AuthorAddr       address
	Title            string
	Summary          string
	Body             string
	Tags             []string
	PriceUgnot       int64 // 0 = free open/limited collect
	MaxSupply        int64 // 0 = unlimited open edition
	MintedCount      int64
	TotalEarnedUgnot int64
	CoAuthor         address
	CoAuthorBps      int64
	CreatedHeight    int64
	CreatedUnix      int64
	EditionIDs       []uint64
}

// Edition is an on-chain collectible receipt for a collected article.
type Edition struct {
	TokenID      uint64
	PostID       uint64
	Serial       int64
	Collector    address
	PaidUgnot    int64
	Referrer     address
	MintedHeight int64
	MintedUnix   int64
}

// Tip is a direct GNOT tip left on a creator's supporter wall.
type Tip struct {
	ID            uint64
	CreatorHandle string
	Sender        address
	AmountUgnot   int64
	Message       string
	CreatedHeight int64
	CreatedUnix   int64
}
