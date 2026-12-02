// Package pixelgrid is a small, dependency-free toolkit for building
// collaborative pixel canvases on gno.land.
//
// It provides four independent building blocks:
//
//   - Grid: a W×H canvas of palette indexes, stored in square tiles so a
//     single paint only rewrites one small tile object (O(tile) storage
//     churn per transaction instead of O(canvas)).
//   - Palette: an indexed set of colors, each with a hex value for SVG
//     output and an emoji square for pure-markdown output.
//   - SVG rendering: run-length-merged <rect> output, exposed as a
//     base64 data URI that gnoweb renders as a regular image.
//   - Bucket: a deterministic token bucket ("ink well") driven by block
//     time, usable as a generic per-address rate limiter.
//
// Plus ParseStroke, a strict parser for batched "x,y,c;x,y,c" pixel lists.
//
// The package holds no state of its own: realms allocate Grids and Buckets,
// which are then persisted (and paid for) by the realm that owns them.
package pixelgrid // import "gno.land/p/g1y3w3f3q6suy5wuf0lsk8gv89uh60ds5qtkqu0d/pixelgrid/v1"
