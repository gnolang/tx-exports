// Package noren holds the shared, stateless parts of Noren (暖簾): the profile
// and link types, the limits every realm enforces, input validation, the five
// curtain themes, the tip units, and the markdown that draws a page and a card.
//
// The Noren hub and every user's home realm import it, so a page looks and
// validates the same everywhere. Other projects can import it to draw a Noren
// card for any profile.
package noren

// Limits shared by the hub, the home realms and the web app. Every limit is
// counted in characters (runes), not bytes.
const (
	MaxNameLen    = 40  // display name
	MaxBioLen     = 160 // one-line bio
	MaxLabelLen   = 48  // link label
	MaxURLLen     = 512 // link or avatar URL
	MaxLinks      = 24  // links on one page
	MaxThanksLen  = 120 // the owner's thank-you note
	MaxMessageLen = 120 // a fan's public message or ema wish
	MaxGoalLen    = 60  // goal title
	MaxWishName   = 40  // wishlist item name
	MaxWishes     = 10  // wishlist items on one page
	MaxPaidLinks  = 10  // paid links on one page
	MaxAvatarLen  = 4096
	MaxGroupLen   = 32 // a link group's heading
	MaxSocials    = 8  // social logos under the header
)
