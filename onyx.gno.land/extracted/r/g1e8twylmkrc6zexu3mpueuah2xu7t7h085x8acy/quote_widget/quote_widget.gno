package quote_widget

import (
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nym-croft001/croftkit/v1"
	"gno.land/r/nym-croft001/croft/v1"
)

const kindName = "g1e8twylmkrc6zexu3mpueuah2xu7t7h085x8acy.quote"

type QuoteWidget struct{}

func (*QuoteWidget) Kind() string { return kindName }

func (*QuoteWidget) Describe() string {
	return "Block-height engineering quote for visitors (cfg: optional gno | systems | craft)"
}

func (*QuoteWidget) ValidateCfg(cfg string) error {
	_, err := parseTopic(cfg)
	return err
}

func (*QuoteWidget) Render(ctx croftkit.RenderCtx) string {
	topic, err := parseTopic(ctx.Cfg)
	if err != nil {
		topic = "all"
	}
	pool := quotesFor(topic)
	h := runtime.ChainHeight()
	idx := pickIndex(h, ctx.Handle, len(pool))
	return "💬 **Block #" + strconv.FormatInt(h, 10) + " Quote:** _" + pool[idx] + "_"
}

var (
	instance   = &QuoteWidget{}
	registered = false
)

func Register(cur realm) {
	if registered {
		return
	}
	croft.RegisterKind(cross(cur), instance)
	registered = true
}

func Render(path string) string {
	cfg := strings.TrimSpace(path)
	return "# 💬 Croft Community Widget: `" + kindName + "`\n\n" +
		instance.Render(croftkit.RenderCtx{Handle: "preview", Cfg: cfg}) + "\n"
}

func parseTopic(cfg string) (string, error) {
	if len(cfg) > croftkit.MaxSlotCfgBytes {
		return "", errors.New("quote config exceeds max size")
	}
	if err := croftkit.CheckPrintableSingleLine(cfg); err != nil {
		return "", errors.New("quote: " + err.Error())
	}
	t := strings.ToLower(strings.TrimSpace(cfg))
	switch t {
	case "", "all", "gno", "systems", "craft":
		return t, nil
	default:
		return "", errors.New("quote cfg must be empty or one of: all, gno, systems, craft")
	}
}

func quotesFor(topic string) []string {
	switch topic {
	case "gno":
		return []string{
			"Clear is better than clever; deterministic is better than surprising.",
			"Readable realms are auditable realms.",
			"Small composable packages outlast monolithic contracts.",
		}
	case "systems":
		return []string{
			"Make the illegal state unrepresentable.",
			"Simplicity is prerequisite for reliability. — Edsger W. Dijkstra",
			"Premature optimization is the root of all evil. — Donald Knuth",
		}
	case "craft":
		return []string{
			"Programs must be written for people to read, and only incidentally for machines to execute. — Abelson & Sussman",
			"First solve the problem, then write the code.",
			"Ship small, verify early, and keep interfaces boring.",
		}
	default:
		return []string{
			"Clear is better than clever; deterministic is better than surprising.",
			"Simplicity is prerequisite for reliability. — Edsger W. Dijkstra",
			"Programs must be written for people to read, and only incidentally for machines to execute. — Abelson & Sussman",
			"Readable realms are auditable realms.",
			"Ship small, verify early, and keep interfaces boring.",
		}
	}
}

func pickIndex(height int64, handle string, n int) int {
	var acc uint64 = uint64(height) * 2654435761
	for i := 0; i < len(handle); i++ {
		acc = acc*31 + uint64(handle[i])
	}
	return int(acc % uint64(n))
}
