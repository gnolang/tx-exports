package mapsvg

// The shared Warren palette: a lantern-lit burrow.
const (
	cInk        = "#14101a" // outlines, void
	cShadow     = "#2b2233" // deep shadow
	cDarkStone  = "#4a3b45"
	cStone      = "#6e5e5c"
	cLightStone = "#9a8a7c"
	cParchment  = "#d9c9a8"
	cWarm       = "#fff4d6" // warm white, light cores
	cDarkWood   = "#5a3a26"
	cWood       = "#8b5a33"
	cBrass      = "#c08a4a"
	cGold       = "#f2b84b" // lantern gold: here, the trail
	cEmber      = "#e0603a"
	cDarkMoss   = "#2f5a3a"
	cMoss       = "#5f9a4e"
	cNight      = "#2c4a7a"
	cCrystal    = "#7fb8d8" // players, portals
)

// accents are the roof colours a tile can get, 7 bytes each. Gold and
// crystal are kept out: they mean "here" and "players".
const accents = cBrass + cNight + cMoss + cEmber + cDarkMoss + cWood + cDarkWood

// accent picks a roof colour from a room's cell. A step to any of the
// eight neighbouring cells moves 3x+5y by ±2, ±3, ±5 or ±8, never a
// multiple of 7, so neighbours never share a colour, and a room keeps its
// colour for good.
func accent(x, y int) string {
	i := (3*x + 5*y) % 7
	if i < 0 {
		i += 7
	}
	return accents[7*i : 7*i+7]
}

