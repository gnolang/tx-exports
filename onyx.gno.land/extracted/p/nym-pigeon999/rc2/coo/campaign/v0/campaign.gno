package campaign

import (
	"strconv"
	"strings"
	"unicode/utf8"

	"gno.land/p/nym-pigeon999/rc2/coo/fault/v0"
)

// Campaign bounds.
const (
	// MaxLinksPerCampaign bounds MaxClaims (gifts of one campaign).
	MaxLinksPerCampaign int64 = 10_000
	// MaxLinksPerCall bounds the entries of one AddLinks call.
	MaxLinksPerCall = 200
	// MaxTitleLength bounds a title, in bytes.
	MaxTitleLength = 80
	// MaxOptionsLength bounds the client options, in bytes.
	MaxOptionsLength = 64
	// MaxAssetLength bounds an asset key, in bytes.
	MaxAssetLength = 128
	// MinClaimWindowSeconds is the shortest claim window.
	MinClaimWindowSeconds int64 = 60
	// MaxClaimWindowSeconds is the longest claim window (366 days).
	MaxClaimWindowSeconds int64 = 366 * 24 * 3600
	// MaxSequence bounds the links a campaign registers over its lifetime, revoked ones included:
	// sequence numbers are stored as 6 hex chars.
	// Storage bounds it far lower (see maxBucketKeys in gno.land/p/nym-pigeon999/rc2/coo/v0).
	MaxSequence int64 = 1<<24 - 1
	// DefaultCardLength is the default message card size:
	// 400 base64url chars = 300 bytes (nonce 12 + tag 16 + length 2 + 270 bytes of message).
	DefaultCardLength = 400
	// MinCardLength is the shortest message card when cards are on:
	// 40 base64url chars = 30 bytes, the nonce (12), tag (16) and length (2) of an empty message.
	MinCardLength = 40
	// MaxCardLength bounds the message card size.
	MaxCardLength = 4096
	// MaxClaimFee bounds the claim fee (ugnot): 1 GNOT.
	MaxClaimFee int64 = 1_000_000
	// ClaimWindowSeconds is the window the shared-claim limit counts in (one hour).
	ClaimWindowSeconds int64 = 3600
)

// NativeDenom is the native coin.
// Service fees are paid in it; gifts may be the native coin or a GRC20 token registered in grc20reg.
const NativeDenom = "ugnot"

// int64 bounds, for the overflow checks.
const (
	maxInt64 int64 = 1<<63 - 1
	minInt64 int64 = -1 << 63
)

// Mode is how a campaign's pot is split between its links.
type Mode string

const (
	// ModeFixed: every link pays AmountPerClaim (Pot / MaxClaims).
	ModeFixed Mode = "fixed"
	// ModeSealed: each link carries its own sealed amount, chosen by the creator when registering it
	// ("red envelope"); they sum to at most Pot.
	ModeSealed Mode = "sealed"
	// ModeShared: one public link (QR) that up to MaxClaims different recipients may each claim once,
	// submitted only by the gatekeeper.
	ModeShared Mode = "shared"
)

// String returns the mode name.
func (m Mode) String() string {
	return string(m)
}

// Status is a campaign's derived state.
type Status string

// Campaign statuses.
const (
	StatusActive  Status = "active"
	StatusPaused  Status = "paused"
	StatusExpired Status = "expired"
	StatusClosed  Status = "closed"
)

// String returns the status name.
func (s Status) String() string {
	return string(s)
}

