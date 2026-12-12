package crowdpad

import (
	"chain/markdown"
	"encoding/hex"
	"strconv"
	"strings"
	"unicode/utf8"

	chip8 "gno.land/p/nym-crowdpad001/dev0/chip8/v0"
)

// Upload registers a CHIP-8 program and returns its ROM id.
//
//   - romHex: the program bytes as hex, 2 to 3,584 bytes (they load at 0x200).
//     CHIP-8 opcodes only: SUPER-CHIP and XO-CHIP opcodes trap.
//   - licence is required (an SPDX id such as CC0-1.0 or MIT). Upload only
//     what you wrote or what its licence lets you share; no commercial ROM packs.
//   - profile: "vip" (default when empty) or "octo" quirks.
//   - keyMap (optional): role hints for the keypad, e.g. "2:^ 4:< 6:> 8:v",
//     up to 16 entries of <hex key>:<label of 1-4 characters>.
//
// Each address may upload 10 ROMs. The same bytes register once, so the
// first uploader of a program sets its name, author and licence (the admin
// can Relabel or Hide a mislabelled one). Uploads by anyone but the admin start
// unreviewed: listed as text only, and only the uploader and the admin can
// start a machine from them, until the admin reviews them with Hide(id, false).
func Upload(cur realm, name, author, licence, profile, keyMap, romHex string) string {
	who := caller(cur)
	name = checkText("name", name, maxNameLen)
	author = checkText("author", author, maxAuthorLen)
	licence = checkText("licence", licence, maxLicenceLen)
	if profile == "" {
		profile = chip8.DefaultProfile
	}
	if _, err := chip8.Profile(profile); err != nil {
		panic("crowdpad: profile must be \"vip\" or \"octo\"")
	}
	keyMap = checkKeyMap(keyMap)
	bytes, err := hex.DecodeString(strings.TrimSpace(romHex))
	if err != nil {
		panic("crowdpad: romHex is not valid hex")
	}
	if len(bytes) < 2 || len(bytes) > chip8.MaxRomSize {
		panic("crowdpad: a ROM must be 2-" + strconv.Itoa(chip8.MaxRomSize) + " bytes, got " + strconv.Itoa(len(bytes)))
	}
	h := romHash(bytes)
	if prev := RomByHash(h); prev != "" {
		panic("crowdpad: these bytes are already registered as ROM " + prev)
	}
	n := 0
	if v := uploadsBy.Get(who.String()); v != nil {
		n = v.(int)
	}
	if n >= MaxUploadsPerAddress {
		panic("crowdpad: " + who.String() + " has uploaded " + strconv.Itoa(n) + " ROMs (the cap)")
	}
	nextRom++
	r := &Rom{
		ID:       strconv.FormatUint(nextRom, 10),
		Name:     name,
		Author:   author,
		Licence:  licence,
		Profile:  profile,
		KeyMap:   keyMap,
		Bytes:    bytes,
		Hash:     h,
		Uploader: who,
		Height:   height(),
		Reviewed: who == admin,
	}
	roms.Set(key(r.ID), r)
	if r.Reviewed {
		listed.Set(key(r.ID), r)
	} else {
		pending.Set(key(r.ID), r)
	}
	romByHash.Set(h, r.ID)
	uploadsBy.Set(who.String(), n+1)
	return r.ID
}

// Hide is the admin's review switch: hidden=false lists ROM id in the
// gallery (reviewed, with a thumbnail); hidden=true delists it from the
// gallery and the unreviewed list. Machines already running it keep running.
func Hide(cur realm, id string, hidden bool) {
	if caller(cur) != admin {
		panic("crowdpad: only the admin can review or hide ROMs")
	}
	r := mustRom(id)
	r.Hidden = hidden
	pending.Remove(key(r.ID))
	if hidden {
		listed.Remove(key(r.ID))
		return
	}
	r.Reviewed = true
	listed.Set(key(r.ID), r)
}

