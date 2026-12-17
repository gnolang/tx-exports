// Package croftkit is the pure, stateless library behind Croft pages and widgets.
// It defines the Widget contract, Croftfile parser/formatter, output sanitization
// helpers, themes, and the pure core widgets (bio, links).
package croftkit

import (
	"errors"
	"strings"
)

// Trust tier constants for widget kinds.
const (
	TierCore      = "core"
	TierVerified  = "verified"
	TierCommunity = "community"
)

// Byte budgets per trust tier (Blueprint §8.2).
const (
	BudgetCore      = 4096 // 4 KB
	BudgetVerified  = 2048 // 2 KB
	BudgetCommunity = 1024 // 1 KB
)

// MaxPageIDBytes bounds a page scope identifier passed to stateful widgets.
const MaxPageIDBytes = 84

// Button and card style constants.
const (
	ButtonStyleFilled  = "filled"
	ButtonStyleOutline = "outline"
	DefaultButtonStyle = ButtonStyleFilled

	CardStyleCards   = "cards"
	CardStyleCompact = "compact"
	DefaultCardStyle = CardStyleCards

	WidgetEmojisOff     = "off"
	WidgetEmojisOn      = "on"
	DefaultWidgetEmojis = WidgetEmojisOff
)

// IsValidButtonStyle reports whether s is a supported button style.
func IsValidButtonStyle(s string) bool {
	return s == ButtonStyleFilled || s == ButtonStyleOutline
}

// IsValidCardStyle reports whether s is a supported card density style.
func IsValidCardStyle(s string) bool {
	return s == CardStyleCards || s == CardStyleCompact
}

// IsValidWidgetEmojis reports whether s is a supported widget emoji setting.
func IsValidWidgetEmojis(s string) bool {
	return s == WidgetEmojisOff || s == WidgetEmojisOn
}

// ShowWidgetEmojis reports whether decorative widget emojis are enabled for ctx.
func ShowWidgetEmojis(ctx RenderCtx) bool {
	return ctx.WidgetEmojis == WidgetEmojisOn
}

// EmojiPrefix returns emoji + " " when widget emojis are enabled, or "" when off.
func EmojiPrefix(ctx RenderCtx, emoji string) string {
	if ShowWidgetEmojis(ctx) {
		return emoji + " "
	}
	return ""
}

const (
	AccentGreen   = "green"   // gnoweb "success" (#60AB96 / #226C57)
	AccentBlue    = "blue"    // gnoweb "info" (#49AFEB / #3E96C9)
	AccentAmber   = "amber"   // gnoweb "warning" (#FACC32 / #FBBF24)
	AccentCoral   = "coral"   // gnoweb "caution" (#EB6C49 / #C95C3E)
	AccentPurple  = "purple"  // gnoweb "tip" (#7F49EB / #6C3EC9)
	AccentNeutral = "neutral" // gnoweb default monochrome
	DefaultAccent = AccentGreen
)

// IsValidAccent reports whether s is one of the gnoweb-supported Croft accent palettes.
func IsValidAccent(s string) bool {
	switch s {
	case AccentGreen, AccentBlue, AccentAmber, AccentCoral, AccentPurple, AccentNeutral:
		return true
	default:
		return false
	}
}

// AccentToGnowebVariant maps a Croft accent name to its native gnoweb <gno-button> variant.
func AccentToGnowebVariant(accent string) string {
	switch accent {
	case AccentGreen:
		return "success"
	case AccentBlue:
		return "info"
	case AccentAmber:
		return "warning"
	case AccentCoral:
		return "caution"
	case AccentPurple:
		return "tip"
	case AccentNeutral:
		return ""
	default:
		return "success"
	}
}

// AccentButtonVariant returns the gnoweb <gno-button> variant combining buttonStyle and accent.
func AccentButtonVariant(buttonStyle, accent string) string {
	v := AccentToGnowebVariant(accent)
	if buttonStyle == ButtonStyleOutline {
		if v == "" {
			return "outline"
		}
		return v + " outline"
	}
	return v
}

// PrimaryButtonVariant returns the gnoweb <gno-button> variant for primary actions.
func PrimaryButtonVariant(buttonStyle string) string {
	return AccentButtonVariant(buttonStyle, DefaultAccent)
}

// RenderCtx is passed by value to every Widget.Render call.
// Widgets receive plain data only — never a realm handle or host state pointer.
type RenderCtx struct {
	Owner       address // page owner address
	PageID      string  // page scope within owner ("" for default/Mode B standalone, or page handle/slug)
	Handle      string  // page handle (namespace, address alias, or "<handle>/<slug>")
	PageType    string  // portfolio | project | event | community | campaign
	Cfg         string  // slot config (length-checked by host)
	Theme       string  // page theme name (ember | oak | moss)
	ButtonStyle string  // filled | outline
	Accent      string  // green | blue | amber | coral | purple | neutral
	LinkColor   string  // optional link color override (defaults to Accent)
	CardStyle    string  // cards | compact
	WidgetEmojis string  // off | on
	GoalReached bool    // true when a page's campaign/tipjar funding goal has been met
	AvatarURL   string  // optional resolved https:// avatar URL for the page/owner
	AuthorName    string                                      // optional display name for the page owner
	LookupProfile func(addr address) (displayName, avatarURL string) // optional host profile resolver (zero import cycles)
	PagePath    string  // e.g. "gno.land/r/nym-croft001/croft/v1:alice"
}

// ScopeKey returns the canonical storage key for a stateful widget scoped to
// (owner, pageID). An empty pageID maps directly to owner.String() so Mode B
// standalone realms work without extra configuration.
func ScopeKey(owner address, pageID string) string {
	p := strings.TrimSpace(pageID)
	if p == "" {
		return owner.String()
	}
	return owner.String() + ":" + p
}

// ValidatePageID checks that a pageID is either empty (default scope) or a
// valid page handle/slug (lowercase ASCII, digits, '-', '_', '/', <= 84 bytes).
func ValidatePageID(pageID string) error {
	p := strings.TrimSpace(pageID)
	if p == "" {
		return nil
	}
	if len(p) > MaxPageIDBytes {
		return errors.New("pageID exceeds max length")
	}
	for i := 0; i < len(p); i++ {
		c := p[i]
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		if !isLower && !isDigit && c != '-' && c != '_' && c != '/' {
			return errors.New("pageID may contain only lowercase letters, digits, '-', '_', '/'")
		}
	}
	return nil
}

// Budget bounds the rendered output size of a single widget slot.
type Budget struct {
	MaxBytes int
}

// BudgetForTier returns the output byte budget for a widget trust tier.
// Unknown tiers fail closed to the community budget.
func BudgetForTier(tier string) Budget {
	switch tier {
	case TierCore:
		return Budget{MaxBytes: BudgetCore}
	case TierVerified:
		return Budget{MaxBytes: BudgetVerified}
	default:
		return Budget{MaxBytes: BudgetCommunity}
	}
}

// IsValidTier reports whether tier is a recognized trust tier.
func IsValidTier(tier string) bool {
	return tier == TierCore || tier == TierVerified || tier == TierCommunity
}

// Widget is implemented by every Croft renderer, first-party or third-party.
// Render must be pure with respect to host state; stateful widgets may read
// their own realm state keyed by ctx.Owner.
type Widget interface {
	Kind() string                 // e.g. "links", "bio", or "<ns>.<name>" for third-party
	Describe() string             // one-line description for the catalog (<= 120 bytes)
	ValidateCfg(cfg string) error // called by host on write and during Validate()
	Render(ctx RenderCtx) string  // markdown fragment
}
