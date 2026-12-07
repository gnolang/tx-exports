package thaw

// The commitment. Root is fixed in source and nothing can change it: there is no
// admin, no setter and no upgrade path. Anyone can rebuild it from the sheet below
// with tools/builder and compare.
const (
	Root        = "730ecc8928829f1dd3062113742c919f8a267eec7ffbe83c5a84e656bbb65997"
	SheetCommit = "30ec18996779f0185966ddb628590008999dbecf"
	SheetSHA256 = "3379977407b57e617da5d3dcb5b8f0aeb0a739bd51e152bdc1a60fbec0215ec3"
	SheetURL    = "https://github.com/gnolang/independence-day/blob/30ec18996779f0185966ddb628590008999dbecf/mkgenesis/balances.txt.gz"

	// ProveURL is the static page that finds a row and builds its proof in the browser.
	ProveURL = "https://thaw-proofs.vercel.app"
)

// Sheet totals, computed by tools/builder over every row and printed with the root.
const (
	SheetRows         = 3262481
	SheetTotalUgnot   = int64(1332999998328067)
	SheetVestingRows  = 3262418
	SheetVestingUgnot = int64(1135679926241452)

	// All but one vesting row share one linear schedule; the last is a cliff.
	MainStart        = int64(1789225200) // 2026-09-12 15:00 UTC
	MainEnd          = int64(1852383600) // 2028-09-12 15:00 UTC
	MainVestingUgnot = int64(1135678084380987)
	CliffEnd         = int64(1820534400)
	CliffUgnot       = int64(1841860465)
)
