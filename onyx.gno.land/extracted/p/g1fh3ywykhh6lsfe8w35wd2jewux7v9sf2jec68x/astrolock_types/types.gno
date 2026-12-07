package astrolock_types

import (
	"errors"
	"strings"
)

type AssetKind string

const (
	AssetLPPosition AssetKind = "lp_nft"
	AssetGRC20      AssetKind = "grc20"
	AssetCoin       AssetKind = "coin"
)

type LockStatus string

const (
	StatusLocked     LockStatus = "locked"
	StatusInfinite   LockStatus = "infinite"
	StatusCooldown   LockStatus = "cooldown"
	StatusUnlockable LockStatus = "unlockable"
	StatusWithdrawn  LockStatus = "withdrawn"
)

type PositionMeta struct {
	DEXName    string
	PoolName   string
	PoolKey    string
	Token0     string
	Token1     string
	FeeTier    string
	TickLower  int64
	TickUpper  int64
	Liquidity  string
	Unclaimed0 string
	Unclaimed1 string
}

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
	MinCooldownSecs   = int64(3600)
	MaxCooldownSecs   = int64(365 * 86400)
	MaxDurationSecs   = int64(100 * 365 * 86400)
)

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

func ValidateText(title, description string) error {
	if len(title) > MaxTitleLen {
		return ErrInvalidTitle
	}
	if len(description) > MaxDescriptionLen {
		return ErrInvalidDescription
	}
	for _, r := range title {
		if r < 32 && r != '\t' {
			return ErrInvalidTitle
		}
	}
	for _, r := range description {
		if r < 32 && r != '\n' && r != '\r' && r != '\t' {
			return ErrInvalidDescription
		}
	}
	return nil
}

func EscapeJSON(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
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
		default:
			if c < 0x20 {
				continue
			}
			b.WriteByte(c)
		}
	}
	return b.String()
}
