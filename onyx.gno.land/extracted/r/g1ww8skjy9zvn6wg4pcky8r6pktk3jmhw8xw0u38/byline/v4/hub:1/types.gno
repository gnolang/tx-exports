package hub

const (
	MaxDisplayNameLen  = 48
	MaxBioLen          = 280
	MaxLinks           = 8
	MaxLinkLabelLen    = 32
	MaxTitleLen        = 120
	MaxSummaryLen      = 240
	MaxBodyLen         = 24000
	MaxTags            = 4
	MaxTagLen          = 24
	MaxTipMsgLen       = 200
	MaxNoteLen         = 400
	MaxCoAuthorBps     = 5000 // Max 50% split to co-author
	ReferrerFeeBps     = 500  // 5% referral reward on paid edition collects
	DefaultCitationBps = 1000 // Default 10% royalty shared across cited articles
	MaxCitationBps     = 2000 // Max 20% royalty shared across cited articles
	MaxCollectBatch    = 10   // Max editions minted in a single CollectPostFor call
	BpsDenominator     = 10000
	DefaultDenom       = "ugnot"
)

// Link represents a verified external or gno.land link on a creator's hub.
type Link struct {
	Label string
	URL   string
}

// Revision records a hash-chained SHA-256 provenance snapshot of an article.
type Revision struct {
	Version       int
	Title         string
	Summary       string
	ContentHash   string
	ChainHash     string
	UpdatedHeight int64
	UpdatedUnix   int64
}

// Note is an edition-gated on-chain reader marginalia attached to an article.
type Note struct {
	ID            uint64
	PostID        uint64
	ParentNoteID  uint64
	Author        address
	AuthorHandle  string
	Quote         string
	Body          string
	CreatedHeight int64
	CreatedUnix   int64
}

// Membership records an active or past Creator Season Pass subscription.
type Membership struct {
	Handle       string
	Member       address
	MemberHandle string
	ExpiresUnix  int64
	PaidUgnot    int64
	JoinedUnix   int64
}

// Series groups ordered essays into a multi-part editorial series.
type Series struct {
	ID           uint64
	Slug         string
	Title        string
	Description  string
	AuthorAddr   address
	AuthorHandle string
	PostIDs      []uint64
	CreatedUnix  int64
}

// Profile is a creator's on-chain hub (Link-in-Bio + Tip Jar + Publishing identity).
type Profile struct {
	Handle              string
	Owner               address
	DisplayName         string
	Bio                 string
	Links               []Link
	CreatedHeight       int64
	CreatedUnix         int64
	PostIDs             []uint64
	TotalTipsUgnot         int64
	TotalSalesUgnot        int64
	TotalCitationsUgnot    int64
	TotalMembershipUgnot   int64
	TipCount               int
	EditionCount           int
	FollowerCount          int
	MemberCount            int
	PinnedPostID           uint64
	MembershipTitle        string
	MembershipPriceUgnot   int64
	MembershipDurationDays int64
}

// Post is an on-chain Markdown article with collectible editions, citation royalties,
// and hash-chained SHA-256 provenance.
type Post struct {
	ID                  uint64
	Slug                string
	AuthorHandle        string
	AuthorAddr          address
	Title               string
	Summary             string
	Body                string
	Tags                []string
	WordCount           int
	ReadingMinutes      int
	PriceUgnot          int64 // 0 = free open/limited collect
	MaxSupply           int64 // 0 = unlimited open edition
	MaxPerWallet        int64 // 0 = unlimited per wallet
	CollectUntilUnix    int64 // 0 = open forever
	CollectClosed       bool
	MemberFreeCollect   bool
	MintedCount         int64
	TotalEarnedUgnot    int64
	CitationEarnedUgnot int64
	CoAuthor            address
	CoAuthorBps         int64
	CitedPostIDs        []uint64
	CitationBps         int64
	CitedByPostIDs      []uint64
	CreatedHeight       int64
	CreatedUnix         int64
	Version             int
	ContentHash         string
	ChainHash           string
	CoverURL            string
	SeriesSlug          string
	PinnedNoteID        uint64
	Revisions           []Revision
	EditionIDs          []uint64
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
	ChainHash    string // Exact revision chain hash at mint time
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
