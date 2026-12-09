package balablu

// The starter crypto encyclopedia. Every fact below quotes a source that was
// checked by hand when it was written (9 Dec 2026). In page text, "%1", "%2"
// … mark where the page's facts go; they become live claim markers.

import "strings"

type seedFact struct {
	text, rule string
	prior      int64
	url, quote string
}

type seedPage struct {
	slug, title, kind, category string
	intro                       string // Markdown after the title; %N = fact N
	facts                       []seedFact
}

var seedPages = []seedPage{
	{"bitcoin", "Bitcoin", "project", "Layer 1",
		"Bitcoin is the first cryptocurrency: digital money that no bank or company controls, kept on a public ledger that thousands of computers check.\n\n## Supply\n\nThe number of bitcoin that can ever exist is capped %1, and the reward for mining a block is cut in half on a fixed schedule %2.",
		[]seedFact{
			{"There will never be more than 21 million bitcoin.",
				"FACT if the Bitcoin protocol caps the total supply at 21 million coins. BALABLU if it does not.", 93,
				"https://bitcoin.org/en/faq", "Bitcoin is unique in that only 21 million bitcoins will ever be created."},
			{"Bitcoin's block reward halves every 210,000 blocks, about every four years.",
				"FACT if the Bitcoin block reward is cut by half every 210,000 blocks. BALABLU if the schedule is different.", 90,
				"https://en.bitcoin.it/wiki/Controlled_supply", "The number of bitcoins generated per block is set to decrease geometrically, with a 50% reduction every 210,000 blocks, or approximately four years."},
		}},
	{"ethereum", "Ethereum", "project", "Layer 1",
		"Ethereum is a blockchain for programs (smart contracts) as well as payments. Its currency is ether (ETH).\n\n## History\n\nEthereum was first described in a whitepaper by Vitalik Buterin %1. It later switched from mining to staking in an upgrade called the Merge %2.",
		[]seedFact{
			{"The Ethereum whitepaper by Vitalik Buterin was published in 2013.",
				"FACT if ethereum.org dates Vitalik Buterin's Ethereum whitepaper to 2013. BALABLU if it names another year.", 75,
				"https://ethereum.org/whitepaper/", "An introductory paper to Ethereum, published in 2013 before its launch."},
			{"Ethereum switched from proof-of-work to proof-of-stake on 15 September 2022.",
				"FACT if the Merge, Ethereum's move to proof-of-stake, happened on 15 September 2022. BALABLU if on another date.", 85,
				"https://ethereum.org/roadmap/merge/", "The Merge was executed on September 15, 2022. This completed Ethereum's transition to proof-of-stake consensus, officially deprecating proof-of-work and reducing energy consumption by ~99.95%."},
		}},
	{"solana", "Solana", "project", "Layer 1",
		"Solana is a fast, low-fee blockchain for apps and payments. Its currency is SOL.\n\n## History\n\nSolana's network went live in early 2020 %1.",
		[]seedFact{
			{"Solana's network launched in March 2020.",
				"FACT if the Solana network was opened to the public in March 2020. BALABLU if in another month.", 80,
				"https://en.wikipedia.org/wiki/Solana_(blockchain_platform)", "Solana was founded in 2018 by Toly Yakovenko and Raj Gokal, and the network was launched in March 2020 by their San Francisco-based company, Solana Labs."},
		}},
	{"tether", "Tether", "project", "Stablecoin",
		"Tether (USDT) is the biggest stablecoin: a token meant to always be worth one US dollar, backed by reserves the company holds.\n\n## Reserves\n\nHow much backs each token is one of crypto's most argued questions. Tether publishes regular reports from an accounting firm %1.",
		[]seedFact{
			{"Tether publishes quarterly reserve attestations by the accounting firm BDO Italia.",
				"FACT if Tether's quarterly reserve attestations are produced by BDO Italia. BALABLU if by another firm or not at all.", 80,
				"https://en.wikipedia.org/wiki/Tether_(cryptocurrency)", "In July 2022, Tether started releasing quarterly attestations by the accounting company BDO Italia."},
		}},
	{"usdc", "USDC", "project", "Stablecoin",
		"USDC is a stablecoin meant to always be worth one US dollar %1.\n\n## History\n\nIt was announced in May 2018 and launched later that year %2.",
		[]seedFact{
			{"USDC is issued by Circle.",
				"FACT if the USDC stablecoin is issued by Circle. BALABLU if by another company.", 90,
				"https://en.wikipedia.org/wiki/USDC_(cryptocurrency)", "USDC (USD Coin) is a cryptocurrency stablecoin issued by Circle Internet Group."},
			{"USDC launched in September 2018.",
				"FACT if USDC launched in September 2018. BALABLU if it launched in another month.", 70,
				"https://en.wikipedia.org/wiki/USDC_(cryptocurrency)", "Circle Internet Group announced USDC on May 15, 2018, and it was subsequently launched in September of the same year by Centre, a consortium formed through a joint venture between Circle and Coinbase."},
		}},
	{"gnoland", "Gno.land", "project", "Layer 1",
		"Gno.land is a blockchain whose smart contracts are written in Gno. It was started by a co-founder of Cosmos %1.\n\n## Paying for space\n\nStoring things on Gno.land is not free: every byte you save locks a small deposit %2, so programs stay small.",
		[]seedFact{
			{"Gno.land was created by Jae Kwon, co-founder of Tendermint and Cosmos.",
				"FACT if Jae Kwon, co-founder of Tendermint and Cosmos, created Gno.land. BALABLU if someone else did.", 80,
				"https://dorahacks.io/hackathon/gnome-tavern/detail", "Gno.land is a Layer 1 smart contract platform built on Gno, an interpreted version of Go, developed by Jae Kwon, co-founder of Tendermint and Cosmos."},
			{"On Gno.land, every byte a package stores locks a storage deposit.",
				"FACT if the Gno docs say stored bytes lock a deposit. BALABLU if storage is free.", 60,
				"https://docs.gno.land/builders/getting-started", "The deposit is far bigger than the fee here, and that is normal for a deploy: every byte of code and state your package adds locks 100ugnot"},
		}},
	{"gno", "Gno (language)", "topic", "Language",
		"Gno is the language of Gno.land's smart contracts: a version of Go that runs on a blockchain, so if you can read Go, you can read Gno.\n\n## Realms\n\nA Gno program that keeps data is called a realm %1. A realm can even draw its own web page.\n\n## What is left out\n\nGno leaves out some newer Go features. Generics are one of them %2. The language follows an older Go version %3.",
		[]seedFact{
			{"Gno smart contracts that keep state are called realms.",
				"FACT if the Gno docs call stateful Gno packages realms. BALABLU if they use another name.", 85,
				"https://docs.gno.land/builders/getting-started", "Use gno.land/r/… for realms (stateful) or gno.land/p/… for pure packages (stateless)."},
			{"Gno supports generics (type parameters).",
				"FACT if Gno code can use Go generics today. BALABLU if it cannot.", 30,
				"https://docs.gno.land/resources/go-gno-compatibility", "Generics are currently not implemented."},
			{"Gno targets the Go 1.17 language specification.",
				"FACT if the Gno docs say Gno targets the Go 1.17 spec. BALABLU if they name another version.", 55,
				"https://docs.gno.land/resources/go-gno-compatibility", "Gno targets the Go 1.17 language specification."},
		}},
}

