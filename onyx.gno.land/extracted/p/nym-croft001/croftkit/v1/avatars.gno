package croftkit

import (
	"errors"
	"strings"
)

// Public asset URLs served directly from the public Croft repository (zero server cost).
const (
	AssetBaseURL = "https://raw.githubusercontent.com/deyoungjohn/croft/main/assets"

	// CroftIconURL renders the white Croft mark inside a dark rounded badge so it
	// stays crisp in both gnoweb Light mode and Dark mode.
	CroftIconURL      = AssetBaseURL + "/icons/croft-icon.svg"
	CroftIconBlackURL = AssetBaseURL + "/icons/croft-black.svg"
	CroftIconWhiteURL = AssetBaseURL + "/icons/croft-white.svg"

	DefaultAvatarURL = AssetBaseURL + "/avatars/default.png"
	MaxDisplayChars  = 48
)

// MaleAvatarPresets returns the 5 built-in male avatar preset IDs.
func MaleAvatarPresets() []string {
	return []string{"man-1", "man-2", "man-3", "man-4", "man-5"}
}

// FemaleAvatarPresets returns the 5 built-in female avatar preset IDs.
func FemaleAvatarPresets() []string {
	return []string{"woman-1", "woman-2", "woman-3", "woman-4", "woman-5"}
}

// AvatarPresets returns all 10 built-in avatar preset IDs (5 male + 5 female).
func AvatarPresets() []string {
	return []string{
		"man-1", "man-2", "man-3", "man-4", "man-5",
		"woman-1", "woman-2", "woman-3", "woman-4", "woman-5",
	}
}

// AvatarLabel returns a realistic human display name for a built-in avatar preset.
func AvatarLabel(id string) string {
	switch canonicalAvatarID(id) {
	case "man-1":
		return "Mike"
	case "man-2":
		return "Daniel"
	case "man-3":
		return "Marcus"
	case "man-4":
		return "Leo"
	case "man-5":
		return "David"
	case "woman-1":
		return "Maya"
	case "woman-2":
		return "Jenny"
	case "woman-3":
		return "Sofia"
	case "woman-4":
		return "Clara"
	case "woman-5":
		return "Zara"
	case "default":
		return "Default"
	default:
		return id
	}
}

func canonicalAvatarID(id string) string {
	switch strings.ToLower(strings.TrimSpace(id)) {
	case "default":
		return "default"
	case "man-1", "mike":
		return "man-1"
	case "man-2", "daniel":
		return "man-2"
	case "man-3", "marcus":
		return "man-3"
	case "man-4", "leo":
		return "man-4"
	case "man-5", "david":
		return "man-5"
	case "woman-1", "maya":
		return "woman-1"
	case "woman-2", "jenny":
		return "woman-2"
	case "woman-3", "sofia":
		return "woman-3"
	case "woman-4", "clara":
		return "woman-4"
	case "woman-5", "zara":
		return "woman-5"
	default:
		return ""
	}
}

// IsAvatarPreset reports whether id is a built-in avatar preset key or name
// (e.g. "mike"/"man-1", "jenny"/"woman-2", "default").
func IsAvatarPreset(id string) bool {
	return canonicalAvatarID(id) != ""
}

// PresetAvatarURL returns the hosted PNG URL for a valid built-in avatar preset,
// or "" if id is not a recognized preset.
func PresetAvatarURL(id string) string {
	key := canonicalAvatarID(id)
	if key == "" {
		return ""
	}
	return AssetBaseURL + "/avatars/" + key + ".png"
}

// SmallAvatarURL returns the 28x28 inline avatar URL for built-in presets
// (used beside replies, guestbook entries, and comments). For custom https://
// URLs it returns the original URL unchanged.
func SmallAvatarURL(avatarURL string) string {
	prefix := AssetBaseURL + "/avatars/"
	if strings.HasPrefix(avatarURL, prefix) && !strings.HasPrefix(avatarURL, prefix+"sm/") {
		return prefix + "sm/" + strings.TrimPrefix(avatarURL, prefix)
	}
	return avatarURL
}

// PageTypeIconURL returns the enlarged 72x72 SVG icon URL for non-portfolio
// page types (project, community, event, campaign), or "" for portfolio pages.
func PageTypeIconURL(pageType string) string {
	switch NormalizePageType(pageType) {
	case PageTypeProject:
		return AssetBaseURL + "/icons/type-project.svg"
	case PageTypeCommunity:
		return AssetBaseURL + "/icons/type-community.svg"
	case PageTypeEvent:
		return AssetBaseURL + "/icons/type-event.svg"
	case PageTypeCampaign:
		return AssetBaseURL + "/icons/type-campaign.svg"
	default:
		return ""
	}
}

// ResolveAvatarURL resolves a user-supplied avatar input to a safe https:// URL.
// Accepted inputs:
//   - "" (returns "", nil)
//   - built-in preset name or ID ("mike".."zara", "man-1".."woman-5", "default")
//   - custom validated https:// image URL (rejects javascript:, data:, http://)
func ResolveAvatarURL(input string) (string, error) {
	s := strings.TrimSpace(input)
	if s == "" {
		return "", nil
	}
	if err := CheckPrintableSingleLine(s); err != nil {
		return "", errors.New("avatar: " + err.Error())
	}
	if u := PresetAvatarURL(s); u != "" {
		return u, nil
	}
	if _, err := ValidateHTTPSURL(s); err != nil {
		return "", errors.New("avatar must be a preset (mike, daniel, marcus, leo, david, maya, jenny, sofia, clara, zara, default) or a valid https:// URL")
	}
	return s, nil
}

// ValidateCoverURL validates an optional page cover image URL ("" or https://).
func ValidateCoverURL(input string) (string, error) {
	s := strings.TrimSpace(input)
	if s == "" {
		return "", nil
	}
	if err := CheckPrintableSingleLine(s); err != nil {
		return "", errors.New("cover image: " + err.Error())
	}
	if _, err := ValidateHTTPSURL(s); err != nil {
		return "", errors.New("cover image: " + err.Error())
	}
	return s, nil
}
