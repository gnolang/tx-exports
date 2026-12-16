// Package design is what a Blind Hat design realm needs besides its art: the
// paths it answers, the NFT metadata and the theme list. A design realm's
// Render is then one call:
//
//	func Render(path string) string {
//		return design.Serve(path, self, art(), keepsake, award)
//	}
//
// where keepsake and award read blindhat.KeepsakeInput and
// blindhat.AwardInput. The blindhat realm draws its built-in designs with the
// same functions.
package design
