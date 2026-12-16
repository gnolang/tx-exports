package almanac

// The Almanac's pages: the errands, one a week, in this one file so that the
// next version can add to them without reading the rest.
//
// To add an errand, add a case to page and raise pages. An errand may take
// (keep: false) only an item that its room makes again for the same player:
// the tinker grinds a new lens for anyone who no longer carries one, and the
// Belfry gives a new rubbing every week. The library's feather and the
// Observatory's chart are made once per player, so an errand that took one
// could be run once ever: the Almanac only looks at those (keep: true).
// TestPages checks both rules for every page. Any builder's room can be a
// station the same way: an errand names the realm that mints the item, and
// the world's stamp on the item, not its name, is what the Almanac trusts.
//
// A package on gno.land cannot be replaced at its path, so new errands
// mean a new version (rooms/almanac/v2). A player's streak is kept in
// flags of this room, which v2 cannot read cheaply; the leaf carries it
// instead ("leaf of week 12, streak 3", minted by this realm), so v2 can
// take a v1 leaf and carry the streak on.

// WeekBlocks is a week of blocks: about 7 days at gno.land mainnet's 3.51 s
// a block (measured over 20,000 blocks on 14 December 2026). Week n runs
// from block n*WeekBlocks to the block before (n+1)*WeekBlocks, worked out
// from the height of each command, so nothing needs to turn the page. Block
// times differ between chains and drift, so it is not a calendar week: on
// Onyx, at 3.55 to 3.67 s a block, it is 7.1 to 7.3 days. The Belfry keeps
// the same constant (TestWeek).
const WeekBlocks = 172300

// The realms whose items the errands ask for.
const (
	tinker      = "gno.land/r/nym-warren001/rooms/tinker/v1"
	library     = "gno.land/r/nym-warren001/rooms/library/v1"
	observatory = "gno.land/r/nym-warren001/rooms/observatory/v1"
	belfry      = "gno.land/r/nym-warren001/rooms/belfry/v1"
)

// A want is one thing an errand asks for: an item of kind minted by the
// realm at issuer.
type want struct {
	issuer, kind string
	dated        bool   // the name must end with this week: "bell rubbing, week 12"
	keep         bool   // the Almanac only looks at it, and the player keeps it
	what         string // how the page names it
}

// pages is how many errands there are; week n asks for page n % pages.
const pages = 6

// page returns errand i: what it wants, and where to find it. A switch is
// code; a table in a package variable would be stored in the realm and read
// back by every command.
func page(i int64) ([]want, string) {
	lens := want{issuer: tinker, kind: "lens", what: "a brass lens from the Tinker's Workshop"}
	rubbing := want{issuer: belfry, kind: "rubbing", dated: true, what: "a rubbing of the great bell, taken that week"}
	switch i {
	case 0:
		return []want{lens}, "The tinker's bench is west of the Threshold, and grinds a lens for anyone who carries the library's silver feather. " +
			"The Almanac keeps the lens: grind another when you need one."
	case 1:
		return []want{rubbing}, "The Belfry is up the stair from here: ring the bell and take a rubbing. A rubbing is good for the week it was taken."
	case 2:
		return []want{{issuer: observatory, kind: "chart", keep: true, what: "your star chart from the Observatory"}, rubbing},
			"The star chart is the prize of the Star Chart quest (the Warden in the Commons tells it); the Almanac copies it into the margin and you keep it. The rubbing is from the Belfry, up the stair."
	case 3:
		return []want{lens, rubbing}, "A lens from the tinker's bench, west of the Threshold, and a rubbing from the Belfry, up the stair."
	case 4:
		return []want{{issuer: library, kind: "feather", keep: true, what: "your silver feather from the Lamplit Library"}, rubbing},
			"The feather is the Lamplit Library's, east of the Threshold, for whoever answers its riddle; the Almanac presses it between the pages and gives it back. The rubbing is from the Belfry, up the stair."
	}
	return []want{{issuer: observatory, kind: "chart", keep: true, what: "your star chart from the Observatory"}, lens},
		"The star chart is the prize of the Star Chart quest, and you keep it. The lens is from the tinker's bench, west of the Threshold; the Almanac keeps that."
}
