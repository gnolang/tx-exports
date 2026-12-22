package chip8

import "errors"

// Quirks are the behaviours CHIP-8 interpreters disagree on. Each flag is
// named after the behaviour it turns ON; the comment gives the alternative.
//
// Profile values and their public sources:
//
//	flag            vip    octo   behaviour when true
//	VFReset         true   false  8XY1/8XY2/8XY3 set VF = 0 after the logic op
//	MemIncI         true   true   FX55/FX65 leave I = I + X + 1 (false: I unchanged)
//	DisplayWait     true   false  DXYN idles to the next frame boundary (max 1 sprite per frame)
//	Clipping        true   false  sprite pixels past an edge are dropped (false: they wrap)
//	ShiftVY         true   true   8XY6/8XYE shift VY into VX (false: shift VX in place)
//	JumpVX          false  false  BXNN jumps to XNN + VX (false: BNNN jumps to NNN + V0)
//	CyclesPerFrame  10     10     instructions per virtual 60 Hz frame (timer tick)
//
// vip = the original COSMAC VIP interpreter. Values: Octo's "chip8"
// compatibility preset (github.com/JohnEarnest/Octo, commit 76f816c,
// js/tool-options.js line 9). The six behaviours are described in the
// Timendus chip8-test-suite README (commit 29996e2, lines 353-384), whose
// quirks ROM tests them; running that ROM against this profile is the
// independent conformance check (oracle run, not part of these unit tests).
//
// octo = Octo's default "octo" preset for CHIP-8 programs: every Octo quirk
// flag off (js/tool-options.js line 11; js/emulator.js lines 214-220). Octo
// names flags after the deviation, so its shiftQuirks=0 means ShiftVY=true,
// loadStoreQuirks=0 means MemIncI=true, logicQuirks=0 means VFReset=false,
// clipQuirks=0 means Clipping=false, vBlankQuirks=0 means DisplayWait=false,
// jumpQuirks=0 means JumpVX=false. Octo's seventh flag, vfOrderQuirks, is
// off in every preset; this package matches it with no flag: 8XY4-8XYE
// always write VF after the result.
//
// CyclesPerFrame is a clock setting, not a compatibility flag, and is 10 in
// both profiles so 600 cycles = 1 s of virtual time (Octo's own default
// speed is 20 cycles per frame, js/emulator.js line 207).
//
// Both profiles run CHIP-8 opcodes only. SCHIP and XO-CHIP are different
// instruction sets; their opcodes trap (00xx ones as FaultMachineCode, the
// rest as FaultUnknownOpcode).
type Quirks struct {
	VFReset        bool
	MemIncI        bool
	DisplayWait    bool
	Clipping       bool
	ShiftVY        bool
	JumpVX         bool
	CyclesPerFrame uint16
}

// DefaultProfile is the profile a ROM gets when none is named.
const DefaultProfile = "vip"

// DefaultCyclesPerFrame gives 600 cycles per virtual second.
const DefaultCyclesPerFrame = 10

// Profiles lists the named quirk profiles in display order.
func Profiles() []string {
	return []string{"vip", "octo"}
}

// Profile returns the quirk set of a named profile: "vip" or "octo".
func Profile(name string) (Quirks, error) {
	switch name {
	case "vip":
		return Quirks{
			VFReset:        true,
			MemIncI:        true,
			DisplayWait:    true,
			Clipping:       true,
			ShiftVY:        true,
			JumpVX:         false,
			CyclesPerFrame: DefaultCyclesPerFrame,
		}, nil
	case "octo":
		return Quirks{
			VFReset:        false,
			MemIncI:        true,
			DisplayWait:    false,
			Clipping:       false,
			ShiftVY:        true,
			JumpVX:         false,
			CyclesPerFrame: DefaultCyclesPerFrame,
		}, nil
	}
	return Quirks{}, errors.New("chip8: unknown quirk profile " + quote(name) + " (want \"vip\" or \"octo\")")
}

// quote wraps s in double quotes, replacing anything outside printable ASCII.
func quote(s string) string {
	b := make([]byte, 0, len(s)+2)
	b = append(b, '"')
	for i := 0; i < len(s) && i < 32; i++ {
		c := s[i]
		if c < 0x20 || c > 0x7E || c == '"' || c == '\\' {
			c = '?'
		}
		b = append(b, c)
	}
	b = append(b, '"')
	return string(b)
}
