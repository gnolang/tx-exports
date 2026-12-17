package hearthstead

// Hand-drawn 16x16 pixel sprites. '.' is transparent; every other character
// is a palette colour (see palette.gno). Roof colours change with the town's
// era, foliage with the season, and everything darkens at night except lit
// windows ('n').

func spriteRows(name string) []string {
	switch name {
	case "mountain":
		return []string{
			"................",
			"................",
			".......ee.......",
			"......eeeR......",
			".....qeeRRR.....",
			"....qrrrrRRR....",
			"...qrrrrrrRRR...",
			"..qrrrRrrrrRRR..",
			".qrrrRRRrrrrRRR.",
			"qrrrrRRRRrrrrRRR",
			"qrrrRRRRRRrrrRRR",
			"rrrrRRRRRRRrrrRR",
			"rrrRRRRRRRRRrrRR",
			"rrRRRRRRRRRRRrRR",
			"rRRRRRRRRRRRRRRR",
			"RRRRRRRRRRRRRRRR",
		}
	case "flowers":
		return []string{
			"................",
			"................",
			"...c.......e....",
			"..cmc.....eme...",
			"...c...t...e....",
			".......t........",
			"...t.......t....",
			".........c......",
			"....e...cmc.....",
			"...eme...c......",
			"....e...........",
			"................",
			"................",
			"................",
			"................",
			"................",
		}
	case "tree":
		return []string{
			"................",
			"......tttt......",
			"....ttltttTt....",
			"...tlltttttTt...",
			"..ttlttttttTTt..",
			"..tlttttttttTt..",
			"..ttttttttttTt..",
			"...tttttttTTt...",
			"....TttttTTT....",
			"......TbbT......",
			".......bB.......",
			".......bB.......",
			"......bbBB......",
			"................",
			"................",
			"................",
		}
	case "rocks":
		return []string{
			"................",
			"................",
			"................",
			"................",
			".......qqr......",
			".....qqrrrRR....",
			"....qrrrrrRRR...",
			"...qrrrrrrrRRR..",
			"..qqrrrRRrrrRR..",
			"..qrrrRRRrrrRR..",
			"...rrRRRRRrRR...",
			"................",
			"...........qr...",
			"..qr......qrrR..",
			".qrrR.....rRR...",
			"................",
		}
	case "house":
		return []string{
			"................",
			"...........SS...",
			"......oo...SS...",
			".....oOOo..SS...",
			"....oOooOo.SS...",
			"...oOooooOoSS...",
			"..oOooooooOo....",
			".oOooooooooOo...",
			"oppppppppppppp..",
			".kkkkkkkkkkkk...",
			".kjjnnjjjnnjk...",
			".kjjnnjjjnnjk...",
			".kjjjjjxxjjjk...",
			".kjjjjjxxjjjk...",
			".KKKKKKxxKKKK...",
			"................",
		}
	case "field":
		return []string{
			"................",
			".ffffffffffffff.",
			".fuUfuUfuUfuUff.",
			".fUufUufUufUuff.",
			".ffffffffffffff.",
			".fFFFFFFFFFFFFf.",
			".fuUfuUfuUfuUff.",
			".fUufUufUufUuff.",
			".ffffffffffffff.",
			".fFFFFFFFFFFFFf.",
			".fuUfuUfuUfuUff.",
			".fUufUufUufUuff.",
			".ffffffffffffff.",
			".FFFFFFFFFFFFFF.",
			"................",
			"................",
		}
	case "well":
		return []string{
			"................",
			".....KKKKKK.....",
			"....KkkkkkkK....",
			".....K....K.....",
			".....K..a.K.....",
			".....K..a.K.....",
			".....K..m.K.....",
			"....ssssssss....",
			"...sSzzzzzzSs...",
			"...szWwwwwWzs...",
			"...sSzzzzzzSs...",
			"...ssSSSSSSss...",
			"....SSSSSSSS....",
			"................",
			"................",
			"................",
		}
	case "sawmill":
		return []string{
			"................",
			"....oooooooo....",
			"...oOooooooOo...",
			"..oOooooooooOo..",
			".pppppppppppppp.",
			"..kkkkkkkkkkkk..",
			"..kjjjjjjjjjjk..",
			"..kjqqqjjxxjjk..",
			"..kjqaqjjxxjjk..",
			"..kjqqqjjxxjjk..",
			"..KKKKKKKxxKKK..",
			"................",
			".bbbbbb..bbbbbb.",
			".BbBbBb..BbBbBb.",
			"................",
			"................",
		}
	case "quarry":
		return []string{
			"................",
			"................",
			".....qqrr.......",
			"....qrrrRR......",
			"...qrrrrrRR.....",
			"..qrrRRrrrRR....",
			"..rrRRRRrrRRR...",
			"................",
			".....b..........",
			"......b...kkkk..",
			".......b..kKKk..",
			"....SSSSb.kkkk..",
			"...SzzzzS..a.a..",
			"...SSSSSS.......",
			"................",
			"................",
		}
	case "windmill":
		return []string{
			"................",
			"......oooo......",
			".....oOooOo.....",
			"....oOooooOo....",
			".....kkkkkk.....",
			".....kjjjjk.....",
			".....kjnnjk.....",
			".....kjjjjk.....",
			"....kkjjjjkk....",
			"....kjjjjjjk....",
			"....kjjxxjjk....",
			"...kkjjxxjjkk...",
			"...KKKKxxKKKK...",
			"................",
			"................",
			"................",
		}
	case "sails":
		return []string{
			".......ke.......",
			".......ke.......",
			".......kee......",
			".......kee......",
			".......kee......",
			".......k........",
			".eeeee.k........",
			"kkkkkkkKkkkkkkkk",
			"........k.eeeee.",
			"........k.......",
			"......eek.......",
			"......eek.......",
			"......eek.......",
			".......ek.......",
			".......ek.......",
			"................",
		}
	case "tavern":
		return []string{
			"................",
			"...oooooooooo...",
			"..oOooooooooOo..",
			".oOooooooooooOo.",
			"pppppppppppppppp",
			".kkkkkkkkkkkkkk.",
			".kjnnjjjjjjnnjk.",
			".kjnnjjjjjjnnjk.",
			".kjjjjjmmmjjjjk.",
			".kjjjjjmcmjjjjk.",
			".kjjnnjmmmjnnjk.",
			".kjjnnjjxxjnnjk.",
			".kjjjjjjxxjjjjk.",
			".KKKKKKKxxKKKKK.",
			"................",
			"................",
		}
	case "market":
		return []string{
			"................",
			"................",
			"..cecececececec.",
			"..cecececececec.",
			".cecececececece.",
			"..k...........k.",
			"..k...........k.",
			"..k.mm..uU..cc.k",
			"..kkkkkkkkkkkkkk",
			"..kjjjjjjjjjjjjk",
			"..kjjjjjjjjjjjjk",
			"..KKKKKKKKKKKKKK",
			"................",
			"................",
			"................",
			"................",
		}
	case "bridge":
		return []string{
			"................",
			"................",
			"................",
			"kkkkkkkkkkkkkkkk",
			"K..K..K..K..K..K",
			"jjjjjjjjjjjjjjjj",
			"jKjjjKjjjKjjjKjj",
			"jjjjjjjjjjjjjjjj",
			"jjjKjjjKjjjKjjjK",
			"jjjjjjjjjjjjjjjj",
			"kkkkkkkkkkkkkkkk",
			"K..K..K..K..K..K",
			"................",
			"................",
			"................",
			"................",
		}
	case "chapel":
		return []string{
			".......m........",
			"......mmm.......",
			".......m........",
			"......oOo.......",
			".....oOooo......",
			"....oOooooo.....",
			"...oOoooooooo...",
			"..ppppppppppppp.",
			"...ssssssssss...",
			"...szzzzzzzzs...",
			"...szznnnnzzs...",
			"...szznnnnzzs...",
			"...szzzzzzzzs...",
			"...szzzxxzzzs...",
			"...SSSSxxSSSS...",
			"................",
		}
	case "townhall":
		return []string{
			".......c........",
			".......cc.......",
			".......a........",
			"....oooaooooo...",
			"...oOoooooooOo..",
			"..oOoooooooooOo.",
			".pppppppppppppp.",
			".ssssssssssssss.",
			".sznnzznnzznnzs.",
			".sznnzznnzznnzs.",
			".szzzzzzzzzzzzs.",
			".sznnzzxxzznnzs.",
			".szzzzzxxzzzzzs.",
			".SSSSSSxxSSSSSS.",
			"................",
			"................",
		}
	case "statue":
		return []string{
			"................",
			".......mm.......",
			".......mm.......",
			"......mmmm......",
			".....m.mm.m.....",
			".......mm.......",
			".......mm.......",
			"......m..m......",
			"......m..m......",
			".....zzzzzz.....",
			".....szzzzs.....",
			".....szzzzs.....",
			"....ssssssss....",
			"....SSSSSSSS....",
			"................",
			"................",
		}
	case "scaffold":
		return []string{
			"................",
			"................",
			"..b..........b..",
			"..bbbbbbbbbbbb..",
			"..b..b....b..b..",
			"..b..b....b..b..",
			"..bbbbbbbbbbbb..",
			"..b..b....b..b..",
			"..b..kkkk.b..b..",
			"..b..kjjk.b..b..",
			"..bbbbbbbbbbbb..",
			"..b..b....b..b..",
			"..b..b....b..b..",
			".BBBBBBBBBBBBBB.",
			"................",
			"................",
		}
	case "folk":
		return []string{
			"................",
			"................",
			"................",
			"................",
			"................",
			".......HH.......",
			"......HEEH......",
			".......EE.......",
			"......iiii......",
			".....iiiiii.....",
			".....EiiiiE.....",
			"......JJJJ......",
			"......J..J......",
			"......J..J......",
			"......a..a......",
			"................",
		}
	case "sun":
		return []string{
			"................",
			".......m........",
			"...m...m...m....",
			"....m.....m.....",
			"......mmm.......",
			".....mmmmm......",
			"..mm.mmmmm.mm...",
			".....mmmmm......",
			"......mmm.......",
			"....m.....m.....",
			"...m...m...m....",
			".......m........",
			"................",
			"................",
			"................",
			"................",
		}
	case "moon":
		return []string{
			"................",
			"................",
			"......zzz.......",
			".....zzz........",
			"....zzz.........",
			"....zzz.........",
			"....zzz.........",
			"....zzzz........",
			".....zzzzz......",
			"......zzz.......",
			"................",
			"................",
			"................",
			"................",
			"................",
			"................",
		}
	case "cloud":
		return []string{
			"................",
			"................",
			"................",
			"................",
			"......eeee......",
			"....eeeeeeee....",
			"..eeeeeeeeeeee..",
			".qeeeeeeeeeeeeq.",
			"..qqqqqqqqqqqq..",
			"................",
			"................",
			"................",
			"................",
			"................",
			"................",
			"................",
		}
	case "merchant":
		return []string{
			"................",
			"................",
			".....cccccc.....",
			"....cececeec....",
			"...cecececeec...",
			"...cecececeec...",
			"..mmmmmmmmmmmm..",
			"..kkkkkkkkkkkk..",
			"..kjjjjmmjjjjk..",
			"..kjjjjjjjjjjk..",
			"..KKKKKKKKKKKK..",
			"...aa......aa...",
			"..aKaa....aKaa..",
			"...aa......aa...",
			"................",
			"................",
		}
	case "soil":
		return []string{
			"................",
			"..ffffffffffff..",
			".fFFFFFFFFFFFFf.",
			".ffffffffffffff.",
			".fFFFFFFFFFFFFf.",
			".ffffffffffffff.",
			".fFFFFFFFFFFFFf.",
			".ffffffffffffff.",
			".fFFFFFFFFFFFFf.",
			".ffffffffffffff.",
			".fFFFFFFFFFFFFf.",
			".ffffffffffffff.",
			".fFFFFFFFFFFFFf.",
			"..FFFFFFFFFFFF..",
			"................",
			"................",
		}
	case "soil_wet":
		return []string{
			"................",
			"..dddddddddddd..",
			".dDDDDDDDDDDDDd.",
			".dddddddddddddd.",
			".dDDDDDDDDDDDDd.",
			".dddddddddddddd.",
			".dDDDDDDDDDDDDd.",
			".dddddddddddddd.",
			".dDDDDDDDDDDDDd.",
			".dddddddddddddd.",
			".dDDDDDDDDDDDDd.",
			".dddddddddddddd.",
			".dDDDDDDDDDDDDd.",
			"..DDDDDDDDDDDD..",
			"................",
			"................",
		}
	case "sprout":
		return []string{
			"................",
			"................",
			"................",
			"....l.......l...",
			"...ltl.....ltl..",
			"....t.......t...",
			"................",
			"................",
			".......l........",
			"......ltl.......",
			"...l...t....l...",
			"..ltl......ltl..",
			"...t........t...",
			"................",
			"................",
			"................",
		}
	case "growing":
		return []string{
			"................",
			"................",
			"...l....l....l..",
			"..ltl..ltl..ltl.",
			"...t....t....t..",
			"...T....T....T..",
			"................",
			"..l....l....l...",
			".ltl..ltl..ltl..",
			"..t....t....t...",
			"..T....T....T...",
			"....l......l....",
			"...ltl....ltl...",
			"....T......T....",
			"................",
			"................",
		}
	case "turnip":
		return []string{
			"................",
			"...l.l....l.l...",
			"....t......t....",
			"...vvv....vvv...",
			"..veeev..veeev..",
			"...eee....eee...",
			"....e......e....",
			"................",
			"......l.l.......",
			"..l.l..t...l.l..",
			"...t..vvv...t...",
			"..vvvveeev.vvv..",
			".veeev.eeeveeev.",
			"..eee......eee..",
			"................",
			"................",
		}
	case "wheat":
		return []string{
			"................",
			"..m..m..m..m..m.",
			".mpmmpmmpmmpmmp.",
			".mmmpmmmpmmmpmm.",
			"..u..u..u..u..u.",
			"..U..U..U..U..U.",
			".m..m..m..m..m..",
			"mpmmpmmpmmpmmpm.",
			"mmmpmmmpmmmpmmm.",
			".u..u..u..u..u..",
			".U..U..U..U..U..",
			"..m..m..m..m..m.",
			".mpmmpmmpmmpmmp.",
			"..U..U..U..U..U.",
			"................",
			"................",
		}
	case "pumpkin":
		return []string{
			"................",
			".....t..........",
			"...ggTgg........",
			"..gGgggGg..t....",
			"..gGgggGgggTgg..",
			"...ggggggGgggGg.",
			"........gGgggGg.",
			"....t....ggggg..",
			"..ggTgg.........",
			".gGgggGg...t....",
			".gGgggGg.ggTgg..",
			"..ggggg.gGgggGg.",
			"........gGgggGg.",
			".........ggggg..",
			"................",
			"................",
		}
	case "sunberry":
		return []string{
			"................",
			"....tlt...tlt...",
			"...tctlt.tmtlt..",
			"..tltttltltttlt.",
			"..tTmtTttTctTtt.",
			"...TTTt...TTTt..",
			"................",
			".......tlt......",
			"..tlt.tctlt.tlt.",
			".tmtltltttltctlt",
			".lttTttTmtTtlttT",
			"..TTTt.TTTt.TTT.",
			"................",
			"................",
			"................",
			"................",
		}
	case "stump":
		return []string{
			"................",
			"................",
			"................",
			"................",
			"................",
			"................",
			"................",
			".....kkkkkk.....",
			"....kjjjjjjk....",
			"....kjjkkjjk....",
			"....bbbbbbbb....",
			"....bbBbbBbb....",
			"...bbbBbbBbbb...",
			"..bb..BBBB..j...",
			"..........j.....",
			"................",
		}
	case "sapling":
		return []string{
			"................",
			"................",
			"................",
			"................",
			"................",
			"......llll......",
			".....lttttT.....",
			".....lttttT.....",
			"......tTTt......",
			".......bB.......",
			".......bB.......",
			"......bbBB......",
			"................",
			"................",
			"................",
			"................",
		}
	case "manor":
		return []string{
			"...........SS...",
			".....oooo..SS...",
			"....oOmmOo.SS...",
			"...oOooooOoSS...",
			"..oOooooooOo....",
			".oOooooooooOo...",
			"pppppppppppppppp",
			".ssssssssssssss.",
			".sznnzznnzznnzs.",
			".sznnzznnzznnzs.",
			".szzzzzzzzzzzzs.",
			".sznnzzxxzznnzs.",
			".szzzzzxxzzzzzs.",
			".SSSSSSxxSSSSSS.",
			".mmmmmmmmmmmmmm.",
			"................",
		}
	}
	return nil
}

func allSpriteNames() []string {
	return []string{"mountain", "flowers", "tree", "rocks", "house", "field", "well", "sawmill", "quarry", "windmill", "sails", "tavern", "market", "bridge", "chapel", "townhall", "statue", "scaffold", "folk", "sun", "moon", "cloud", "merchant", "soil", "soil_wet", "sprout", "growing", "turnip", "wheat", "pumpkin", "sunberry", "stump", "sapling", "manor"}
}

// kindSpriteName returns the sprite name of each building kind.
func kindSpriteName(k int) string {
	switch k {
	case House:
		return "house"
	case Field:
		return "field"
	case Well:
		return "well"
	case Sawmill:
		return "sawmill"
	case Quarry:
		return "quarry"
	case Windmill:
		return "windmill"
	case Tavern:
		return "tavern"
	case Market:
		return "market"
	case Bridge:
		return "bridge"
	case Chapel:
		return "chapel"
	case TownHall:
		return "townhall"
	case Statue:
		return "statue"
	}
	return ""
}
