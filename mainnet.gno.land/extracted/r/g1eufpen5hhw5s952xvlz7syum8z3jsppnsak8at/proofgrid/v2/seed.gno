package proofgrid

// The table opens with six boards, smallest first. They go through the same checks as any
// proposed board; only the per-address limit is waived for whoever sets the table.
var seeds = []struct{ title, picture string }{
	{"Heart", ".#.#./#####/#####/.###./..#.."},
	{"Mug", "......../.#####../.#####.#/.#####.#/.#####.#/.#####../.#####../########"},
	{"Key", "..###...../.#####..../.##.##..../.#####..../..###...../...#....../...#....../...###..../...#....../...###...."},
	{"Lantern", "....##..../...####.../..######../..#.##.#../..#.##.#../..#.##.#../..######../...####.../....##..../..######.."},
	{"Mushroom", "....####..../..########../.##..##..##./.##..##..##./############/############/....####..../....####..../....####..../....####..../...######.../..########.."},
	{"Sailboat", ".......#......./......##......./.....###......./....####.#...../...#####.##..../..######.###.../.#######.####../########.#####./.......#......./.......#......./###############/.#############./..###########../...#########.../..............."},
}

// set records that the starter boards have been laid out.
var set bool

// SetTable lays out the six starter boards. It works once; anyone may be the one to call it.
//
// It is a transaction of its own rather than part of deployment because every starter board
// is solved on-chain before it is accepted, exactly like a proposed one, and that is too
// much work to run while the package is being added.
func SetTable(cur realm) string {
	if set {
		panic("the table is already set")
	}
	set = true
	host := cur.Previous().Address()
	for _, s := range seeds {
		propose(host, s.title, s.picture, false)
	}
	return "The table is set: " + plural(len(seeds), "board") + " to solve."
}
