package croftkit

import (
	"errors"
	"strconv"
	"strings"
)

// BioWidget is the pure core widget for rendering a short sanitized bio block.
type BioWidget struct{}

func (BioWidget) Kind() string { return "bio" }

func (BioWidget) Describe() string {
	return "Short bio text (max 512 bytes, sanitized markdown)"
}

func (BioWidget) ValidateCfg(cfg string) error {
	if len(cfg) > MaxSlotCfgBytes {
		return errors.New("bio exceeds max size of " + strconv.Itoa(MaxSlotCfgBytes) + " bytes")
	}
	if err := CheckPrintableSingleLine(cfg); err != nil {
		return errors.New("bio: " + err.Error())
	}
	if strings.TrimSpace(cfg) == "" {
		return errors.New("bio cannot be empty")
	}
	return nil
}

func (BioWidget) Render(ctx RenderCtx) string {
	if err := (BioWidget{}).ValidateCfg(ctx.Cfg); err != nil {
		return ""
	}
	return SanitizeBlock(strings.TrimSpace(ctx.Cfg))
}
