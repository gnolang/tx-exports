package ironhearth_v5

const MaxWaves = 100

type BossBlueprint struct {
	Name      string
	Subtitle  string
	Archetype string
}

var actNames = [10]string{
	"Act I: The Tavern Cellar",
	"Act II: The Smoldering Foundry",
	"Act III: The Emerald Underroot",
	"Act IV: The Sunken Cistern",
	"Act V: The Gilded Catacombs",
	"Act VI: The Frostbite Gallery",
	"Act VII: The Obsidian Spire",
	"Act VIII: The Clockwork Crypt",
	"Act IX: The Astral Rift",
	"Act X: The Ironhearth Sanctum",
}

var bossRoster = [MaxWaves]BossBlueprint{
	// Act I: The Tavern Cellar (1-10)
	{Name: "Cindermaw Drake", Subtitle: "Tavern Cellar Wyrmling", Archetype: "drake"},
	{Name: "Grimforge Golem", Subtitle: "Obsidian Anvil Sentinel", Archetype: "golem"},
	{Name: "Hollow Crown Lich", Subtitle: "Sovereign of Ash", Archetype: "lich"},
	{Name: "Abyssal Tavern Wyrm", Subtitle: "Deepcellar Elder", Archetype: "wyrm"},
	{Name: "Sootwing Hatchling", Subtitle: "Chimney Ember Stalker", Archetype: "drake"},
	{Name: "Caskbound Colossus", Subtitle: "Iron-Hooped Cellar Warden", Archetype: "golem"},
	{Name: "Maltbone Necromancer", Subtitle: "Keeper of Soured Vintages", Archetype: "lich"},
	{Name: "Gutterfang Serpent", Subtitle: "Subterranean Drain Coil", Archetype: "wyrm"},
	{Name: "Brazierclaw Scalding", Subtitle: "Hearthfire Winged Scourge", Archetype: "drake"},
	{Name: "Valkor the Cellar Lord", Subtitle: "Act I Milestone Tyrant", Archetype: "golem"},

	// Act II: The Smoldering Foundry (11-20)
	{Name: "Ashveil Wraithking", Subtitle: "Lord of Cold Furnaces", Archetype: "lich"},
	{Name: "Slagburrow Leviathan", Subtitle: "Molten Trench Devourer", Archetype: "wyrm"},
	{Name: "Pyrecrest Flayer", Subtitle: "Bellows-Born Sky Hunter", Archetype: "drake"},
	{Name: "Anvilheart Juggernaut", Subtitle: "Hammered Steel Monolith", Archetype: "golem"},
	{Name: "Cindertome Archon", Subtitle: "Scribe of Scorched Runes", Archetype: "lich"},
	{Name: "Crucible Maw", Subtitle: "Eater of Liquid Iron", Archetype: "wyrm"},
	{Name: "Sparktalon Matriarch", Subtitle: "Broodmother of the Flue", Archetype: "drake"},
	{Name: "Brimstone Automaton", Subtitle: "Sulfur-Fueled Bastion", Archetype: "golem"},
	{Name: "Pale Smelter Shade", Subtitle: "Ghost of the First Smith", Archetype: "lich"},
	{Name: "Ignisrex the Forgebreaker", Subtitle: "Act II Milestone Tyrant", Archetype: "wyrm"},

	// Act III: The Emerald Underroot (21-30)
	{Name: "Briarscale Glider", Subtitle: "Thorn-Winged Canopy Fiend", Archetype: "drake"},
	{Name: "Mossplate Titan", Subtitle: "Ancient Pillar of Loam", Archetype: "golem"},
	{Name: "Sporecrown Hierophant", Subtitle: "Oracle of the Blighted Oak", Archetype: "lich"},
	{Name: "Rootcoil Basilisk", Subtitle: "Strangler of Stone Arches", Archetype: "wyrm"},
	{Name: "Venomglint Wyvern", Subtitle: "Jade-Fang Ravine Terror", Archetype: "drake"},
	{Name: "Verdant Cairnbound", Subtitle: "Runed Dolmen Guardian", Archetype: "golem"},
	{Name: "Witherbranch Seer", Subtitle: "Whisperer in Dead Bark", Archetype: "lich"},
	{Name: "Mirejaw Hydra", Subtitle: "Seven-Lair Bog Crawler", Archetype: "wyrm"},
	{Name: "Fernblade Skyterror", Subtitle: "Razorleaf Gale Drake", Archetype: "drake"},
	{Name: "Sylvarok the Root Sovereign", Subtitle: "Act III Milestone Tyrant", Archetype: "lich"},

	// Act IV: The Sunken Cistern (31-40)
	{Name: "Brinecoil Eel-King", Subtitle: "Flooded Vault Sovereign", Archetype: "wyrm"},
	{Name: "Tidecrest Snapper", Subtitle: "Salt-Mist Winged Predator", Archetype: "drake"},
	{Name: "Coralclad Sentinel", Subtitle: "Barnacle-Armored Bulwark", Archetype: "golem"},
	{Name: "Drowned Cantor", Subtitle: "Choirmaster of the Deep Well", Archetype: "lich"},
	{Name: "Abyssmouth Lamprey", Subtitle: "Lantern-Eyed Trench Horror", Archetype: "wyrm"},
	{Name: "Stormfin Skydrake", Subtitle: "Tempest Basin Marauder", Archetype: "drake"},
	{Name: "Basalt Lockkeeper", Subtitle: "Sluicegate Stone Behemoth", Archetype: "golem"},
	{Name: "Kelpbound Prelate", Subtitle: "Saint of Sunken Bells", Archetype: "lich"},
	{Name: "Riptide Ouroboros", Subtitle: "Endless Whirlpool Coil", Archetype: "wyrm"},
	{Name: "Thalassor the Depthwarden", Subtitle: "Act IV Milestone Tyrant", Archetype: "drake"},

	// Act V: The Gilded Catacombs (41-50)
	{Name: "Bullion Hulk", Subtitle: "Smelted Tribute Construct", Archetype: "golem"},
	{Name: "Taxman Ossuary", Subtitle: "Collector of Final Debts", Archetype: "lich"},
	{Name: "Coinscale Hoardwyrm", Subtitle: "Sleeper Under Vaults", Archetype: "wyrm"},
	{Name: "Aurelia the Brasswing", Subtitle: "Clockwork Treasury Drake", Archetype: "drake"},
	{Name: "Crownvault Gargoyle", Subtitle: "Gilded Crypt Watchman", Archetype: "golem"},
	{Name: "Sovereign Midas-Shade", Subtitle: "Cursed Hand of Amber", Archetype: "lich"},
	{Name: "Giltfang Lindworm", Subtitle: "Devourer of Signet Rings", Archetype: "wyrm"},
	{Name: "Sunforged Screecher", Subtitle: "Gleaming Chandelier Terror", Archetype: "drake"},
	{Name: "Onyx Vaultbreaker", Subtitle: "Seal-Crushing Relic Giant", Archetype: "golem"},
	{Name: "Aurexion the Mint Emperor", Subtitle: "Act V Milestone Tyrant", Archetype: "lich"},

	// Act VI: The Frostbite Gallery (51-60)
	{Name: "Glacierjaw Worm", Subtitle: "Tunneler of Rime Caverns", Archetype: "wyrm"},
	{Name: "Hoarfrost Swooper", Subtitle: "Icicle-Tipped Gale Hunter", Archetype: "drake"},
	{Name: "Permafrost Warden", Subtitle: "Frozen Obelisk Walker", Archetype: "golem"},
	{Name: "Chillmarrow Canticle", Subtitle: "Bard of the Silent Blizzard", Archetype: "lich"},
	{Name: "Rimebelly Kraken", Subtitle: "Sub-Zero Rift Stalker", Archetype: "wyrm"},
	{Name: "Sleetwing Ravager", Subtitle: "Hailstorm Peak Drifter", Archetype: "drake"},
	{Name: "Cryostone Bastion", Subtitle: "Shard-Crowned Ice Giant", Archetype: "golem"},
	{Name: "Shiverthrone Magus", Subtitle: "Archmage of Pale Winter", Archetype: "lich"},
	{Name: "Borealis Greatwyrm", Subtitle: "Sky-Ribbon Frost Serpent", Archetype: "wyrm"},
	{Name: "Kaldryx the Winter Fang", Subtitle: "Act VI Milestone Tyrant", Archetype: "drake"},

	// Act VII: The Obsidian Spire (61-70)
	{Name: "Glasshide Colossus", Subtitle: "Volcanic Mirror Golem", Archetype: "golem"},
	{Name: "Vespera the Bone-Scribe", Subtitle: "Archivist of Forbidden Oaths", Archetype: "lich"},
	{Name: "Shadowcoil Dreadwyrm", Subtitle: "Spire-Encircling Phantom", Archetype: "wyrm"},
	{Name: "Nightflare Raptor", Subtitle: "Eclipse-Winged Sentinel", Archetype: "drake"},
	{Name: "Gravestone Engine", Subtitle: "Tower-Bound Siege Relic", Archetype: "golem"},
	{Name: "Malakor the Dusk Prophet", Subtitle: "Herald of Sinking Moons", Archetype: "lich"},
	{Name: "Voidtrench Viper", Subtitle: "Crevice-Born Null Fang", Archetype: "wyrm"},
	{Name: "Umbracrest Tyrant", Subtitle: "Crown of the Upper Battlement", Archetype: "drake"},
	{Name: "Shaleborn Dreadnought", Subtitle: "Living Rampart of Night", Archetype: "golem"},
	{Name: "Noctyris the Spire Queen", Subtitle: "Act VII Milestone Tyrant", Archetype: "lich"},

	// Act VIII: The Clockwork Crypt (71-80)
	{Name: "Pendulum Greatserpent", Subtitle: "Coiled Brass Time-Eater", Archetype: "wyrm"},
	{Name: "Cogwing Harrier", Subtitle: "Spring-Driven Vault Drake", Archetype: "drake"},
	{Name: "Chrono-Anvil Titan", Subtitle: "Keeper of the Tenth Chime", Archetype: "golem"},
	{Name: "Ticking Pharaoh", Subtitle: "Wound-Up Automaton Lich", Archetype: "lich"},
	{Name: "Mainspring Leviathan", Subtitle: "Breaker of Gear-Shafts", Archetype: "wyrm"},
	{Name: "Escapement Shrike", Subtitle: "Razor-Dialed Sky Construct", Archetype: "drake"},
	{Name: "Torsion Monolith", Subtitle: "Iron Pendulum Guardian", Archetype: "golem"},
	{Name: "Hourglass Sovereign", Subtitle: "Master of Reversed Sand", Archetype: "lich"},
	{Name: "Astrolabe Coiler", Subtitle: "Orbit-Crushing Brass Wyrm", Archetype: "wyrm"},
	{Name: "Horologus the Epoch Engine", Subtitle: "Act VIII Milestone Tyrant", Archetype: "golem"},

	// Act IX: The Astral Rift (81-90)
	{Name: "Starshard Glider", Subtitle: "Nebula-Forged Comet Drake", Archetype: "drake"},
	{Name: "Meteorite Idol", Subtitle: "Fallen Crater Colossus", Archetype: "golem"},
	{Name: "Voidstar Prelate", Subtitle: "Priest of Dying Suns", Archetype: "lich"},
	{Name: "Quasar World-Eater", Subtitle: "Drifter Between Realms", Archetype: "wyrm"},
	{Name: "Solaris Dreadwing", Subtitle: "Corona-Plated Sky Terror", Archetype: "drake"},
	{Name: "Gravity Well Guardian", Subtitle: "Dense-Core Rift Construct", Archetype: "golem"},
	{Name: "Eclipse Necrolord", Subtitle: "Binder of Dark Constellations", Archetype: "lich"},
	{Name: "Singularity Wyrm", Subtitle: "Folded-Space Devourer", Archetype: "wyrm"},
	{Name: "Supernova Broodlord", Subtitle: "Heart of the Shattered Sky", Archetype: "drake"},
	{Name: "Aetherion the Rift Weaver", Subtitle: "Act IX Milestone Tyrant", Archetype: "lich"},

	// Act X: The Ironhearth Sanctum (91-100)
	{Name: "Primordial Hearthgolem", Subtitle: "First Pillar of the Realm", Archetype: "golem"},
	{Name: "Grand Inquisitor Ash", Subtitle: "Judge of Fallen Guilds", Archetype: "lich"},
	{Name: "Genesis Cinderwyrm", Subtitle: "Ember of the Zero Block", Archetype: "wyrm"},
	{Name: "Dragonlord Kaelthar", Subtitle: "Marshal of the Emerald Flame", Archetype: "drake"},
	{Name: "Sanctum World-Anvil", Subtitle: "Unbroken Core of Ironhearth", Archetype: "golem"},
	{Name: "High Lich Morvath", Subtitle: "Keeper of the Final Ledger", Archetype: "lich"},
	{Name: "Cataclysmic Jormung", Subtitle: "Ring-Breaker of Onyx", Archetype: "wyrm"},
	{Name: "Apex Drake Velgor", Subtitle: "Scourge of a Hundred Waves", Archetype: "drake"},
	{Name: "Eternity Vault Titan", Subtitle: "Last Gatekeeper of the Crown", Archetype: "golem"},
	{Name: "Ironhearth Prime, Eternal Wyrm", Subtitle: "Final Wave 100 Apex Sovereign", Archetype: "wyrm"},
}

func normalizeWave(wave int) int {
	if wave < 1 {
		return 1
	}
	if wave > MaxWaves {
		return ((wave - 1) % MaxWaves) + 1
	}
	return wave
}

func getBossBlueprint(wave int) BossBlueprint {
	w := normalizeWave(wave)
	return bossRoster[w-1]
}

func actTitleForWave(wave int) string {
	w := normalizeWave(wave)
	return actNames[(w-1)/10]
}

func bossMaxHPForWave(wave int) int64 {
	w := normalizeWave(wave)
	switch w {
	case 1:
		return 1200
	case 2:
		return 2800
	case 3:
		return 5500
	case 4:
		return 7500
	case MaxWaves:
		return 750000
	default:
		n := int64(w - 4)
		raw := int64(7500) + n*1800 + n*n*45
		if w%10 == 0 {
			raw = (raw * 125) / 100
		}
		return ((raw + 50) / 100) * 100
	}
}
