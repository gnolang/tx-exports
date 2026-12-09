package balablu

// Starter encyclopedia, written for newcomers. Claim numbers in the page
// bodies ([#n]) match the order the claims are created below.

type seedClaim struct {
	page, text, rule string
	prior            int64
	url, quote       string
}

var seedClaims = []seedClaim{
	{"gno", "Gno smart contracts that keep state are called realms.",
		"FACT if the Gno docs call stateful Gno packages realms. BALABLU if they use another name.", 85,
		"https://docs.gno.land/builders/getting-started", "Use gno.land/r/… for realms (stateful) or gno.land/p/… for pure packages (stateless)."},
	{"gno", "Gno supports generics (type parameters).",
		"FACT if Gno code can use Go generics today. BALABLU if it cannot.", 30,
		"https://docs.gno.land/resources/go-gno-compatibility", "Generics are currently not implemented."},
	{"gno", "Gno targets the Go 1.17 language specification.",
		"FACT if the Gno docs say Gno targets the Go 1.17 spec. BALABLU if they name another version.", 55,
		"https://docs.gno.land/resources/go-gno-compatibility", "Gno targets the Go 1.17 language specification."},
	{"gnoland", "Gno.land was created by Jae Kwon, co-founder of Tendermint and Cosmos.",
		"FACT if Jae Kwon, co-founder of Tendermint and Cosmos, created Gno.land. BALABLU if someone else did.", 80,
		"https://dorahacks.io/hackathon/gnome-tavern/detail", "Gno.land is a Layer 1 smart contract platform built on Gno, an interpreted version of Go, developed by Jae Kwon, co-founder of Tendermint and Cosmos."},
	{"gnoland", "On Gno.land, every byte a package stores locks a storage deposit.",
		"FACT if the Gno docs say stored bytes lock a deposit. BALABLU if storage is free.", 60,
		"https://docs.gno.land/builders/getting-started", "Every byte of code and state your package adds locks 100ugnot."},
	{"the-great-wall", "You can see the Great Wall of China from the Moon with your naked eye.",
		"FACT if a person standing on the Moon can see the Great Wall without a telescope or zoom. BALABLU if they cannot.", 35,
		"https://www.nasa.gov/image-article/great-wall/", "The Great Wall of China, frequently billed as the only human-made object visible from space, generally is not, at least to the unaided eye in low Earth orbit."},
	{"the-great-wall", "The Great Wall's sections add up to more than 20,000 km.",
		"FACT if official surveys put the total length of all sections above 20,000 km. BALABLU if below.", 78,
		"https://en.wikipedia.org/wiki/Great_Wall_of_China", "A 2012 survey by China's State Administration of Cultural Heritage found that all sections of the Great Wall measure 21,196 km."},
	{"octopus", "An octopus has three hearts.",
		"FACT if a typical octopus has three hearts. BALABLU if it has another number.", 88,
		"https://ocean.si.edu/ocean-life/invertebrates/octopuses", "Octopuses have three hearts: two pump blood through the gills and one pumps it around the rest of the body."},
	{"octopus", "Octopus blood is blue.",
		"FACT if octopus blood is blue (it carries copper-based hemocyanin). BALABLU if it is another colour.", 84, "", ""},
	{"goldfish", "Goldfish only remember things for three seconds.",
		"FACT if studies show goldfish memory lasts about three seconds. BALABLU if they remember for much longer.", 26,
		"https://www.bbc.co.uk/news/science-environment-28066453", "Researchers trained goldfish to respond to sounds and lights and found they remembered the training for months, not seconds."},
	{"lightning", "Lightning never strikes the same place twice.",
		"FACT if lightning cannot strike the same spot more than once. BALABLU if a spot can be struck many times.", 22,
		"https://www.weather.gov/safety/lightning-myths", "Myth: Lightning never strikes the same place twice. Fact: Lightning often strikes the same place repeatedly."},
	{"honey", "Honey found in ancient Egyptian tombs was still edible.",
		"FACT if archaeologists found honey thousands of years old in Egyptian tombs that was still edible. BALABLU if not.", 72,
		"https://www.smithsonianmag.com/science-nature/the-science-behind-honeys-eternal-shelf-life-1218690/", "Archaeologists excavating ancient Egyptian tombs have often found pots of honey, thousands of years old, still preserved."},
	{"honey", "Bees visit about two million flowers to make one pound of honey.",
		"FACT if beekeeping bodies estimate around two million flower visits per pound of honey. BALABLU if the estimate is far off.", 61, "", ""},
	{"eiffel-tower", "The Eiffel Tower is taller than 300 metres.",
		"FACT if the Eiffel Tower is more than 300 m tall including its antennas. BALABLU if not.", 90,
		"https://www.toureiffel.paris/en/the-monument/key-figures", "The Eiffel Tower is 330 metres tall, including its antennas."},
	{"bitcoin", "Bitcoin's new supply is cut in half about every four years.",
		"FACT if the block reward halves every 210,000 blocks (about four years). BALABLU otherwise.", 90,
		"https://bitcoin.org/bitcoin.pdf", "Bitcoin block rewards halve every 210,000 blocks, which takes roughly four years."},
	{"bitcoin", "There will never be more than 21 million bitcoin.",
		"FACT if the Bitcoin protocol caps total supply at 21 million coins. BALABLU if it does not.", 93, "", ""},
}