// Campaign is a pot of gifts unlocked by links.
// Each link carries an ed25519 secret key whose public key the creator registered.
//
// GiftReserve (in Asset units) holds the unclaimed gifts,
// and FeeReserve (ugnot) the claim fees not paid yet:
// each claim submitted by a keeper pays it ClaimFee, and Close refunds the rest.
//
// The rules and transitions of a live campaign are in rules.gno,
// so that the frequent calls (claims, links, top-ups) only run code of that file.
//
// Fields are exported for reading only (views, events, storage keys):
// every change goes through a method of this package,
// which keeps the counters and the reserve consistent.
// Getters instead would add a method per field to the type, which GnoVM loads on every transaction.
type Campaign struct {
	ID         uint64
	Creator    address
	Title      string
	Asset      string // NativeDenom or a grc20reg key ("<realm path>.<SYMBOL>")
	Mode       Mode
	Options    string  // client flags (e.g. "pin"), not interpreted here
	Gatekeeper address // ModeShared only

	Pot            int64 // gifts deposited so far, in Asset units
	AmountPerClaim int64 // fixed and shared modes; 0 in sealed mode
	MaxClaims      int64
	// CardLength is the size of each message card (and of each shared-mode claim slot),
	// fixed at creation.
	// 0 means no cards.
	CardLength int
	// ShardDepth is a storage layout setting: how many leading hex chars of a public key
	// pick its link bucket (0: one bucket), and whether claimants are spread over sets (> 0).
	// Only the storage package sets it.
	ShardDepth int

	LinkCount    int64 // registered keys, revoked ones included
	RevokedCount int64

	ClaimedCount  int64
	ClaimedAmount int64
	GiftReserve   int64
	RefundedGift  int64

	// ClaimFee is the ugnot paid to the keeper that submits a claim, fixed at creation.
	// The creator deposits it for every gift; FeeReserve holds what is not paid yet
	// (a claim submitted by an account without the keeper role pays none),
	// and Close refunds it (RefundedFee).
	ClaimFee    int64
	FeeReserve  int64
	RefundedFee int64

	// WindowStart and WindowClaims count a shared campaign's claims
	// in the current ClaimWindowSeconds window (see CheckClaimWindow).
	WindowStart  int64
	WindowClaims int64

	CreatedAt int64
	ClaimEnd  int64
	Paused    bool
	Closed    bool
	ClosedAt  int64
	Purged    bool // link storage deleted after close (deposit refunded to the purger)
}

// Params are the creator's choices for a new campaign.
type Params struct {
	Creator    address
	Title      string // trimmed by New
	Asset      string
	Mode       string
	Options    string
	Gatekeeper address
	Pot        int64
	MaxClaims  int64
	ClaimEnd   int64
	CardLength int
	ClaimFee   int64 // ugnot per claim, 0..MaxClaimFee
}

// New validates params at unix time now and returns an unsaved campaign (ID 0; the store assigns it).
func New(params Params, now int64) (*Campaign, error) {
	created := &Campaign{
		Creator:     params.Creator,
		Title:       strings.TrimSpace(params.Title),
		Asset:       params.Asset,
		Mode:        Mode(params.Mode),
		Options:     params.Options,
		Gatekeeper:  params.Gatekeeper,
		Pot:         params.Pot,
		MaxClaims:   params.MaxClaims,
		CardLength:  params.CardLength,
		ClaimFee:    params.ClaimFee,
		GiftReserve: params.Pot,
		CreatedAt:   now,
		ClaimEnd:    params.ClaimEnd,
	}

	if err := created.checkNew(now); err != nil {
		return nil, err
	}

	// Fixed and shared modes split the pot evenly (checked by checkMode).
	if created.Mode != ModeSealed {
		created.AmountPerClaim = created.Pot / created.MaxClaims
	}

	created.FeeReserve = created.ClaimFees(created.MaxClaims)

	return created, nil
}

// checkNew validates a campaign built by New at now, in the order the errors are reported.
func (c *Campaign) checkNew(now int64) error {
	if err := ValidateAddress(c.Creator, "creator"); err != nil {
		return err
	}

	if err := c.checkTitle(); err != nil {
		return err
	}

	if err := ValidateAssetKey(c.Asset); err != nil {
		return err
	}

	if err := c.checkOptions(); err != nil {
		return err
	}

	if c.MaxClaims <= 0 || c.MaxClaims > MaxLinksPerCampaign {
		return fault.InvalidArgument("maxClaims must be between 1 and " +
			strconv.FormatInt(MaxLinksPerCampaign, 10))
	}

	if c.Pot <= 0 {
		return fault.InvalidArgument("pot must be positive")
	}

	if err := c.checkClaimEnd(c.ClaimEnd, now, "claimEnd"); err != nil {
		return err
	}

	if err := ValidateCardLength(c.CardLength); err != nil {
		return err
	}

	if err := ValidateClaimFee(c.ClaimFee); err != nil {
		return err
	}

	return c.checkMode()
}

