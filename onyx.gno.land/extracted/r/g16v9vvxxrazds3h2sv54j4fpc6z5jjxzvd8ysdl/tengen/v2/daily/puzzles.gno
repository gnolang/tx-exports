package daily

// Puzzle describes a curated public-domain Go life-and-death or tesuji problem.
type Puzzle struct {
	ID          int
	Title       string
	Difficulty  string
	Category    string
	Prompt      string
	SGF         string
	Solution    string
	Explanation string
}

// CuratedPuzzles holds 14 classic public-domain Go shapes (elementary to dan).
var CuratedPuzzles = []Puzzle{
	{
		ID:          1,
		Title:       "Straight-Three Vital Point",
		Difficulty:  "15 kyu",
		Category:    "Life & Death",
		Prompt:      "Black to play and kill the White corner group.",
		SGF:         "(;FF[4]GM[1]SZ[9]AB[ea][eb][db][cc][bc][ac]AW[da][ab][bb][cb]PL[B])",
		Solution:    "B9",
		Explanation: "Playing the center of the straight three (B9) prevents White from ever splitting into two eyes.",
	},
	{
		ID:          2,
		Title:       "Bulky-Five Nakade",
		Difficulty:  "10 kyu",
		Category:    "Life & Death",
		Prompt:      "Black to play and kill White's bulky-five corner eye space.",
		SGF:         "(;FF[4]GM[1]SZ[9]AB[ea][db][dc][dd][cd][bd][ad]AW[da][cb][cc][bc][ac]PL[B])",
		Solution:    "B8",
		Explanation: "B8 is the classic nakade vital point of a bulky-five shape.",
	},
	{
		ID:          3,
		Title:       "Pyramid-Four Vital Point",
		Difficulty:  "12 kyu",
		Category:    "Life & Death",
		Prompt:      "Black to play and deny White two eyes.",
		SGF:         "(;FF[4]GM[1]SZ[9]AB[ea][db][cc][bd][ac]AW[da][ab][cb][bc]PL[B])",
		Solution:    "B9",
		Explanation: "The center of the T/pyramid-four (B9) reduces White to a single false/nakade eye.",
	},
	{
		ID:          4,
		Title:       "Making Two Eyes",
		Difficulty:  "18 kyu",
		Category:    "Life & Death",
		Prompt:      "Black to play and make unconditional life in the corner.",
		SGF:         "(;FF[4]GM[1]SZ[9]AB[ab][bb][cb][db][da]AW[ac][bc][cc][dc][eb][ea]PL[B])",
		Solution:    "B9",
		Explanation: "Playing B9 splits the corner into two separate one-point eyes at A9 and C9.",
	},
	{
		ID:          5,
		Title:       "Corner Snapback Tesuji",
		Difficulty:  "8 kyu",
		Category:    "Tesuji",
		Prompt:      "Black to play and capture the White corner wall via snapback.",
		SGF:         "(;FF[4]GM[1]SZ[9]AB[ac][bc][cc][db][da]AW[ab][bb][cb][ca]PL[B])",
		Solution:    "B9",
		Explanation: "Throwing in at B9 puts White in atari; if White captures at A9, Black snaps back at B9 to capture all five White stones.",
	},
	{
		ID:          6,
		Title:       "Double Atari",
		Difficulty:  "14 kyu",
		Category:    "Tesuji",
		Prompt:      "Black to play a double atari and win one of White's cutting stones.",
		SGF:         "(;FF[4]GM[1]SZ[9]AB[dd][ee][ff]AW[de][ef]PL[B])",
		Solution:    "D4",
		Explanation: "D4 simultaneously puts both White D5 and E4 in atari.",
	},
	{
		ID:          7,
		Title:       "Corner Capture in One",
		Difficulty:  "20 kyu",
		Category:    "Capture",
		Prompt:      "White to play and capture Black's corner stones.",
		SGF:         "(;FF[4]GM[1]SZ[9]AB[ab][bb][ba]AW[ac][bc][cb][ca]PL[W])",
		Solution:    "A9",
		Explanation: "A9 removes the final liberty of the three Black stones in the corner.",
	},
	{
		ID:          8,
		Title:       "Corner Semeai Race",
		Difficulty:  "12 kyu",
		Category:    "Capturing Race",
		Prompt:      "Black to play and win the capturing race immediately.",
		SGF:         "(;FF[4]GM[1]SZ[9]AB[ba][ca][bb][ac]AW[ab][bc][cc][cb][da]PL[B])",
		Solution:    "A9",
		Explanation: "White A8 has only one liberty; Black A9 captures it immediately and saves the Black group.",
	},
	{
		ID:          9,
		Title:       "First-Line Atari Capture",
		Difficulty:  "16 kyu",
		Category:    "Capture",
		Prompt:      "Black to play and capture two White stones on the top edge.",
		SGF:         "(;FF[4]GM[1]SZ[9]AB[ca][db][eb][fb]AW[da][ea][cb]PL[B])",
		Solution:    "F9",
		Explanation: "F9 removes the last liberty of White D9-E9 along the first line.",
	},
	{
		ID:          10,
		Title:       "Bent-Four in the Corner",
		Difficulty:  "6 kyu",
		Category:    "Life & Death",
		Prompt:      "Black to play and kill White's bent-four shape in the corner.",
		SGF:         "(;FF[4]GM[1]SZ[9]AB[ad][bd][cd][cc][dc][db][da]AW[ac][bc][bb][cb][ca]PL[B])",
		Solution:    "B9",
		Explanation: "Playing B9 hits the vital point of bent-four in the corner, leaving White with only one eye.",
	},
	{
		ID:          11,
		Title:       "Connect Against Double Atari",
		Difficulty:  "15 kyu",
		Category:    "Defense",
		Prompt:      "Black to play and rescue both stones from double atari.",
		SGF:         "(;FF[4]GM[1]SZ[9]AB[de][ef]AW[ce][dd][ee][ff][eg]PL[B])",
		Solution:    "D4",
		Explanation: "Connecting at D4 joins D5 and E4 into a three-stone group with three liberties.",
	},
	{
		ID:          12,
		Title:       "Eye-Stealing Throw-In",
		Difficulty:  "9 kyu",
		Category:    "Life & Death",
		Prompt:      "Black to play and destroy White's corner eye.",
		SGF:         "(;FF[4]GM[1]SZ[9]AB[aa][ac][bc][cc][db][da]AW[ab][ba][ca][cb]PL[B])",
		Solution:    "B8",
		Explanation: "Playing B8 captures White A8 and turns the corner into a false eye.",
	},
	{
		ID:          13,
		Title:       "Rabbitty-Six Vital Point",
		Difficulty:  "7 kyu",
		Category:    "Life & Death",
		Prompt:      "Black to play the vital point and kill the White corner group.",
		SGF:         "(;FF[4]GM[1]SZ[9]AB[ac][bd][cd][dd][dc][eb][ea]AW[bc][cc][db][da][ab]PL[B])",
		Solution:    "B8",
		Explanation: "B8 occupies the central symmetry point of the five-space eye, reducing White to one eye.",
	},
	{
		ID:          14,
		Title:       "Triple Simultaneous Capture",
		Difficulty:  "13 kyu",
		Category:    "Tesuji",
		Prompt:      "Black to play and capture three separate White stones in one move.",
		SGF:         "(;FF[4]GM[1]SZ[9]AB[ca][ga][db][fb][ec]AW[da][fa][eb]PL[B])",
		Solution:    "E9",
		Explanation: "Playing E9 removes the final liberty of White D9, F9, and E8 simultaneously.",
	},
}
