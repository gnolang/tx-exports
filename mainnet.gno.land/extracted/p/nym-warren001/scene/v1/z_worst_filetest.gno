// The heaviest scene a room can ask for, to keep its cost in view: 24
// clauses of the largest sprite-states (two of them animated lights), a
// scene state of 24 pairs, all six compass exits and five named ones, and
// nine people with 16-letter names (eight avatars and a "+1" badge). The
// typical scene's budget is 8M gas (z_typical_filetest.gno); this one has
// no budget of its own but must stay well under the world's per-call gas.
package main

import scene "gno.land/p/nym-warren001/scene/v1"

func main() {
	spec := "prop=cauldron.bubbling@0,0;prop=portal.active@2,0;prop=fountain@4,0;prop=altar@7,0;" +
		"prop=door.closed@9,0;prop=gear.turning@0,1;prop=globe@2,1;prop=well@3,1;prop=chest.open@4,1;" +
		"prop=map@5,1;prop=bookshelf@6,1;light=torch.lit@7,1;prop=plant@8,1;prop=noticeboard@9,1;" +
		"prop=barrel@0,2;prop=anvil@1,2;prop=telescope@2,2;prop=mushroom@3,2;light=candle.lit@4,2;" +
		"prop=statue@5,2;prop=pipe@6,2;prop=signpost@7,2;prop=rock@8,2;prop=book.open@9,2"
	state := "cauldron=bubbling;portal=active;gear=turning;chest=open;door=closed;torch=lit;candle=lit;book=open;" +
		"cauldron=bubbling;portal=active;gear=turning;chest=open;door=closed;torch=lit;candle=lit;book=open;" +
		"cauldron=bubbling;portal=active;gear=turning;chest=open;door=closed;torch=lit;candle=lit;book=open"
	exits := []string{"north", "south", "east", "west", "up", "down", "longname", "farfield", "deepcave", "skytower", "extra"}
	people := []string{"abcdefghijklmnop", "bcdefghijklmnopq", "cdefghijklmnopqr", "defghijklmnopqrs",
		"efghijklmnopqrst", "fghijklmnopqrstu", "ghijklmnopqrstuv", "hijklmnopqrstuvw", "ijklmnopqrstuvwx"}
	println(len(spec), scene.Validate(spec) == "", len(scene.SVG(spec, state, exits, people)))
}

// Output:
// 432 true 40267

// Gas:
// 10098855