// defs holds everything drawn more than once. Tile art is centred on the
// origin (a cell spans -28..28, its tile -24..24), so a room is one
// translated group whose children need no arithmetic.
const defs = `<defs>` +
	// Lantern light pooled in the middle of the burrow.
	`<radialGradient id="glow"><stop offset="0" stop-color="` + cDarkStone + `" stop-opacity=".7"/>` +
	`<stop offset="1" stop-color="` + cShadow + `" stop-opacity="0"/></radialGradient>` +
	// Pebbles in the earth between rooms. The pattern tile is no multiple
	// of a cell, so the scatter never lines up with the grid.
	`<pattern id="soil" width="152" height="124" patternUnits="userSpaceOnUse" shape-rendering="crispEdges">` +
	`<path d="M14 18h3v2h-3zM96 9h2v1h-2zM61 47h4v2h-4zM127 63h2v2h-2zM33 88h3v1h-3zM88 101h2v2h-2zM140 112h3v2h-3zM6 70h2v1h-2z" fill="` + cDarkStone + `" opacity=".8"/>` +
	`<path d="M14 18h3v1h-3zM61 47h4v1h-4zM127 63h2v1h-2zM88 101h2v1h-2zM140 112h3v1h-3z" fill="` + cStone + `" opacity=".6"/></pattern>` +
	// Roots hanging from the ceiling of the burrow, along the top edge.
	`<pattern id="roots" width="236" height="56" patternUnits="userSpaceOnUse">` +
	`<path d="M18 0c2 8-3 12 0 19s-1 9 1 14M23 9c4 3 3 6 7 8M71 0c-2 6 2 9-1 15M150 0c1 10 5 13 2 22s3 12 0 20M152 22c-4 3-4 6-8 7M201 0c-1 5 3 7 1 11" fill="none" stroke="` + cDarkWood + `" stroke-width="2" stroke-linecap="round"/>` +
	`<path d="M18 0c2 8-3 12 0 19M150 0c1 10 5 13 2 22" fill="none" stroke="` + cWood + `" stroke-width=".7" opacity=".6"/></pattern>` +
	// One faint dot on every cell corner.
	`<pattern id="grid" x="-1" y="-1" width="56" height="56" patternUnits="userSpaceOnUse">` +
	`<rect width="2" height="2" fill="` + cDarkStone + `"/></pattern>` +
	// The room tile: ink outline with stepped corners, a roof in the
	// room's accent (currentColor), a parchment face with a warm top
	// highlight and a stone shade along the bottom.
	`<g id="t" shape-rendering="crispEdges">` +
	`<path fill="` + cInk + `" d="M-23-24h46v1h1v46h-1v1h-46v-1h-1v-46h1z"/>` +
	`<path fill="` + cParchment + `" d="M-22-23h44v1h1v44h-1v1h-44v-1h-1v-44h1z"/>` +
	`<path fill="currentColor" d="M-22-23h44v1h1v6h-46v-6h1z"/>` +
	`<rect x="-22" y="-22" width="44" height="1" fill="` + cWarm + `" opacity=".35"/>` +
	`<rect x="-23" y="-16" width="46" height="1" fill="` + cInk + `" opacity=".5"/>` +
	`<rect x="-22" y="-15" width="44" height="1" fill="` + cWarm + `"/>` +
	`<path fill="` + cLightStone + `" d="M-23 20h46v2h-1v1h-44v-1h-1z"/>` +
	`</g>` +
	// A veil of shadow over a tile that is unlisted or off the trail. A
	// veil rather than opacity, so what runs behind the tile stays hidden.
	`<path id="v" fill="` + cInk + `" d="M-23-24h46v1h1v46h-1v1h-46v-1h-1v-46h1z"/>` +
	// The "here" ring: a gold band two units outside the tile, under a
	// slowly breathing halo.
	`<g id="h"><rect x="-29" y="-29" width="58" height="58" rx="9" fill="none" stroke="` + cGold + `" stroke-width="3" opacity=".3">` +
	`<animate attributeName="opacity" values=".1;.55;.1" dur="2.4s" repeatCount="indefinite"/></rect>` +
	`<path shape-rendering="crispEdges" fill="` + cGold + `" d="M-22-26h44v1h2v1h1v2h1v44h-1v2h-1v1h-2v1h-44v-1h-2v-1h-1v-2h-1v-44h1v-2h1v-1h2z"/></g>` +
	// A player: a crystal pip with a glint.
	`<g id="d" shape-rendering="crispEdges"><rect width="5" height="5" fill="` + cInk + `"/>` +
	`<rect x="1" y="1" width="3" height="3" fill="` + cCrystal + `"/>` +
	`<rect x="1" y="1" width="1" height="1" fill="` + cWarm + `"/></g>` +
	// The lantern that walks a journey, hung over the middle of the roof:
	// a 7×8 pixel sprite at double size, in a flickering pool of light.
	`<radialGradient id="lg"><stop offset="0" stop-color="` + cWarm + `" stop-opacity=".9"/>` +
	`<stop offset=".3" stop-color="` + cGold + `" stop-opacity=".6"/>` +
	`<stop offset="1" stop-color="` + cGold + `" stop-opacity="0"/></radialGradient>` +
	`<g id="l"><circle cy="-20" r="17" fill="url(#lg)">` +
	`<animate attributeName="r" values="16;19;17;18.5;16" dur="1.7s" repeatCount="indefinite"/></circle>` +
	`<g transform="translate(-7 -28) scale(2)" shape-rendering="crispEdges">` +
	`<path fill="` + cInk + `" fill-rule="evenodd" d="M2 0h3v1h1v1h1v5h-1v1h-5v-1h-1v-5h1v-1h1zM2 1v1h3v-1z"/>` +
	`<rect x="1" y="2" width="5" height="5" fill="` + cBrass + `"/>` +
	`<rect x="1" y="3" width="5" height="3" fill="` + cGold + `"/>` +
	`<rect x="2" y="3" width="3" height="2" fill="` + cWarm + `"/>` +
	`<rect x="3" y="5" width="1" height="1" fill="` + cWarm + `"/></g></g>` +
	// A portal mark for the left of the roof, where threads attach: a
	// crystal eye.
	`<g id="o"><circle cx="-17" cy="-20" r="2.6" fill="` + cNight + `" stroke="` + cCrystal + `" stroke-width="1.4"/>` +
	`<circle cx="-17" cy="-20" r=".9" fill="` + cWarm + `"/></g>` +
	`</defs>`

// eyeX, eyeY place the portal mark relative to a tile's centre.
const eyeX, eyeY = -17, -20