var seedPages = [][3]string{
	{"gno", "Gno", "# Gno\n\nGno is a programming language for smart contracts. It is a version of Go that runs on a blockchain, so if you can read Go, you can read Gno.\n\n## Realms\n\nA Gno program that keeps data is called a realm [#1]. A realm can even draw its own web page.\n\n## What is left out\n\nGno leaves out some newer Go features. Generics are one of them [#2]. The language follows an older Go version [#3]."},
	{"gnoland", "Gno.land", "# Gno.land\n\nGno.land is a blockchain where smart contracts are written in Gno. It was started by a co-founder of Cosmos [#4].\n\n## Paying for space\n\nStoring things on Gno.land is not free. Every byte you save locks a small deposit [#5], so people keep their programs small."},
	{"the-great-wall", "The Great Wall", "# The Great Wall\n\nThe Great Wall of China is a long line of walls built over many centuries.\n\n## Seen from space?\n\nMany people say you can see it from the Moon [#6]. Astronauts disagree.\n\n## How long is it?\n\nAll its parts added together are very long [#7]. That is more than half the way around the Earth."},
	{"octopus", "Octopus", "# Octopus\n\nAn octopus is a soft sea animal with eight arms.\n\n## Strange insides\n\nAn octopus has more than one heart [#8]. Its blood is not red [#9], because it uses copper instead of iron to carry oxygen."},
	{"goldfish", "Goldfish", "# Goldfish\n\nGoldfish are small pet fish.\n\n## Memory\n\nPeople joke that goldfish forget everything in a few seconds [#10]. Scientists have tested this with training games."},
	{"lightning", "Lightning", "# Lightning\n\nLightning is a giant spark of electricity in the sky.\n\n## Same place twice?\n\nAn old saying claims it never hits the same spot again [#11]. Tall buildings get hit again and again."},
	{"honey", "Honey", "# Honey\n\nHoney is a sweet food that bees make from flower nectar.\n\n## Old honey\n\nHoney found in ancient Egyptian tombs was still edible [#12]. It has little water, which helps it last.\n\n## Busy bees\n\nBees visit a huge number of flowers for one jar [#13]."},
	{"eiffel-tower", "Eiffel Tower", "# Eiffel Tower\n\nThe Eiffel Tower is an iron tower in Paris, finished in 1889.\n\n## How tall?\n\nWith its antennas on top, it is very tall [#14]."},
	{"bitcoin", "Bitcoin", "# Bitcoin\n\nBitcoin is digital money that no bank controls.\n\n## Fewer new coins\n\nThe number of new bitcoin made is cut in half every few years [#15].\n\n## A hard limit\n\nThere is a cap on how many bitcoin can ever exist [#16]."},
}

func seed(me address) {
	if !joined[me] {
		check(join(me))
	}
	// pages first (claims link to them), then claims in order
	for _, p := range seedPages {
		check(setPage(me, p[0], p[1], p[2]))
	}
	for _, s := range seedClaims {
		id, err := propose(me, s.text, s.rule, s.page, s.prior)
		check(err)
		if s.url != "" {
			check(addSource(me, id, s.url, s.quote))
		}
	}
}
