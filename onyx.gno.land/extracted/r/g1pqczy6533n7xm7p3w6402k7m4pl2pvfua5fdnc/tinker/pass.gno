package tinker

import (
	"chain"
	"strings"

	"gno.land/p/nt/grc721/metadata/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
)

// The Tinker Pass: one non-transferable GRC721 token per builder, minted on
// their first confirmed ship. The token ID is the builder's address.

const ErrPassLocked = "tinker: the Tinker Pass can't be transferred"

var (
	passToken    *grc721.Token
	passLedger   *grc721.PrivateLedger
	passMeta     *metadata.Metadata
	passMetaLed  *metadata.Ledger
	passReader   grc721.Teller
	passTokenSeq seqid.ID
)

// passLevels[i] is the ship count needed for level i+1.
var passLevels = []int{1, 3, 7, 15, 30}

// lockExt vetoes every transfer, on top of the realm exporting no transfer.
type lockExt struct{}

func (lockExt) ExtensionKind() string                           { return "tinker-lock" }
func (lockExt) OnMint(to address, tid grc721.TokenID)           {}
func (lockExt) OnTransfer(from, to address, tid grc721.TokenID) { panic(ErrPassLocked) }
func (lockExt) OnBurn(tid grc721.TokenID)                       {}

// newPass makes the collection. rlm must be this realm's own cur.
func newPass(_ int, rlm realm) {
	passToken, passLedger = grc721.NewToken("Tinker Pass", "TINK", passTokenSeq, rlm)
	passTokenSeq++
	passMeta, passMetaLed = metadata.NewMetadata(passLedger)
	passLedger.RegisterExtension(lockExt{})
	passReader = passToken.ReadonlyTeller()
}

// passLevelFor maps a confirmed ship count to a pass level, 0 for none.
func passLevelFor(ships int) int {
	lvl := 0
	for i, need := range passLevels {
		if ships >= need {
			lvl = i + 1
		}
	}
	return lvl
}

// updatePass mints the pass on the first confirmed ship and levels it up
// after that. Called after b.Ships changes.
func updatePass(b *Builder) {
	lvl := passLevelFor(b.Ships)
	if lvl == b.PassLevel {
		setPassMetadata(b)
		return
	}
	tid := grc721.TokenID(b.Addr.String())
	if b.PassLevel == 0 {
		if err := passLedger.Mint(b.Addr, tid); err != nil {
			panic(err)
		}
		b.PassLevel = lvl
		setPassMetadata(b)
		chain.Emit("PassMinted", "builder", b.Addr.String(), "level", itoa64(int64(lvl)))
		return
	}
	b.PassLevel = lvl
	setPassMetadata(b)
	chain.Emit("PassLevelUp", "builder", b.Addr.String(), "level", itoa64(int64(lvl)))
}

func setPassMetadata(b *Builder) {
	if b.PassLevel == 0 {
		return
	}
	tid := grc721.TokenID(b.Addr.String())
	if err := passMetaLed.SetTokenURI(tid, realmLink+":pass/"+b.Addr.String()); err != nil {
		panic(err)
	}
	err := passMetaLed.SetTokenMetadata(tid, metadata.Data{
		Name:        ufmt.Sprintf("Tinker Pass, level %d", b.PassLevel),
		Description: "Proof of ship on Gno. Non-transferable.",
		ExternalURL: realmLink + ":u/" + b.Addr.String(),
		Attributes: []metadata.Trait{
			{TraitType: "Level", Value: itoa64(int64(b.PassLevel))},
			{TraitType: "Confirmed ships", Value: itoa64(int64(b.Ships))},
		},
	})
	if err != nil {
		panic(err)
	}
}

// GRC721 reads, so wallets and other realms can see the collection. There is
// no Transfer, Approve or SetApprovalForAll on purpose.

func Name() string       { return passReader.GetName() }
func Symbol() string     { return passReader.GetSymbol() }
func TotalSupply() int64 { return passReader.TotalSupply() }

func BalanceOf(owner address) int64 {
	n, err := passReader.BalanceOf(owner)
	if err != nil {
		return 0
	}
	return n
}

func OwnerOf(tid string) address {
	o, err := passReader.OwnerOf(grc721.TokenID(tid))
	if err != nil {
		return ""
	}
	return o
}

func TokenURI(tid string) string {
	u, err := passMeta.TokenURI(grc721.TokenID(tid))
	if err != nil {
		return ""
	}
	return u
}

// passSVG draws the pass. Small on purpose: it is rendered, never stored.
func passSVG(addr address, level, ships int) string {
	c := svg.NewCanvas(320, 200).WithViewBox(0, 0, 320, 200)
	fills := []string{"#9ca3af", "#60a5fa", "#34d399", "#fbbf24", "#f472b6", "#a78bfa"}
	if level < 0 || level >= len(fills) {
		level = 0
	}
	c.Append(
		svg.NewRectangle(0, 0, 320, 200, "#111827"),
		svg.NewRectangle(12, 12, 296, 176, fills[level]),
		svg.NewRectangle(20, 20, 280, 160, "#111827"),
		svg.NewText(36, 64, "TINKER PASS", "#f9fafb"),
		svg.NewText(36, 104, ufmt.Sprintf("Level %d", level), fills[level]),
		svg.NewText(36, 136, ufmt.Sprintf("%d confirmed ships", ships), "#d1d5db"),
		svg.NewText(36, 166, shortAddr(addr), "#9ca3af"),
	)
	return c.Render("Tinker Pass for " + addr.String())
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 12 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func renderPass(addrStr string) string {
	addr := address(strings.TrimSpace(addrStr))
	if !addr.IsValid() {
		return notFound()
	}
	b, ok := getBuilder(addr)
	if !ok || b.PassLevel == 0 {
		return "# Tinker Pass\n\nNo pass yet. It lands with the first confirmed ship.\n"
	}
	return "# Tinker Pass\n\n" + passSVG(addr, b.PassLevel, b.Ships) + "\n"
}
