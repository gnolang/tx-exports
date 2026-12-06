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

// Revision records an immutable SHA-256 provenance snapshot of an article.
type Revision struct {
	Version       int
	ContentHash   string
	UpdatedHeight int64
	UpdatedUnix   int64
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

// Post is an on-chain Markdown article with collectible edition settings and revision provenance.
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
	Version          int
	ContentHash      string
	Revisions        []Revision
	EditionIDs       []uint64
}

// Edition is a transferable GRC721 collectible receipt for an article.
type Edition struct {
	TokenID      uint64
	PostID       uint64
	Serial       int64
	Minter       address // Original collector
	Collector    address // Current GRC721 owner
	PaidUgnot    int64
	Referrer     address
	Version      int    // Article revision number at mint time
	ContentHash  string // Exact SHA-256 hash of article at mint time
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
