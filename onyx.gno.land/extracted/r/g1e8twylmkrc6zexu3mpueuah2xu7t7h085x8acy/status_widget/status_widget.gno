package status_widget

import (
	"errors"
	"strings"

	"gno.land/p/nym-croft001/croftkit/v1"
	"gno.land/r/nym-croft001/croft/v1"
)

const kindName = "g1e8twylmkrc6zexu3mpueuah2xu7t7h085x8acy.status"

type StatusWidget struct{}

func (*StatusWidget) Kind() string { return kindName }

func (*StatusWidget) Describe() string {
	return "Live builder availability badge (cfg: available | building | busy | offline [; note=Text])"
}

func (*StatusWidget) ValidateCfg(cfg string) error {
	_, _, err := parseStatusCfg(cfg)
	return err
}

func (*StatusWidget) Render(ctx croftkit.RenderCtx) string {
	state, note, err := parseStatusCfg(ctx.Cfg)
	if err != nil {
		return "_Invalid status widget config._"
	}
	badge := "🟢 **Available**"
	switch state {
	case "building":
		badge = "🔨 **Building**"
	case "busy":
		badge = "🟡 **Busy**"
	case "offline":
		badge = "⚫ **Offline**"
	}
	if note != "" {
		return badge + " — " + croftkit.SanitizeInline(note)
	}
	return badge
}

var (
	instance   = &StatusWidget{}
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
		cfg = "building ; note=Shipping Croft widgets on Onyx-1"
	}
	return "# 🟢 Croft Community Widget: `" + kindName + "`\n\n" +
		instance.Render(croftkit.RenderCtx{Handle: "preview", Cfg: cfg}) + "\n"
}

func parseStatusCfg(cfg string) (state string, note string, err error) {
	if len(cfg) > croftkit.MaxSlotCfgBytes {
		return "", "", errors.New("status config exceeds max size")
	}
	if err = croftkit.CheckPrintableSingleLine(cfg); err != nil {
		return "", "", errors.New("status: " + err.Error())
	}
	raw := strings.TrimSpace(cfg)
	if raw == "" {
		return "available", "", nil
	}
	parts := strings.Split(raw, ";")
	state = strings.ToLower(strings.TrimSpace(parts[0]))
	switch state {
	case "available", "building", "busy", "offline":
	default:
		return "", "", errors.New("status must be one of: available, building, busy, offline")
	}
	for i := 1; i < len(parts); i++ {
		p := strings.TrimSpace(parts[i])
		if strings.HasPrefix(strings.ToLower(p), "note=") {
			note = strings.TrimSpace(p[5:])
		}
	}
	return state, note, nil
}
