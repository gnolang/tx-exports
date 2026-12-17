package countdown_widget

import (
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nym-croft001/croftkit/v1"
	"gno.land/r/nym-croft001/croft/v1"
)

const kindName = "g1e8twylmkrc6zexu3mpueuah2xu7t7h085x8acy.countdown"

type CountdownWidget struct{}

func (*CountdownWidget) Kind() string { return kindName }

func (*CountdownWidget) Describe() string {
	return "On-chain block-height milestone countdown (cfg: target=<height> [; label=Milestone])"
}

func (*CountdownWidget) ValidateCfg(cfg string) error {
	_, _, err := parseCountdownCfg(cfg)
	return err
}

func (*CountdownWidget) Render(ctx croftkit.RenderCtx) string {
	target, label, err := parseCountdownCfg(ctx.Cfg)
	if err != nil {
		return "_Invalid countdown config._"
	}
	h := runtime.ChainHeight()
	title := "Block Milestone"
	if label != "" {
		title = croftkit.SanitizeInline(label)
	}
	if h >= target {
		return "🎉 **" + title + ":** Reached at block #" + strconv.FormatInt(target, 10) +
			" (current: #" + strconv.FormatInt(h, 10) + ")"
	}
	rem := target - h
	return "⏳ **" + title + ":** **" + strconv.FormatInt(rem, 10) + "** blocks remaining (target #" +
		strconv.FormatInt(target, 10) + " · current #" + strconv.FormatInt(h, 10) + ")"
}

var (
	instance   = &CountdownWidget{}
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
	if cfg == "" {
		cfg = "target=2000000 ; label=Onyx 2M Block Milestone"
	}
	return "# ⏳ Croft Community Widget: `" + kindName + "`\n\n" +
		instance.Render(croftkit.RenderCtx{Handle: "preview", Cfg: cfg}) + "\n"
}

func parseCountdownCfg(cfg string) (target int64, label string, err error) {
	if len(cfg) > croftkit.MaxSlotCfgBytes {
		return 0, "", errors.New("countdown config exceeds max size")
	}
	if err = croftkit.CheckPrintableSingleLine(cfg); err != nil {
		return 0, "", errors.New("countdown: " + err.Error())
	}
	raw := strings.TrimSpace(cfg)
	if raw == "" {
		return 2000000, "Block 2M Milestone", nil
	}
	parts := strings.Split(raw, ";")
	for _, part := range parts {
		p := strings.TrimSpace(part)
		low := strings.ToLower(p)
		if strings.HasPrefix(low, "target=") {
			val, convErr := strconv.ParseInt(strings.TrimSpace(p[7:]), 10, 64)
			if convErr != nil || val <= 0 {
				return 0, "", errors.New("countdown target must be a positive block height")
			}
			target = val
		} else if strings.HasPrefix(low, "label=") {
			label = strings.TrimSpace(p[6:])
		}
	}
	if target <= 0 {
		return 0, "", errors.New("countdown requires target=<block_height>")
	}
	return target, label, nil
}