// checkTitle checks the trimmed title: 1..MaxTitleLength bytes of UTF-8 without control characters
// (C0, DEL or C1) or bidirectional embedding, override and isolate characters,
// which could make a title read differently from what it is.
func (c *Campaign) checkTitle() error {
	if c.Title == "" || len(c.Title) > MaxTitleLength {
		return fault.InvalidArgument("title must be 1.." + strconv.Itoa(MaxTitleLength) + " bytes")
	}

	if !utf8.ValidString(c.Title) {
		return fault.InvalidArgument("title must be valid UTF-8")
	}

	for _, character := range c.Title {
		if character < ' ' || (character >= 0x7f && character <= 0x9f) {
			return fault.InvalidArgument("title must not contain control characters")
		}

		if isBidiControl(character) {
			return fault.InvalidArgument("title must not contain bidirectional control characters")
		}
	}

	return nil
}

// isBidiControl reports whether character is a bidirectional embedding or override (U+202A..U+202E)
// or isolate (U+2066..U+2069) character.
func isBidiControl(character rune) bool {
	return (character >= 0x202a && character <= 0x202e) || (character >= 0x2066 && character <= 0x2069)
}

// checkOptions checks the opaque client flags: at most MaxOptionsLength chars of a-z 0-9 , = -.
func (c *Campaign) checkOptions() error {
	if len(c.Options) > MaxOptionsLength {
		return fault.InvalidArgument("options must be at most " + strconv.Itoa(MaxOptionsLength) + " chars")
	}

	for index := 0; index < len(c.Options); index++ {
		character := c.Options[index]
		isLetter := character >= 'a' && character <= 'z'
		isDigit := character >= '0' && character <= '9'

		if !isLetter && !isDigit && character != ',' && character != '=' && character != '-' {
			return fault.InvalidArgument("options may only contain a-z 0-9 , = -")
		}
	}

	return nil
}

// checkMode checks the mode, how it splits the pot and the gatekeeper:
// fixed and shared modes split the pot evenly, sealed mode needs at least 1 per link,
// and only shared mode has a (required) gatekeeper.
// MaxClaims must be positive.
func (c *Campaign) checkMode() error {
	switch c.Mode {
	case ModeFixed, ModeShared:
		if c.Pot%c.MaxClaims != 0 {
			return fault.InvalidArgument("pot must be a multiple of maxClaims in " + c.Mode.String() + " mode")
		}
	case ModeSealed:
		if c.Pot < c.MaxClaims {
			return fault.InvalidArgument("pot must be at least 1 per link in sealed mode")
		}
	default:
		return fault.InvalidArgument("mode must be fixed, sealed or shared")
	}

	if c.Mode == ModeShared {
		if !c.Gatekeeper.IsValid() {
			return fault.InvalidArgument("shared mode needs a gatekeeper (keeper) address")
		}

		return ValidateAddress(c.Gatekeeper, "gatekeeper")
	}

	if c.Gatekeeper != "" {
		return fault.InvalidArgument("gatekeeper is only used in shared mode")
	}

	return nil
}

// Status derives the campaign status at unix time now:
// closed, else expired from ClaimEnd on, else paused or active.
func (c *Campaign) Status(now int64) Status {
	switch {
	case c.Closed:
		return StatusClosed
	case now >= c.ClaimEnd:
		return StatusExpired
	case c.Paused:
		return StatusPaused
	default:
		return StatusActive
	}
}

// ValidateCardLength checks a message card size: 0 (no cards) or MinCardLength..MaxCardLength.
// A card shorter than MinCardLength cannot hold even an empty sealed message.
func ValidateCardLength(length int) error {
	if length != 0 && (length < MinCardLength || length > MaxCardLength) {
		return fault.InvalidArgument("card length must be 0 or " + strconv.Itoa(MinCardLength) + ".." +
			strconv.Itoa(MaxCardLength))
	}

	return nil
}
