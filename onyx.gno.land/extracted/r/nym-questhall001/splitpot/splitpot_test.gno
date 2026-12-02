package splitpot

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetState() {
	pots = avl.NewTree()
	balances = avl.NewTree()
	withdrawnTotals = avl.NewTree()
	nextPotID = 1
	totalVolume = 0
	totalWithdrawn = 0
	totalDeposits = 0
}

func TestCreatePotInitialDepositAndOddDustAccounting(cur realm, t *testing.T) {
	resetState()

	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	// 100001 ugnot split 3333 / 3333 / 3334 bps:
	// floors = 33330, 33330, 33340 (sum = 100000), dust = 1 -> goes to Alice (recipient #1).
	initialAmt := int64(100001)
	coins := chain.Coins{chain.NewCoin(Denom, initialAmt)}

	realmAddr := chain.PackageAddress(RealmPath)

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)

	potID := CreatePot(
		cross(cur),
		"Hackathon Finalist Pool",
		"3-way split with exact dust accounting",
		[]string{string(alice), string(bob), string(carol)},
		[]int64{3333, 3333, 3334},
	)

	uassert.Equal(t, uint64(1), potID)
	uassert.Equal(t, int64(33331), GetBalance(string(alice)))
	uassert.Equal(t, int64(33330), GetBalance(string(bob)))
	uassert.Equal(t, int64(33340), GetBalance(string(carol)))
	uassert.Equal(t, initialAmt, GetBalance(string(alice))+GetBalance(string(bob))+GetBalance(string(carol)))
	uassert.Equal(t, initialAmt, totalVolume)
	uassert.Equal(t, uint64(1), totalDeposits)

	potJSON := GetPotJSON(potID)
	uassert.True(t, strings.Contains(potJSON, `"name":"Hackathon Finalist Pool"`))
	uassert.True(t, strings.Contains(potJSON, `"total_funded":100001`))
	uassert.True(t, strings.Contains(potJSON, `"total_allocated":33331`))
}

func TestSubsequentThirdPartyDepositsAndMultiPotAccumulation(cur realm, t *testing.T) {
	resetState()

	creator := testutils.TestAddress("creator2")
	sponsor := testutils.TestAddress("sponsor")
	alice := testutils.TestAddress("alice2")
	bob := testutils.TestAddress("bob2")
	dave := testutils.TestAddress("dave2")

	// Create Pot #1 without initial deposit (60% Alice, 40% Bob)
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.Coins{})

	pot1 := CreatePot(
		cross(cur),
		"Core Dev Revenue",
		"60/40 split",
		[]string{string(alice), string(bob)},
		[]int64{6000, 4000},
	)
	uassert.Equal(t, uint64(1), pot1)
	uassert.Equal(t, int64(0), GetBalance(string(alice)))

	// Create Pot #2 without initial deposit (50% Alice, 50% Dave)
	pot2 := CreatePot(
		cross(cur),
		"Design & Docs Pot",
		"50/50 split",
		[]string{string(alice), string(dave)},
		[]int64{5000, 5000},
	)
	uassert.Equal(t, uint64(2), pot2)

	realmAddr := chain.PackageAddress(RealmPath)

	// Third-party sponsor deposits 5,000,000 ugnot into Pot #1
	dep1 := chain.Coins{chain.NewCoin(Denom, 5000000)}
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginCaller(sponsor)
	testing.SetOriginSend(dep1)
	testing.IssueCoins(realmAddr, dep1)

	got1 := Deposit(cross(cur), pot1)
	uassert.Equal(t, int64(5000000), got1)

	// Sponsor deposits 2,000,000 ugnot into Pot #2
	dep2 := chain.Coins{chain.NewCoin(Denom, 2000000)}
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginCaller(sponsor)
	testing.SetOriginSend(dep2)
	testing.IssueCoins(realmAddr, dep2)

	got2 := Deposit(cross(cur), pot2)
	uassert.Equal(t, int64(2000000), got2)

	// Alice earned 3,000,000 (Pot #1) + 1,000,000 (Pot #2) = 4,000,000
	uassert.Equal(t, int64(4000000), GetBalance(string(alice)))
	uassert.Equal(t, int64(2000000), GetBalance(string(bob)))
	uassert.Equal(t, int64(1000000), GetBalance(string(dave)))
	uassert.Equal(t, int64(7000000), totalVolume)
	uassert.Equal(t, uint64(2), totalDeposits)
}

