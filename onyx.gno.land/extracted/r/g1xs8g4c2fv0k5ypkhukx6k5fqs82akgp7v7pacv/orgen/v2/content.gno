package orgen

// Content is plain data: small tables that encounters point into by index.
// Forged encounters store only indexes, so storage stays tiny and nothing a
// player sends is ever rendered as free text.

// Kind is the approach a choice takes. Items add +1 to rolls of their kind.
type Kind int

const (
	KindFight Kind = iota
	KindSneak
	KindWits
	KindLuck // no item helps; pure dice
)

var kindNames = []string{"Fight", "Sneak", "Wits", "Luck"}

func (k Kind) String() string {
	if int(k) < 0 || int(k) >= len(kindNames) {
		return "?"
	}
	return kindNames[k]
}

// Item is something the hero carries. Index 0 of the table is item #1.
type Item struct {
	Name string
	Kind Kind
}

var items = []Item{
	{"Rusty Sword", KindFight},  // 1
	{"Oak Shield", KindFight},   // 2
	{"Ember Axe", KindFight},    // 3
	{"War Horn", KindFight},     // 4
	{"Soft Boots", KindSneak},   // 5
	{"Smoke Pouch", KindSneak},  // 6
	{"Shadow Cloak", KindSneak}, // 7
	{"Lockpicks", KindSneak},    // 8
	{"Lantern", KindWits},       // 9
	{"Old Map", KindWits},       // 10
	{"Sage's Charm", KindWits},  // 11
	{"Bard's Lute", KindWits},   // 12
}

// Item numbers used by the base encounters, for readability.
const (
	itemNone = iota
	itemRustySword
	itemOakShield
	itemEmberAxe
	itemWarHorn
	itemSoftBoots
	itemSmokePouch
	itemShadowCloak
	itemLockpicks
	itemLantern
	itemOldMap
	itemSagesCharm
	itemBardsLute
)

// Foe is a forge part.
type Foe struct {
	Name   string
	Damage int
	Lair   string
}

var foes = []Foe{
	{"Cave Rat", 1, "Something small and hungry scratches in the dark."},
	{"Goblin", 2, "A goblin grins, all teeth and bad intentions."},
	{"Skeleton", 2, "Old bones stand up and remember how to hate."},
	{"Giant Spider", 3, "Silk glitters across the passage. Something waits on it."},
	{"Bog Witch", 3, "A cracked voice hums from a cauldron that should not be here."},
	{"Ogre", 4, "An ogre sits in the corridor like a boulder with opinions."},
	{"Wraith", 4, "The torchlight bends away from a shape that is not there."},
	{"Basilisk", 5, "Stone statues line the hall. Their faces are all surprised."},
	{"Troll", 5, "A troll is chewing something. It stops to look at you."},
	{"Lich", 6, "A crowned corpse turns a page in a book of names."},
	{"Wyrm", 7, "The floor is warm. The floor is breathing."},
	{"Nameless Thing", 8, "There is no word for what is down here. It has heard yours."},
}

// Bands group depths so encounters fit how deep the hero is.
const (
	BandShallow = 0 // depth 0-3
	BandDeep    = 1 // depth 4-7
	BandAbyss   = 2 // depth 8+
)

var bandNames = []string{"Shallows", "Deeps", "Abyss"}

func bandOf(depth int) int {
	switch {
	case depth >= 8:
		return BandAbyss
	case depth >= 4:
		return BandDeep
	default:
		return BandShallow
	}
}

// Risk is a forge part.
var riskNames = []string{"low", "medium", "high"}

// Hero names are rolled at birth from these tables.
var heroNames = []string{
	"Brannoc", "Ilsa", "Tamsin", "Odo", "Maelis", "Corwin",
	"Fenna", "Hobb", "Yarrow", "Sigrun", "Pell", "Wren",
}

var heroEpithets = []string{
	"the Twice-Warned", "of the Short Straw", "the Unlikely", "Lanternjaw",
	"the Volunteered", "Who Was Outvoted", "the Borrowed", "Second-Choice",
	"the Well-Meaning", "of Many Hands", "the Last Round", "Mostly Brave",
}

// Effect changes the hero. Item 0 means no item; n means items[n-1].
type Effect struct {
	HP       int
	Gold     int
	Depth    int
	Item     int
	LoseItem bool
}

