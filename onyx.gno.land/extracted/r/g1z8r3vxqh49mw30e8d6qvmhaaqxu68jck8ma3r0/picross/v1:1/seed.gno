package picross

// seedPuzzles returns the initial puzzle rotation, one puzzle per day.
//
// Only the clues are stored on-chain: the realm never knows the "answer"
// picture. A submission is accepted when every row and column of the
// submitted grid reproduces its clue, so any grid that satisfies the
// clues wins. Every seeded puzzle has been checked to be uniquely solvable
// by pure line logic (see tools/check_puzzles.py).
//
// Clue format: lines separated by ";", run lengths separated by spaces,
// "0" for an empty line.
//
// It is a function rather than a package variable so the seed data is not
// persisted twice in the realm's state.
func seedPuzzles() []seedPuzzle {
	return []seedPuzzle{
		{"Tavern Mug", "🍺", "0;7;1 1 1 1;7;1 3;1 1 1;1 1 1;1 3;7;5", "0;8;1 1 2;3 2;1 1 2;3 2;1 1 2;8;1 1;4"},
		{"Gnome Hat", "🧢", "2;2;4;4;6;6;8;10;1 4 1;6", "1;3;4 1;8;10;10;8;4 1;3;1"},
		{"Mushroom", "🍄", "4;2 2 2;1 4 1;1 6 1;10;2;4;1 1;1 1;4", "3;1 1;1 2;1 3 4;7 1;7 1;1 3 4;1 2;1 1;3"},
		{"Key", "🗝️", "3;2 2;1 6;2 2 2 1;3 2 1;0;0;0;0;0", "3;2 2;1 1;2 2;3;1;3;3;1;3"},
		{"Heart", "❤️", "0;2 2;4 4;10;10;8;6;4;2;0", "3;5;6;6;6;6;6;6;5;3"},
		{"Sword", "🗡️", "2;4;1 1;1 1;1 1;1 1;8;1 4 1;1 1;4", "0;2;1;9;2 2 1;2 2 1;9;1;2;0"},
		{"Shield", "🛡️", "10;1 2 1;1 2 1;10;10;1 2 1;2 2 2;1 2 1;2 2 2;4", "7;1 2 3;1 2 1;1 2 1;10;10;1 2 1;1 2 1;1 2 3;7"},
		{"Castle", "🏰", "1 1 1 1;3 2 3;3 2 3;10;10;3 2 3;10;4 4;3 3;3 3", "10;9;10;2 2;6;6;2 2;10;9;10"},
		{"Candle", "🕯️", "1;2;3;1;3;3;3;3;7;5", "0;1;2;2 6;10;1 6;2;1;0;0"},
		{"Cat", "🐈", "1 1;2 2;9;1 2 2 1;9;2 1 1 2;7;5 1;6 1;8", "6;2 3;3 4;8;1 1 4;8;3 4;2 3 2;6 1;3"},
		{"Potion", "🧪", "4;2;2;4;2 2;2 2;8;2 2 2;8;6", "0;4;6;1 2 1 2;4 4;4 4;1 2 1 2;6;4;0"},
		{"Tree", "🌲", "2;4;6;4;6;8;10;2;2;4", "1;2;1 3;6 1;10;10;6 1;1 3;2;1"},
		{"Star", "⭐", "2;2;4;10;8;6;6;3 3;2 2;2 2", "1 1;2 3;6;6;7;7;6;6;2 3;1 1"},
		{"Crown", "👑", "0;1 2 1;2 2 2;3 2 3;10;10;1 2 2 2;10;10;0", "8;4 2;6;5;5 2;8;5;3 2;7;8"},
		{"Ghost", "👻", "6;8;2 2 2;2 2 2;10;10;3 3;10;10;1 2 2 1", "8;8;2 6;2 2 3;6 2;6 2;2 2 3;2 6;8;8"},
		{"Lantern", "🏮", "2;1 1;6;1 2 1;2 2;1 2 1;2 2;1 2 1;6;4", "0;0;7;2 1 1 2;1 2 1 3;1 2 1 3;2 1 1 2;7;0;0"},
	}
}

type seedPuzzle struct {
	title, emoji, rows, cols string
}