func TestPullWithdrawalAndReadonlyBankerBalances(cur realm, t *testing.T) {
	resetState()

	creator := testutils.TestAddress("creator3")
	alice := testutils.TestAddress("alice3")
	bob := testutils.TestAddress("bob3")

	realmAddr := chain.PackageAddress(RealmPath)
	roBanker := banker.NewReadonlyBanker()
	aliceBefore := roBanker.GetCoins(alice).AmountOf(Denom)
	bobBefore := roBanker.GetCoins(bob).AmountOf(Denom)
	vaultBefore := roBanker.GetCoins(realmAddr).AmountOf(Denom)

	fundCoins := chain.Coins{chain.NewCoin(Denom, 10000000)} // 10 GNOT
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(fundCoins)
	testing.IssueCoins(realmAddr, fundCoins)

	CreatePot(
		cross(cur),
		"Tavern Bounty",
		"75/25 payout",
		[]string{string(alice), string(bob)},
		[]int64{7500, 2500},
	)

	uassert.Equal(t, vaultBefore+10000000, roBanker.GetCoins(realmAddr).AmountOf(Denom))

	// Alice withdraws 7,500,000 ugnot
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.Coins{})

	aliceWithdrawn := Withdraw(cross(cur))
	uassert.Equal(t, int64(7500000), aliceWithdrawn)
	uassert.Equal(t, int64(0), GetBalance(string(alice)))
	uassert.Equal(t, int64(7500000), GetWithdrawnTotal(string(alice)))
	uassert.Equal(t, aliceBefore+7500000, roBanker.GetCoins(alice).AmountOf(Denom))
	uassert.Equal(t, vaultBefore+2500000, roBanker.GetCoins(realmAddr).AmountOf(Denom))

	// Double-withdraw by Alice must abort
	uassert.AbortsWithMessage(t, cur, "nothing to withdraw", func() {
		Withdraw(cross(cur))
	})

	// Bob withdraws 2,500,000 ugnot
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(chain.Coins{})

	bobWithdrawn := Withdraw(cross(cur))
	uassert.Equal(t, int64(2500000), bobWithdrawn)
	uassert.Equal(t, int64(0), GetBalance(string(bob)))
	uassert.Equal(t, bobBefore+2500000, roBanker.GetCoins(bob).AmountOf(Denom))
	uassert.Equal(t, vaultBefore, roBanker.GetCoins(realmAddr).AmountOf(Denom))
	uassert.Equal(t, int64(10000000), totalWithdrawn)
}

func TestCreatePotInvalidBPSSumAborts(cur realm, t *testing.T) {
	resetState()

	creator := testutils.TestAddress("creator4")
	alice := testutils.TestAddress("alice4")
	bob := testutils.TestAddress("bob4")

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.Coins{})

	// Sum < 10000
	uassert.AbortsWithMessage(t, cur, "bps must sum to 10000", func() {
		CreatePot(cross(cur), "Under", "desc", []string{string(alice), string(bob)}, []int64{5000, 4999})
	})

	// Sum > 10000
	uassert.AbortsWithMessage(t, cur, "bps must sum to 10000", func() {
		CreatePot(cross(cur), "Over", "desc", []string{string(alice), string(bob)}, []int64{5000, 5001})
	})

	// Non-positive BPS
	uassert.AbortsWithMessage(t, cur, "bps must be positive", func() {
		CreatePot(cross(cur), "ZeroBPS", "desc", []string{string(alice), string(bob)}, []int64{10000, 0})
	})

	// Mismatched lengths
	uassert.AbortsWithMessage(t, cur, "recipients and bps length mismatch", func() {
		CreatePot(cross(cur), "Mismatch", "desc", []string{string(alice), string(bob)}, []int64{10000})
	})
}