// Relabel corrects a ROM's metadata: name, author, licence, quirk profile and
// key map, checked like Upload. The bytes (and so the id and hash) never
// change, and the review state stays as it is. Needed because the same bytes
// register once: without it a mislabelled ROM could only be hidden, and the
// correct registration would stay blocked by its hash. Machines already
// running the ROM keep the profile they booted with until they Reset. Admin
// only.
func Relabel(cur realm, id, name, author, licence, profile, keyMap string) {
	mustAdmin(caller(cur), "Relabel")
	r := mustRom(id)
	name = checkText("name", name, maxNameLen)
	author = checkText("author", author, maxAuthorLen)
	licence = checkText("licence", licence, maxLicenceLen)
	if profile == "" {
		profile = chip8.DefaultProfile
	}
	if _, err := chip8.Profile(profile); err != nil {
		panic("crowdpad: profile must be \"vip\" or \"octo\"")
	}
	r.Name, r.Author, r.Licence, r.Profile, r.KeyMap = name, author, licence, profile, checkKeyMap(keyMap)
}

// checkText trims s and requires 1..max bytes of printable text on one line.
func checkText(field, s string, max int) string {
	s = strings.TrimSpace(s)
	if s == "" {
		panic("crowdpad: " + field + " is required")
	}
	if len(s) > max {
		panic("crowdpad: " + field + " is longer than " + strconv.Itoa(max) + " bytes")
	}
	if !utf8.ValidString(s) {
		panic("crowdpad: " + field + " is not valid UTF-8")
	}
	if markdown.StripBidiAndZeroWidth(s) != s {
		panic("crowdpad: " + field + " has an invisible or direction-changing character")
	}
	for _, c := range s {
		if c < 0x20 || c == 0x7F || (c >= 0x80 && c < 0xA0) || c == '|' {
			panic("crowdpad: " + field + " has a control character or '|'")
		}
	}
	return s
}

// checkKeyMap validates "k:label k:label ..." and returns it normalised
// (single spaces, upper-case keys).
func checkKeyMap(s string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		return ""
	}
	if len(s) > maxKeyMapLen {
		panic("crowdpad: keyMap is longer than " + strconv.Itoa(maxKeyMapLen) + " bytes")
	}
	fields := strings.Fields(s)
	if len(fields) > 16 {
		panic("crowdpad: keyMap has more than 16 entries")
	}
	var seen uint16
	out := make([]string, 0, len(fields))
	for _, f := range fields {
		k, label, ok := strings.Cut(f, ":")
		kv := hexKey(k)
		n := utf8.RuneCountInString(label)
		if !ok || kv < 0 || n < 1 || n > 4 {
			panic("crowdpad: keyMap entries look like 2:^ (hex key, colon, 1-4 characters), got " + strconv.Quote(clip(f, 12)))
		}
		if seen&(1<<uint(kv)) != 0 {
			panic("crowdpad: keyMap names key " + strings.ToUpper(k) + " twice")
		}
		seen |= 1 << uint(kv)
		checkText("keyMap label", label, 16)
		out = append(out, strings.ToUpper(k)+":"+label)
	}
	return strings.Join(out, " ")
}

func hexKey(k string) int {
	if len(k) != 1 {
		return -1
	}
	c := k[0]
	switch {
	case c >= '0' && c <= '9':
		return int(c - '0')
	case c >= 'a' && c <= 'f':
		return int(c-'a') + 10
	case c >= 'A' && c <= 'F':
		return int(c-'A') + 10
	}
	return -1
}

// keyLabel returns the role hint the ROM's key map gives key k, or "".
func keyLabel(r *Rom, k int) string {
	if r == nil || r.KeyMap == "" {
		return ""
	}
	for _, f := range strings.Fields(r.KeyMap) {
		key, label, _ := strings.Cut(f, ":")
		if hexKey(key) == k {
			return label
		}
	}
	return ""
}
