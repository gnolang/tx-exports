package astrolock_types

import (
	"errors"
	"strings"
	"unicode/utf8"
)

// AssetKind identifies what kind of asset is held inside an AstroLock vault entry.
type AssetKind string

const (
	AssetLPPosition AssetKind = "lp_nft" // Concentrated liquidity position NFT (e.g. GnoSwap GNFT)
	AssetGRC20      AssetKind = "grc20"  // Fungible GRC20 LP token or project token
	AssetCoin       AssetKind = "coin"   // Native Gno.land bank coin (e.g. ugnot)
)

// LockStatus represents the lifecycle state of a lock.
type LockStatus string

const (
	StatusLocked     LockStatus = "locked"     // Active timed lock; unlockAt > now
	StatusInfinite   LockStatus = "infinite"   // Permanently locked until owner triggers cooldown
	StatusCooldown   LockStatus = "cooldown"   // Infinite lock cooldown active; waiting for unlockAt
	StatusUnlockable LockStatus = "unlockable" // Unlock timestamp reached; ready to withdraw
	StatusWithdrawn  LockStatus = "withdrawn"  // Fully withdrawn by owner
)

// PositionMeta holds display metadata for a concentrated-liquidity DEX position NFT.
type PositionMeta struct {
	DEXName    string
	PoolName   string // e.g. "wugnot / GNS (0.3%)"
	PoolKey    string // e.g. "gno.land/r/gnoland/wugnot.wugnot:gno.land/r/gnoswap/gns.GNS:3000"
	Token0     string // e.g. "wugnot"
	Token1     string // e.g. "GNS"
	FeeTier    string // e.g. "0.3%"
	TickLower  int64
	TickUpper  int64
	Liquidity  string // integer string
	Unclaimed0 string // accrued fee token0 (e.g. "125000 wugnot")
	Unclaimed1 string // accrued fee token1 (e.g. "4500000 GNS")
	Burned     bool
}

// PositionAdapter bridges AstroLock to any GRC721-based DEX liquidity position realm
// (such as GnoSwap's r/gnoswap/gnft + r/gnoswap/position).
//
// Security model (Gno 0.9):
// State-mutating methods take `cur realm` as their first parameter so the locker realm
// invokes them via `cross(cur)` without ever leaking its own `cur` capability.
// Adapter implementations MUST verify `cur.Previous().Address() == lockerAddr` on all
// state-mutating calls.
type PositionAdapter interface {
	DEXName() string
	CollectionPath() string
	VaultAddress() address
	OwnerOf(tokenID string) (address, error)
	TransferIn(cur realm, from address, tokenID string) error
	TransferOut(cur realm, to address, tokenID string) error
	CollectFees(cur realm, tokenID string, recipient address) (string, error)
	PositionInfo(tokenID string) PositionMeta
}

var (
	ErrInvalidTitle       = errors.New("title too long or contains invalid characters")
	ErrInvalidDescription = errors.New("description too long")
	ErrInvalidAdapterID   = errors.New("adapter ID must be 2-32 chars of [a-z0-9_-]")
)

const (
	MaxTitleLen       = 80
	MaxDescriptionLen = 280
	MinCooldownSecs   = int64(3600)              // 1 hour minimum cooldown for infinite locks
	MaxCooldownSecs   = int64(365 * 86400)       // 365 days max cooldown
	MaxDurationSecs   = int64(100 * 365 * 86400) // 100 years sanity ceiling
)

// ValidateAdapterID validates a DEX adapter slug.
func ValidateAdapterID(id string) error {
	if len(id) < 2 || len(id) > 32 {
		return ErrInvalidAdapterID
	}
	for _, c := range id {
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		if !isLower && !isDigit && c != '-' && c != '_' {
			return ErrInvalidAdapterID
		}
	}
	return nil
}

// ValidateText sanitizes user-provided labels to prevent markdown/control abuse.
func ValidateText(title, description string) error {
	if len(title) > MaxTitleLen || !utf8.ValidString(title) {
		return ErrInvalidTitle
	}
	if len(description) > MaxDescriptionLen || !utf8.ValidString(description) {
		return ErrInvalidDescription
	}
	for _, r := range title {
		if (r < 32 && r != '\t') || r == 0x7f || (r >= 0x80 && r <= 0x9f) || r == 0x2028 || r == 0x2029 {
			return ErrInvalidTitle
		}
	}
	for _, r := range description {
		if (r < 32 && r != '\n' && r != '\r' && r != '\t') || r == 0x7f || (r >= 0x80 && r <= 0x9f) || r == 0x2028 || r == 0x2029 {
			return ErrInvalidDescription
		}
	}
	return nil
}

// TruncateTitle clamps s to at most MaxTitleLen bytes on a valid UTF-8 rune boundary.
func TruncateTitle(s string) string {
	if len(s) <= MaxTitleLen && utf8.ValidString(s) {
		return s
	}
	var b strings.Builder
	for _, r := range s {
		rl := utf8.RuneLen(r)
		if rl < 0 {
			continue
		}
		if b.Len()+rl > MaxTitleLen {
			break
		}
		b.WriteRune(r)
	}
	return b.String()
}

// EscapeJSON escapes a string for safe inclusion inside JSON quotes.
func EscapeJSON(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		case 0x2028:
			b.WriteString(`\u2028`)
		case 0x2029:
			b.WriteString(`\u2029`)
		default:
			if r < 0x20 || r == 0x7f || (r >= 0x80 && r <= 0x9f) || r == utf8.RuneError {
				continue
			}
			b.WriteRune(r)
		}
	}
	return b.String()
}
