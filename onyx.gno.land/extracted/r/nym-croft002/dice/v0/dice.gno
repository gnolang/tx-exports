// Package dice is an example third-party Croft widget deployed from a separate
// namespace (nym-croft002) to demonstrate Croft's untrusted plugin architecture.
//
// Rolls are deterministic per block height and handle (no cryptographic
// randomness claims).
package dice

import (
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nym-croft001/croftkit/v0"
	"gno.land/r/nym-croft001/croft/v0"
)

// DiceWidget implements croftkit.Widget for the kind "nym-croft002.roll".
type DiceWidget struct{}

func (*DiceWidget) Kind() string { return "nym-croft002.roll" }

func (*DiceWidget) Describe() string {
	return "Deterministic block-height dice roll for visitors (cfg: d6 | d12 | d20 | d100)"
}

func (*DiceWidget) ValidateCfg(cfg string) error {
	_, err := parseSides(cfg)
	return err
}

func (*DiceWidget) Render(ctx croftkit.RenderCtx) string {
	sides, err := parseSides(ctx.Cfg)
	if err != nil {
		sides = 20
	}
	h := runtime.ChainHeight()
	roll := deterministicRoll(h, ctx.Handle, sides)

	return "🎲 **Block #" + strconv.FormatInt(h, 10) + " roll (d" + strconv.Itoa(sides) + "):** **" +
		strconv.Itoa(roll) + "** _(deterministic per block height — for fun, not cryptographic RNG)_"
}

var (
	instance   = &DiceWidget{}
	registered = false
)

// Register registers nym-croft002.roll with the Croft host realm at community tier.
func Register(cur realm) {
	if registered {
		return
	}
	croft.RegisterKind(cross(cur), instance)
	registered = true
}

// Render provides a standalone preview at /r/nym-croft002/dice/v0.
func Render(path string) string {
	cfg := strings.TrimSpace(path)
	if cfg == "" {
		cfg = "d20"
	}
	return "# 🎲 Croft Third-Party Widget: `nym-croft002.roll`\n\n" +
		instance.Render(croftkit.RenderCtx{Handle: "preview", Cfg: cfg}) + "\n"
}

func parseSides(cfg string) (int, error) {
	switch strings.ToLower(strings.TrimSpace(cfg)) {
	case "", "d20":
		return 20, nil
	case "d6":
		return 6, nil
	case "d12":
		return 12, nil
	case "d100":
		return 100, nil
	default:
		return 0, errors.New("dice cfg must be empty or one of: d6, d12, d20, d100")
	}
}

func deterministicRoll(height int64, handle string, sides int) int {
	var acc uint64 = uint64(height) * 2654435761
	for i := 0; i < len(handle); i++ {
		acc = acc*31 + uint64(handle[i])
	}
	return int(acc%uint64(sides)) + 1
}
