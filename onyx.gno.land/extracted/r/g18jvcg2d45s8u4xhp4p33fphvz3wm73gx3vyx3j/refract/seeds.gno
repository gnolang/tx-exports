package refract

// Starter puzzles by Pixelcraft. Each par was proven minimal by an exhaustive search
// (scripts/make-seeds.mjs); init() re-verifies every solution with the beam package.
var seedPuzzles = []struct{ name, level, solution string }{
	{"First Light", "v1;5;5;~........#...............;S14W0-,M121r,M131r,T23W-;m0h0", "r130"}, // par 1
	{"Corner Lamp", "v1;6;6;.....~.................#......~.....;S25W0-,M240r,M441r,M430r,M230r,T21W-;m0h0", "r440,r431,r231"}, // par 3
	{"Switchback", "v1;6;6;.....~.........................#...#;S02W1-,M120r,M111r,M310r,M330r,T53W-;m0h0", "r110,r311,r331"}, // par 3
	{"Twin Lanterns", "v1;7;6;~.....~#.......#....#...........#..~...#..;S50W2-,S15W0-,M140r,M531r,M330r,M430r,M341r,T41W-,T23W-;m0h0", "r530,r331,r431,r340"}, // par 4
	{"Halfway House", "v1;7;6;~#....~...#...............#........~.....~;S25W0-,M141r,H130r,M120r,T03W-,T02W-;m1h0", "r131,r121,p23m1"}, // par 4
	{"Fork in the Road", "v1;7;6;......~.....#..................#.#........;S45W0-,M430r,M221r,M130r,T15W-,T52W-;m0h1", "r431,r220,p23h1"}, // par 4
	{"Stained Glass", "v1;7;7;..............#...............................#.~;S40W2-,M411r,F14G-,F12R-,H311r,M330r,M320r,T13R-,T52W-;m1h0", "r410,r310,r321,p11m0"}, // par 4
	{"Rose Window", "v1;7;7;..#...~.................#...#.......#.....~#....~;S63W3-,F54Y-,M430r,M411r,F31B-,M550r,M421r,T52W-,T65Y-;m0h1", "r431,r551,r420,p53h0"}, // par 4
	{"Rainbow Fan", "v1;7;7;~.....~....#..............................~.....~;S01W1-,P21-,M120r,M311r,M110r,T20G-,T10R-,T30B-;m1h0", "r121,r310,r111,p22m0"}, // par 4
	{"Spectrum", "v1;7;7;~.....~....................#....................~;S26W0-,P22-,M241r,M341r,M231r,T20B-,T12G-,T03R-;m1h0", "r240,r340,r230,p32m1"}, // par 5
	{"Amber Hour", "v1;7;7;~.....~...........#..#..........................~;S40W0r,S56R2r,P52-,M550r,H410r,M540r,M240r,M530r,T62R-,T43G-,T65R-;m1h0", "r401,r560,p50m1"}, // par 5
	{"Mixed Signals", "v1;7;7;~.........................................~#.....;S05B1-,S46W2r,P45-,M250r,M351r,M131r,M141r,M550r,T44G-,T26B-,T24B-;m0h1", "r460,r251,r140,p15h0"}, // par 5
	{"Thunderhead", "v1;8;8;~......~.#..............................................~..#...~;S71W1r,S47W0-,P31-,M410r,F35Y-,M510r,H331r,M561r,M430r,T61W-,T44Y-,T30G-;m2h0", "r713,r330,r431,p36m1,p46m1"}, // par 8
	{"Lighthouse Keeper", "v1;8;8;~......~......................................#.........~..#...~;S40W2-,S60B0r,P44-,M630r,M240r,M260r,M160r,M610r,F34B-,T51W-,T23W-,T71B-;m1h1", "r602,r611,p43m0,p41h1"}, // par 6
}