// pips are the player markers for one, two and three players, set into the
// right end of the roof.
const (
	pip1 = `<use href="#d" x="17" y="-22"/>`
	pip2 = pip1 + `<use href="#d" x="11" y="-22"/>`
	pip3 = pip2 + `<use href="#d" x="5" y="-22"/>`
)

// backdrop paints the ink ground, the lantern glow, the soil, the dotted
// grid, the roots, and a few glow-worms that wander and blink in the dark.
// Their places are in percent, so one constant suits a canvas of any size.
const backdrop = `<rect width="100%" height="100%" fill="` + cInk + `"/>` +
	`<rect width="100%" height="100%" fill="url(#glow)"/>` +
	`<rect width="100%" height="100%" fill="url(#soil)"/>` +
	`<rect width="100%" height="100%" fill="url(#grid)"/>` +
	`<rect width="100%" height="56" fill="url(#roots)"/>` +
	`<g><animate attributeName="opacity" values="0;1;.3;1;0" dur="6.1s" repeatCount="indefinite"/>` +
	`<animateMotion path="M0 0c5-7 13-5 10 3s-12 6-10-3" dur="11s" repeatCount="indefinite"/>` +
	`<circle cx="9%" cy="84%" r="5" fill="url(#lg)"/><circle cx="9%" cy="84%" r="1.1" fill="` + cWarm + `"/></g>` +
	`<g><animate attributeName="opacity" values="0;1;.3;1;0" dur="7.3s" repeatCount="indefinite"/>` +
	`<animateMotion path="M0 0c-6 4-4 12 3 9s5-11-3-9" dur="13s" repeatCount="indefinite"/>` +
	`<circle cx="91%" cy="18%" r="5" fill="url(#lg)"/><circle cx="91%" cy="18%" r="1.1" fill="` + cWarm + `"/></g>` +
	`<g><animate attributeName="opacity" values="0;1;.3;1;0" dur="5.2s" repeatCount="indefinite"/>` +
	`<animateMotion path="M0 0c7 2 9-6 3-8s-9 3-3 8" dur="9s" repeatCount="indefinite"/>` +
	`<circle cx="50%" cy="93%" r="5" fill="url(#lg)"/><circle cx="50%" cy="93%" r="1.1" fill="` + cWarm + `"/></g>` +
	`<g><animate attributeName="opacity" values="0;1;.3;1;0" dur="8.4s" repeatCount="indefinite"/>` +
	`<animateMotion path="M0 0c3 7 11 6 9-1s-8-7-9 1" dur="15s" repeatCount="indefinite"/>` +
	`<circle cx="6%" cy="30%" r="5" fill="url(#lg)"/><circle cx="6%" cy="30%" r="1.1" fill="` + cWarm + `"/></g>`

// Corridor strokes: an ink edge, dark-wood joists, and planks laid across
// them (a dashed wide stroke), so a corridor reads as a little boardwalk.
// Portals are crystal threads with a slow flow.
const (
	hallCut    = `" fill="none" stroke="` + cInk + `" stroke-width="14"/>`
	hallFloor  = `" fill="none" stroke="` + cDarkWood + `" stroke-width="10"/>`
	hallPlanks = `" fill="none" stroke="` + cWood + `" stroke-width="10" stroke-dasharray="3 1"/>`
	portalGlow = `" fill="none" stroke="` + cCrystal + `" stroke-width="5" stroke-linecap="round" opacity=".2"/>`
	portalLine = `" fill="none" stroke="` + cCrystal + `" stroke-width="1.5" stroke-linecap="round" stroke-dasharray="3 3">` +
		`<animate attributeName="stroke-dashoffset" values="12;0" dur="1.2s" repeatCount="indefinite"/></path>`
)

// compass is a small rose for the bottom-right corner, drawn at the origin.
const compass = `<path d="M0-11L3-3L11 0L3 3L0 11L-3 3L-11 0L-3-3Z" fill="` + cDarkStone + `" stroke="` + cInk + `"/>` +
	`<path d="M0-11L3-3H-3Z" fill="` + cGold + `"/>` +
	`<circle r="1.5" fill="` + cParchment + `"/>` +
	`<text y="-14" font-size="8" fill="` + cParchment + `">N</text>`
