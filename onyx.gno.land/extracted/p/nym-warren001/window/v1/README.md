# window: a live Warren room on your realm's page

`gno.land/p/nym-warren001/window/v1`

The Warren's world realm draws any room as it is in the current block: its
scene, what players have changed in it, its exits and who is standing there
(`world.SceneSVG(slug)`), and the map around the spawn (`world.MapSVG()`).
`window` turns that SVG into a Markdown image that gnoweb shows, so any realm
can put a live room on its own page. A query costs the reader nothing; no
transaction runs and nothing is stored.

## Paste this

```go
package mypage
import (
	"gno.land/p/nym-warren001/window/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

func Render(_ string) string {
	svg := world.SceneSVG("commons") // the Commons as it is in this block
	return "## The Commons, live\n\n" + window.Link("The Commons", svg, "/r/nym-warren001/world/v1:ghost/commons")
}
```

Swap `commons` for any room's slug or its full package path. A slug is
usually the last part of the path before `/vN`, but it goes to whichever room
registered first, and a later room with the same name gets `-2`, `-3`, ... added:
`world.RoomJSON(path)` gives a room's slug. The link walks the reader into
that room as a ghost (the ghost page takes a slug). For the map, use
`world.MapSVG()` and link to the world's home page, `/r/nym-warren001/world/v1`,
which shows it.

## API

```go
func URI(svg string) string              // "data:image/svg+xml;charset=utf-8,<percent-encoded svg>"
func Image(alt, svg string) string       // "![alt](URI(svg))", or "" when svg is ""
func Link(alt, svg, href string) string  // Image as a link to href: "/..." on the same site, or "https://..."
```

- `world.SceneSVG` returns `""` for a room that does not exist, and so do
  `Image` and `Link`: show your own "no such room" line.
- `alt` is escaped: control characters become spaces, bidi and zero-width
  controls are dropped, and `\ [ ] `` ` `` are escaped. Any `href` other
  than a same-site path or an `https` URL is dropped, and the image is
  returned without a link.
- The SVG is percent-encoded with the natives `markdown.MatchCharsetN` and
  `markdown.PercentEncodeURL`, the same encoder the world uses for its own
  pages (`svgURI` in `world/v1/render.gno`, which is not exported).

## Does gnoweb show it?

gnoweb's image validator allows `data:` URIs only of type `image/svg+xml`,
with no size cap of its own (gnoweb v1.8.1 source, recorded in
`docs/spikes.md` (e)). The limits are `vm/qrender`'s 1 MiB of output and the
query's gas.

Checked on 14 December 2026:

- **A local gnoweb (gnodev v1.8.1)** with the Warren launched served the test
  realm `r/nym-warren001/fixtures/window/v1`, and the snippet above deployed
  as a realm of its own, each as `<a href="/r/nym-warren001/world/v1:ghost/commons"><img
  src="data:image/svg+xml;charset=utf-8,%3Csvg...">`.
- **Production gnoweb on Onyx** (`onyx.testnets.gno.land`, read-only) serves
  `<img src="data:image/svg+xml...">` for realms other than the Warren's
  world: `r/g1cyfg3df96qdu6rhqm9gxwy830aggqvqhkn5pev/pixelpub` (`;utf8,`),
  `r/nym-headcount001/headcount/badge` and
  `r/g16rrpy3jkzf0c52pmxjue93ed7dtcjzlwemdaa3/bigsvg` (both `;base64,`), and
  the world's own ghost pages in this package's form (`;charset=utf-8,`).
  This package is not deployed there.
- **Production gnoweb on gno.land (mainnet)** was not checked: no page there
  with an SVG data image was found to read.

## Cost

Measured on local gnodev chains like the one above. Deploying this package:
4,482 bytes of storage (0.448 GNOT of deposit) in two separate runs, at
8,962,777 and 8,859,090 gas. This README added no deposit (the same files
without it, at a longer path, took 4,581 bytes).
`world.SceneSVG` returned 10.9 to 18.5 KB for the ten launch and new rooms,
and `vm/qrender` of the test realm's page for the Commons 24.9 KB.

## Tests

`window_test.gno` round-trips SVGs with `#`, `%`, quotes, brackets and text
in other scripts through `URI` and checks that nothing in the URI can end it
or break out of a Markdown link. The test realm
`r/nym-warren001/fixtures/window/v1` (never deployed) renders a live room
through this package and decodes it back to exactly what `world.SceneSVG`
returned, before and after a player walks in.
