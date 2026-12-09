// Package pixelsvg is a stateless, reusable toolkit for small pixel art on
// gno.land. It gives you three things:
//
//   - a Palette (a list of CSS hex colors) with a warm 24-color default,
//   - a Buffer of packed, fixed-bit-depth pixels (Get/Set + hex round-trip),
//   - compact SVG output (one <rect> per horizontal run of equal pixels) and a
//     percent-encoded data: URI you can drop straight into an <img src> or a
//     markdown image.
//
// It holds no state of its own, so any realm can import it to render badges,
// avatars, guild banners, mini-maps or charts. Tavern Wall uses it to draw the
// shared wall and section views.
//
// # Bit depth and the 24-color palette
//
// A Buffer stores Bpp bits per pixel, where Bpp is one of 1, 2, 4 or 8 (the
// divisors of 8, so packing stays byte-aligned and the hex form is simple).
// The default Palette has 24 colors, which needs 5 bits; use an 8-bit Buffer to
// address all of them (cosmetic art: frames, badges, banners).
//
// Tavern Wall's main wall uses a 4-bit Buffer (16 colors, palette indices
// 0..15, all available to every player) to match its on-chain WallHex format
// (128*128*4 bits) and keep storage tiny. The further 8 colors (indices 16..23)
// are cosmetic accents for profile/guild art, rendered via an 8-bit Buffer. See
// docs/ARCHITECTURE.md.
package pixelsvg