// Forecasts: settled from CoinGecko's published USD daily close. Prices on
// 9 Dec 2026: BTC about $50,800, ETH about $1,540, SOL about $63.
type seedForecast struct {
	text, rule string
	prior      int64
	settles    int64
	page       string
}

const (
	dec17 = 1797465600 // 2026-12-17 00:00 UTC
	jan01 = 1798761600 // 2027-01-01 00:00 UTC
)

var seedForecasts = []seedForecast{
	{"Bitcoin's price is above $50,000 at 00:00 UTC on 17 December 2026.",
		"FACT if CoinGecko's BTC/USD price for 17 December 2026 00:00 UTC is above $50,000. BALABLU if it is $50,000 or less.", 55, dec17, "bitcoin"},
	{"Bitcoin closes 2026 above $55,000.",
		"FACT if CoinGecko's BTC/USD daily close for 31 December 2026 is above $55,000. BALABLU if it is $55,000 or less.", 35, jan01, "bitcoin"},
	{"Ether closes 2026 above $1,500.",
		"FACT if CoinGecko's ETH/USD daily close for 31 December 2026 is above $1,500. BALABLU if it is $1,500 or less.", 50, jan01, "ethereum"},
	{"Solana closes 2026 above $70.",
		"FACT if CoinGecko's SOL/USD daily close for 31 December 2026 is above $70. BALABLU if it is $70 or less.", 35, jan01, "solana"},
}

func seed(me address, now int64) {
	if !joined[me] {
		check(join(me))
	}
	for _, p := range seedPages {
		intro := p.intro
		for i, f := range p.facts {
			c := newClaim(me, KindFact, f.text, f.rule, p.slug, f.prior, 0, "", now)
			check(attachSource(c, me, f.url, f.quote))
			intro = strings.ReplaceAll(intro, "%"+itoa(int64(i+1)), "[#"+itoa(int64(c.ID))+"]")
		}
		body := "# " + p.title + "\n\n" + intro
		if p.kind == "project" {
			body += "\n\n## Due-diligence checklist\n\nThe same six questions for every project. Know the answer? Challenge the claim with a source.\n\n" + addChecklist(me, p.slug, p.title, now)
		}
		check(writePage(me, p.slug, p.title, body, p.kind, p.category, now))
	}
	for _, f := range seedForecasts {
		if f.settles > now+3600 {
			newClaim(me, KindForecast, f.text, f.rule, f.page, f.prior, f.settles, "CoinGecko USD price", now)
		}
	}
}