func TestCreatePotEmptyAndDuplicateRecipientsAborts(cur realm, t *testing.T) {
	resetState()

	creator := testutils.TestAddress("creator5")
	alice := testutils.TestAddress("alice5")

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.Coins{})

	// Empty recipients
	uassert.AbortsWithMessage(t, cur, "recipients count must be between 1 and 10", func() {
		CreatePot(cross(cur), "Empty", "desc", []string{}, []int64{})
	})

	// Empty recipient address string
	uassert.AbortsWithMessage(t, cur, "recipient address cannot be empty", func() {
		CreatePot(cross(cur), "BlankAddr", "desc", []string{"   "}, []int64{10000})
	})

	// Invalid recipient address format
	uassert.AbortsWithMessage(t, cur, "invalid recipient address: not-a-gno-addr", func() {
		CreatePot(cross(cur), "BadAddr", "desc", []string{"not-a-gno-addr"}, []int64{10000})
	})

	// Duplicate recipient address
	uassert.AbortsWithMessage(t, cur, "duplicate recipient address: "+string(alice), func() {
		CreatePot(cross(cur), "DupAddr", "desc", []string{string(alice), string(alice)}, []int64{5000, 5000})
	})

	// Exceeding max 10 recipients
	elevenAddrs := make([]string, 11)
	elevenBPS := make([]int64, 11)
	for i := 0; i < 11; i++ {
		elevenAddrs[i] = string(testutils.TestAddress("rec_" + string(rune('a'+i))))
		elevenBPS[i] = 909
	}
	elevenBPS[0] = 910
	uassert.AbortsWithMessage(t, cur, "recipients count must be between 1 and 10", func() {
		CreatePot(cross(cur), "TooMany", "desc", elevenAddrs, elevenBPS)
	})
}

func TestClosePotBlocksNewDepositsButPreservesWithdrawals(cur realm, t *testing.T) {
	resetState()

	creator := testutils.TestAddress("creator6")
	stranger := testutils.TestAddress("stranger6")
	alice := testutils.TestAddress("alice6")
	bob := testutils.TestAddress("bob6")

	realmAddr := chain.PackageAddress(RealmPath)
	roBanker := banker.NewReadonlyBanker()
	aliceBefore := roBanker.GetCoins(alice).AmountOf(Denom)

	initialCoins := chain.Coins{chain.NewCoin(Denom, 2000000)}
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(initialCoins)
	testing.IssueCoins(realmAddr, initialCoins)

	potID := CreatePot(
		cross(cur),
		"Sprint #1 Prize",
		"50/50 split",
		[]string{string(alice), string(bob)},
		[]int64{5000, 5000},
	)

	// Non-creator cannot close
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "only pot creator can close", func() {
		ClosePot(cross(cur), potID)
	})

	// Creator closes the pot
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.Coins{})
	ClosePot(cross(cur), potID)

	// Double-close aborts
	uassert.AbortsWithMessage(t, cur, "pot is already closed", func() {
		ClosePot(cross(cur), potID)
	})

	// New deposits into closed pot abort
	moreCoins := chain.Coins{chain.NewCoin(Denom, 500000)}
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	testing.SetOriginSend(moreCoins)
	testing.IssueCoins(realmAddr, moreCoins)
	uassert.AbortsWithMessage(t, cur, "pot is closed", func() {
		Deposit(cross(cur), potID)
	})

	// Existing recipient balance remains safely withdrawable!
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.Coins{})

	paid := Withdraw(cross(cur))
	uassert.Equal(t, int64(1000000), paid)
	uassert.Equal(t, aliceBefore+1000000, roBanker.GetCoins(alice).AmountOf(Denom))
	uassert.Equal(t, int64(1000000), GetBalance(string(bob)))
}