// Choice is one option in an encounter. Dice "" means it always succeeds.
type Choice struct {
	Label    string
	Kind     Kind
	Dice     string
	DC       int
	Win      Effect
	WinText  string
	Lose     Effect
	LoseText string
}

// Encounter is one card in the deck.
type Encounter struct {
	ID      int
	Title   string
	Text    string
	Band    int
	Choices []Choice
	Forger  address // empty for base encounters
	ForgeID int     // 0 for base encounters
}

func auto(label string, e Effect, text string) Choice {
	return Choice{Label: label, Kind: KindLuck, Win: e, WinText: text}
}

func check(label string, k Kind, dice string, dc int, win Effect, winText string, lose Effect, loseText string) Choice {
	return Choice{Label: label, Kind: k, Dice: dice, DC: dc, Win: win, WinText: winText, Lose: lose, LoseText: loseText}
}

// baseEncounters is the deck the game starts with.
func baseEncounters() []Encounter {
	return []Encounter{
		// ── Shallows ────────────────────────────────────────────────
		{Title: "The Cellar Door", Band: BandShallow,
			Text: "The Lantern House's cellar stairs go down further than any cellar should. A door blocks the way.",
			Choices: []Choice{
				check("Kick it open", KindFight, "2d6", 7, Effect{Depth: 1, Gold: 2}, "The door gives. Beyond it: stairs, and a dropped purse.", Effect{HP: -2, Depth: 1}, "The door gives, and so does a shoulder."),
				check("Pick the lock", KindSneak, "2d6", 8, Effect{Depth: 1, Gold: 4}, "Click. Someone hid their savings behind it.", Effect{HP: -1}, "A needle trap. Of course."),
				check("Listen first", KindWits, "2d6", 6, Effect{Depth: 1, HP: 1}, "Only wind. The hero walks through, calm.", Effect{Depth: 1, HP: -1}, "Something listened back."),
			}},
		{Title: "The Rat King's Toll", Band: BandShallow,
			Text: "A rat wearing a bottle-cap crown blocks the tunnel. His court squeaks for tribute.",
			Choices: []Choice{
				auto("Pay 3 gold", Effect{Gold: -3, Depth: 1}, "The king bites each coin and waves the hero through."),
				check("Fight the court", KindFight, "2d6", 8, Effect{Gold: 3, Depth: 1}, "The crown rolls away. So does the treasury.", Effect{HP: -3}, "There were more rats than anyone counted."),
				check("Out-talk him", KindWits, "2d6", 9, Effect{Depth: 1, Item: itemOldMap}, "The king, flattered, gifts an old map.", Effect{HP: -1, Gold: -1}, "He was not flattered. He was hungry."),
			}},
		{Title: "A Lantern Left Burning", Band: BandShallow,
			Text: "On a ledge above a drop, a lantern burns all by itself.",
			Choices: []Choice{
				check("Take it", KindSneak, "2d6", 7, Effect{Item: itemLantern}, "It is warm, and it is ours now.", Effect{HP: -2}, "It was bait. The ledge was not a ledge."),
				auto("Leave it", Effect{Depth: 1}, "Some lights are not for us. The hero walks on."),
				check("Follow its light", KindWits, "2d6", 8, Effect{Depth: 2}, "The light shows a shortcut two floors down.", Effect{HP: -2, Depth: 1}, "The light shows a shortcut. And a fall."),
			}},
		{Title: "The Mushroom Ring", Band: BandShallow,
			Text: "Pale mushrooms grow in a perfect circle. They smell like bread.",
			Choices: []Choice{
				check("Eat one", KindLuck, "1d6", 4, Effect{HP: 4}, "Delicious. Restorative. Slightly glowing.", Effect{HP: -3}, "The hero sees colours that do not exist."),
				check("Step around", KindSneak, "2d6", 6, Effect{Depth: 1}, "Carefully, carefully. Nothing wakes.", Effect{HP: -1, Depth: 1}, "A spore cloud. Coughing for an hour."),
				check("Harvest them", KindWits, "2d6", 8, Effect{Gold: 3}, "Alchemists pay well for these.", Effect{HP: -2}, "They bite."),
			}},
		{Title: "Goblins at Cards", Band: BandShallow,
			Text: "Three goblins play cards on an upturned shield. They deal the hero in without asking.",
			Choices: []Choice{
				check("Play a hand", KindWits, "2d6", 8, Effect{Gold: 5}, "A full house. The goblins sulk.", Effect{Gold: -3}, "Goblins cheat. Everyone knows goblins cheat."),
				check("Flip the table", KindFight, "2d6", 7, Effect{Depth: 1, Item: itemRustySword}, "Cards everywhere. A sword left behind.", Effect{HP: -3}, "Goblins also stab."),
				check("Sneak past", KindSneak, "2d6", 6, Effect{Depth: 1}, "They are too busy arguing to notice.", Effect{HP: -1, Depth: 1}, "One notices. Only one, luckily."),
			}},
		{Title: "The Old Well", Band: BandShallow,
			Text: "A dry well in the middle of a cave. Coins glint at the bottom. A rope still hangs.",
			Choices: []Choice{
				check("Climb down", KindSneak, "2d6", 8, Effect{Depth: 2}, "The well is a door. Two floors down, fast.", Effect{HP: -3, Depth: 1}, "The rope was older than it looked."),
				auto("Toss a coin and wish", Effect{Gold: -1, HP: 2}, "The well sighs. The hero feels better."),
				check("Haul up the bucket", KindFight, "2d6", 7, Effect{Item: itemOakShield}, "In the bucket: a shield. Who puts a shield in a bucket?", Effect{HP: -1}, "Rope burn."),
			}},

		{Title: "The Sleeping Guard", Band: BandShallow,
			Text: "A guard snores on a stool. A ring of keys hangs from his belt.",
			Choices: []Choice{
				check("Lift the keys", KindSneak, "2d6", 8, Effect{Depth: 1, Item: itemLockpicks}, "The keys open a side door. A set of picks hangs beside it.", Effect{HP: -2}, "He wakes up grumpy, and armed."),
				check("Tiptoe past", KindLuck, "1d6", 3, Effect{Depth: 1}, "He doesn't stir.", Effect{HP: -1, Depth: 1}, "He throws a boot without opening his eyes."),
				auto("Wake him with 2 gold", Effect{Gold: -2, Depth: 1}, "He pockets the coins and points the way down."),
			}},
		{Title: "The Toad Oracle", Band: BandShallow,
			Text: "A fat toad on a lily pad offers fortunes. A sign says: two gold, no refunds.",
			Choices: []Choice{
				auto("Pay 2 gold for a fortune", Effect{Gold: -2, HP: 3}, "Your future holds soup. The hero feels oddly better."),
				check("Ask for one free", KindWits, "2d6", 8, Effect{Item: itemSagesCharm}, "The toad admires the nerve and coughs up a charm.", Effect{Gold: -1}, "The toad takes a coin anyway. Nobody saw how."),
				check("Kiss it", KindLuck, "1d6", 5, Effect{Gold: 6}, "No prince. A ring falls out of its mouth, though.", Effect{HP: -2}, "Warts. At once."),
			}},
		{Title: "The Crumbling Stair", Band: BandShallow,
			Text: "The stairs fall away one step at a time, starting from the top.",
			Choices: []Choice{
				check("Jump for the landing", KindSneak, "2d6", 7, Effect{Depth: 2}, "A clean landing, two floors down.", Effect{HP: -3, Depth: 1}, "A landing. Not a clean one."),
				check("Brace the wall", KindFight, "2d6", 8, Effect{Depth: 1, Gold: 2}, "The wall holds. Coins shake loose from a crack.", Effect{HP: -2}, "The wall had other plans."),
				auto("Wait for the dust", Effect{HP: 1}, "The dust settles. So does the hero, for a short rest."),
			}},
		{Title: "The Lost Apprentice", Band: BandShallow,
			Text: "A wizard's apprentice sits on a crate, lost and trying hard not to cry.",
			Choices: []Choice{
				auto("Walk them home", Effect{Depth: -1, Item: itemLantern}, "Up a floor to the stairs. They insist the hero keep their lantern."),
				check("Ask for a spell", KindWits, "2d6", 8, Effect{HP: 3}, "A healing charm, only slightly singed.", Effect{HP: -2}, "It was a fire spell. They only know the one."),
				auto("Point the way and go", Effect{Depth: 1}, "The hero walks on. It doesn't feel good."),
			}},
		{Title: "The Tavern Ghost", Band: BandShallow,
			Text: "A ghost in an apron hovers over a full mug. It asks the hero to finish its last drink.",
			Choices: []Choice{
				check("Drink it", KindLuck, "1d6", 4, Effect{HP: 3}, "Ghost ale. Cold, and somehow kind.", Effect{HP: -2}, "Ghost ale has gone off for a hundred years."),
				check("Ask where it hid its tips", KindWits, "2d6", 7, Effect{Gold: 3, Depth: 1}, "Under the third step down. The ghost laughs and fades.", Effect{HP: -1}, "It hid them in a rat's nest. The rats remember."),
				check("Arm-wrestle it", KindFight, "2d6", 8, Effect{Item: itemWarHorn}, "Somehow the hero wins. The ghost hands over its old horn.", Effect{HP: -2}, "Ghosts don't tire."),
			}},
		{Title: "Bats!", Band: BandShallow,
			Text: "The ceiling moves. The ceiling is bats.",
			Choices: []Choice{
				check("Run for it", KindSneak, "2d6", 6, Effect{Depth: 1}, "Under the cloud and through the far arch.", Effect{HP: -2, Depth: 1}, "Through the arch, with company."),
				check("Swing the torch", KindFight, "2d6", 7, Effect{Depth: 1, Gold: 1}, "The cloud parts. Someone dropped a coin in the panic.", Effect{HP: -2}, "The bats are not impressed by the torch."),
				auto("Lie flat and wait", Effect{HP: -1}, "It takes an hour. Some bats are rude."),
			}},
		{Title: "The Pedlar's Cart", Band: BandShallow,
			Text: "A cart, a sleeping donkey and a sign: HONEST PRICES. The pedlar is nowhere to be seen.",
			Choices: []Choice{
				auto("Buy the boots (3 gold)", Effect{Gold: -3, Item: itemSoftBoots}, "The hero leaves three coins on the seat. The donkey watches."),
				check("Haggle with the donkey", KindWits, "2d6", 9, Effect{Item: itemSmokePouch}, "The donkey drives a fair bargain: a smoke pouch, free.", Effect{Gold: -1}, "The donkey drives a hard bargain."),
				auto("Leave it be", Effect{Depth: 1}, "Honest prices deserve an honest customer. Another day."),
			}},
		{Title: "The Puddle That Isn't", Band: BandShallow,
			Text: "A puddle in the floor reflects a ceiling that isn't this one.",
			Choices: []Choice{
				check("Step in", KindLuck, "1d6", 4, Effect{Depth: 2}, "The hero falls through and lands two floors down, dry.", Effect{HP: -2, Depth: 1}, "Through, and down, and onto a rock."),
				check("Fish in it", KindWits, "2d6", 7, Effect{Gold: 4}, "A purse comes up on the line, from wherever that is.", Effect{HP: -1}, "Something fished back."),
				auto("Step over it", Effect{Depth: 1}, "Some doors are better left closed."),
			}},

		// ── Deeps ───────────────────────────────────────────────────
		{Title: "The Bridge of Teeth", Band: BandDeep,
			Text: "A bridge made of jaws spans a chasm. They are not quite closed.",
			Choices: []Choice{
				check("Run across", KindSneak, "2d6", 9, Effect{Depth: 1, Gold: 2}, "Snap, snap, snap. Missed, missed, missed.", Effect{HP: -4, Depth: 1}, "The third jaw did not miss."),
				check("Smash the jaws", KindFight, "2d6", 10, Effect{Depth: 1, Item: itemEmberAxe}, "Under the last tooth: an axe that glows.", Effect{HP: -5}, "The bridge bites back."),
				auto("Find another way", Effect{HP: -1}, "Hours of walking. Sore feet, same floor."),
			}},
		{Title: "The Weeping Knight", Band: BandDeep,
			Text: "A knight in rusted armour kneels in the corridor, crying into his helmet.",
			Choices: []Choice{
				check("Challenge him", KindFight, "2d6", 10, Effect{Gold: 6, Depth: 1}, "He yields, and pays for the lesson.", Effect{HP: -5}, "He was crying because he always wins."),
				check("Ask his sorrow", KindWits, "2d6", 9, Effect{HP: 3, Item: itemSagesCharm}, "He tells his story and gives a charm for listening.", Effect{HP: -2}, "His story is long. The hero falls asleep on a spike."),
				check("Slip past", KindSneak, "2d6", 9, Effect{Depth: 1}, "He never looks up.", Effect{HP: -3}, "He looks up."),
			}},
		{Title: "The Flooded Hall", Band: BandDeep,
			Text: "Black water fills the hall to the ceiling, except for a thin ledge along the wall.",
			Choices: []Choice{
				check("Swim for it", KindFight, "2d6", 9, Effect{Depth: 1}, "Lungs burning, the hero surfaces on the far side.", Effect{HP: -4}, "Something in the water was swimming too."),
				check("Edge along the ledge", KindSneak, "2d6", 10, Effect{Depth: 1, Gold: 3}, "Along the ledge, a drowned purse.", Effect{HP: -3, Depth: 1}, "Splash."),
				auto("Wait for low tide", Effect{HP: 1}, "By morning the water drops. A little rest, no progress."),
			}},
		{Title: "The Merchant of Masks", Band: BandDeep,
			Text: "A merchant with a different face for every customer spreads a blanket of wares.",
			Choices: []Choice{
				auto("Buy the cloak (4 gold)", Effect{Gold: -4, Item: itemShadowCloak}, "The cloak drinks the light. The merchant smiles with someone else's mouth."),
				check("Rob him", KindSneak, "2d6", 11, Effect{Gold: 8}, "The purse comes away clean.", Effect{HP: -4, Gold: -2}, "Every mask turns to look."),
				check("Trade stories", KindWits, "2d6", 9, Effect{Item: itemBardsLute}, "A good story buys a lute.", Effect{Gold: -2}, "A bad story costs a fee."),
			}},
		{Title: "The Spider Gallery", Band: BandDeep,
			Text: "Webs hang like curtains in a long gallery. Each one holds a portrait of a past hero.",
			Choices: []Choice{
				check("Burn the webs", KindFight, "2d6", 9, Effect{Depth: 1}, "The gallery burns. The portraits seem relieved.", Effect{HP: -4}, "The webs burn. The spiders do not."),
				check("Tiptoe through", KindSneak, "2d6", 10, Effect{Depth: 1, Item: itemSmokePouch}, "A pouch of smoke, dropped by the last visitor.", Effect{HP: -5}, "A thread trembles. Then all of them do."),
				auto("Back away", Effect{Depth: -1, HP: 1}, "Up a floor to rest and think it over."),
			}},

		{Title: "The Toll Golem", Band: BandDeep,
			Text: "A stone golem fills the corridor. A slot in its chest is the size of a coin.",
			Choices: []Choice{
				auto("Pay 5 gold", Effect{Gold: -5, Depth: 1}, "Clunk, clunk, clunk, clunk, clunk. It steps aside."),
				check("Topple it", KindFight, "2d6", 10, Effect{Gold: 4, Depth: 1}, "It falls and spills everything anyone ever paid.", Effect{HP: -5}, "It falls. On the hero."),
				check("Ask its maker's name", KindWits, "2d6", 9, Effect{Depth: 1, Item: itemLockpicks}, "It has waited centuries to be asked. It gives a gift.", Effect{HP: -3}, "It doesn't remember, and is upset about it."),
			}},
		{Title: "The Fungal Feast", Band: BandDeep,
			Text: "A table laid for twelve, all of it mushrooms. The chairs have grown into the floor.",
			Choices: []Choice{
				check("Eat", KindLuck, "1d6", 4, Effect{HP: 5}, "A feast. The hero eats for twelve.", Effect{HP: -4}, "The twelfth guest was the meal."),
				check("Pocket the silver", KindSneak, "2d6", 9, Effect{Gold: 5}, "Real silver under the moss.", Effect{HP: -3}, "The chairs stand up."),
				auto("Walk on, hungry", Effect{Depth: 1, HP: -1}, "Down a floor, stomach growling."),
			}},

		// ── Abyss ───────────────────────────────────────────────────
		{Title: "The Hungry Door", Band: BandAbyss,
			Text: "A door with a mouth. \"Feed me something you love,\" it says.",
			Choices: []Choice{
				auto("Feed it an item", Effect{LoseItem: true, Depth: 2}, "It chews thoughtfully and swings wide. Two floors down."),
				check("Break it", KindFight, "2d6", 12, Effect{Depth: 1}, "Splinters and silence.", Effect{HP: -6}, "Doors in the abyss bite harder."),
				check("Riddle it", KindWits, "2d6", 11, Effect{Depth: 2, Gold: 5}, "Stumped, it pays the hero to leave.", Effect{HP: -4}, "It knew the answer. It always knows."),
			}},
		{Title: "The Bone Choir", Band: BandAbyss,
			Text: "Skeletons in robes sing a hymn with no tune. They leave a gap in the front row.",
			Choices: []Choice{
				check("Sing along", KindWits, "2d6", 11, Effect{HP: 5}, "Harmony. The bones weep and heal the hero.", Effect{HP: -5}, "Off key. Unforgivably off key."),
				check("Silence them", KindFight, "2d6", 12, Effect{Depth: 1, Gold: 6}, "The collection plate is full.", Effect{HP: -6}, "The choir has a percussion section."),
				check("Creep past", KindSneak, "2d6", 12, Effect{Depth: 1}, "Under the music, unheard.", Effect{HP: -5}, "A rest in the music. A creak in the floor."),
			}},
		{Title: "The Dragon's Ledger", Band: BandAbyss,
			Text: "A dragon sleeps on a ledger listing every coin it owns. It would notice one missing.",
			Choices: []Choice{
				check("Steal a page", KindSneak, "2d6", 13, Effect{Gold: 12}, "Twelve gold, and no record it ever existed.", Effect{HP: -8}, "The dragon was only pretending to sleep."),
				auto("Pay the toll (8 gold)", Effect{Gold: -8, Depth: 1}, "The dragon writes it down and waves the hero past."),
				check("Challenge it", KindFight, "2d6", 14, Effect{Gold: 20, Depth: 1}, "The Lantern House will sing about this one.", Effect{HP: -10}, "The Lantern House will sing about this one, too."),
			}},
		{Title: "The Mirror Hero", Band: BandAbyss,
			Text: "A mirror shows the hero, older and tired. The reflection steps out.",
			Choices: []Choice{
				check("Fight yourself", KindFight, "2d6", 12, Effect{Depth: 1, Item: itemWarHorn}, "The reflection yields its horn.", Effect{HP: -6}, "It knows every move."),
				check("Trade places", KindWits, "2d6", 12, Effect{HP: 6}, "The older self takes the wounds and wishes luck.", Effect{HP: -6}, "The older self takes the good years instead."),
				auto("Look away", Effect{Depth: 1, HP: -2}, "Some things are best not seen. It still hurts a little."),
			}},
		{Title: "The Last Lamp", Band: BandAbyss,
			Text: "At the bottom of everything, an unlit lamp and a flask of oil.",
			Choices: []Choice{
				check("Light it", KindWits, "2d6", 10, Effect{HP: 8}, "Warm light. The hero remembers the Lantern House.", Effect{HP: -3}, "The oil was something else."),
				check("Drink the oil", KindLuck, "1d6", 4, Effect{HP: 4}, "It tastes like courage.", Effect{HP: -6}, "It tastes like oil."),
				check("Press on in the dark", KindSneak, "2d6", 12, Effect{Depth: 2}, "Deeper than anyone has gone.", Effect{HP: -5, Depth: 1}, "Deeper, and bleeding."),
			}},
		{Title: "The Ferryman", Band: BandAbyss,
			Text: "A black river and a boat. The ferryman holds out a hand and says nothing.",
			Choices: []Choice{
				auto("Pay 6 gold", Effect{Gold: -6, Depth: 2}, "He rows without a word. The far shore is two floors down."),
				check("Swim", KindSneak, "2d6", 12, Effect{Depth: 2}, "The current is cold, but it goes the right way.", Effect{HP: -6}, "The river keeps what it can."),
				check("Ask him about the road", KindWits, "2d6", 11, Effect{HP: 4, Depth: 1}, "He speaks at last, and his words are a rest.", Effect{HP: -5}, "He answers. Nobody should hear that answer."),
			}},
	}
}