func TestMinimumDepositAndNonUgnotRejection(cur realm, t *testing.T) {
	resetState()

	creator := testutils.TestAddress("creator7")
	alice := testutils.TestAddress("alice7")

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.Coins{})

	potID := CreatePot(cross(cur), "Min Check", "desc", []string{string(alice)}, []int64{10000})

	// Below minimum deposit (99,999 ugnot) aborts
	tiny := chain.Coins{chain.NewCoin(Denom, 99999)}
	testing.SetOriginSend(tiny)
	uassert.AbortsWithMessage(t, cur, "minimum deposit is 100000 ugnot", func() {
		Deposit(cross(cur), potID)
	})

	// Unsupported coin denom aborts
	badDenom := chain.Coins{chain.NewCoin("uatom", 500000)}
	testing.SetOriginSend(badDenom)
	uassert.AbortsWithMessage(t, cur, "only ugnot is accepted", func() {
		Deposit(cross(cur), potID)
	})
}

func TestRenderRoutesAndGetBoardJSON(cur realm, t *testing.T) {
	resetState()

	creator := testutils.TestAddress("creator8")
	alice := testutils.TestAddress("alice8")
	bob := testutils.TestAddress("bob8")

	// Empty state render
	emptyHome := Render("")
	uassert.True(t, strings.Contains(emptyHome, "SplitPot"))
	uassert.True(t, strings.Contains(emptyHome, "No pots created yet"))

	coins := chain.Coins{chain.NewCoin(Denom, 100000000)} // 100 GNOT
	realmAddr := chain.PackageAddress(RealmPath)

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)

	potID := CreatePot(
		cross(cur),
		`Tavern "Gold" Split`,
		"Team hackathon prize",
		[]string{string(alice), string(bob)},
		[]int64{7000, 3000},
	)
	uassert.Equal(t, uint64(1), potID)

	// Home route
	home := Render("")
	uassert.True(t, strings.Contains(home, `Tavern "Gold" Split`))
	uassert.True(t, strings.Contains(home, "100 GNOT"))
	uassert.True(t, strings.Contains(home, ":pot/1"))

	// Pot detail route
	potView := Render("pot/1")
	uassert.True(t, strings.Contains(potView, "# Pot #1:"))
	uassert.True(t, strings.Contains(potView, "70.00%"))
	uassert.True(t, strings.Contains(potView, "30.00%"))
	uassert.True(t, strings.Contains(potView, "gnokey maketx call"))

	// Help route
	helpView := Render("help")
	uassert.True(t, strings.Contains(helpView, "Pull-Over-Push"))
	uassert.True(t, strings.Contains(helpView, "CreatePot"))

	// Unknown route
	notFound := Render("pot/999")
	uassert.True(t, strings.Contains(notFound, "Page Not Found"))
	uassert.Equal(t, `{"error":"pot not found"}`, GetPotJSON(999))

	// Board JSON verifies proper JSON escaping and balances map
	board := GetBoardJSON()
	uassert.True(t, strings.Contains(board, `"protocol":"SplitPot"`))
	uassert.True(t, strings.Contains(board, `"name":"Tavern \"Gold\" Split"`))
	uassert.True(t, strings.Contains(board, `"total_volume":100000000`))
	uassert.True(t, strings.Contains(board, `"`+string(alice)+`":70000000`))
	uassert.True(t, strings.Contains(board, `"`+string(bob)+`":30000000`))
}

func TestCreatePotCSVWrapper(cur realm, t *testing.T) {
	resetState()

	creator := testutils.TestAddress("creator9")
	alice := testutils.TestAddress("alice9")
	bob := testutils.TestAddress("bob9")
	carol := testutils.TestAddress("carol9")

	realmAddr := chain.PackageAddress(RealmPath)
	coins := chain.Coins{chain.NewCoin(Denom, 3000000)}
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)

	id := CreatePotCSV(
		cross(cur),
		"CLI CSV Split",
		"Created via MsgCall-friendly CSV wrapper",
		string(alice)+", "+string(bob)+", "+string(carol),
		"5000, 3000, 2000",
	)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, int64(1500000), GetBalance(string(alice)))
	uassert.Equal(t, int64(900000), GetBalance(string(bob)))
	uassert.Equal(t, int64(600000), GetBalance(string(carol)))

	uassert.AbortsWithMessage(t, cur, "invalid bps integer: abc", func() {
		testing.SetOriginSend(chain.Coins{})
		CreatePotCSV(cross(cur), "BadCSV", "desc", string(alice), "abc")
	})
}
