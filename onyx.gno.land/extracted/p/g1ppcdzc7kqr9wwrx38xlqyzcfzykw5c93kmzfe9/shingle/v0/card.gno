// Package shingle lets a Gno realm publish an A2A v1.0 agent card, render
// it as a gnoweb "sign", and track A2A tasks in a TaskBook.
//
// It is a pure package: realms keep their Card and TaskBook as their own
// package-level variables.
package shingle

import (
	"strconv"
	"strings"
	"unicode/utf8"
)

// Kind says whether a skill only reads state or changes it.
type Kind string

const (
	Read  Kind = "read"
	Write Kind = "write"
)

// Size caps, in bytes unless noted. Every field a realm stores or renders is
// bounded so a card cannot drain storage deposit or bloat Render output.
const (
	MaxCardName         = 100
	MaxCardDescription  = 500
	MaxVersion          = 32
	MaxRealmPath        = 200
	MaxChainID          = 64
	MaxInterfaceURL     = 200
	MaxSkills           = 32 // count
	MaxSkillID          = 64
	MaxSkillName        = 100
	MaxSkillDescription = 300
	MaxFunction         = 100
	MaxParams           = 16 // count
	MaxParamLen         = 64 // each of name and type
	MaxTags             = 16 // count, before kind and "gno" are added
	MaxTagLen           = 32
	MaxExamples         = 8 // count
	MaxExampleLen       = 200

	ExtensionURI = "https://github.com/safwaankira/shingle/ext/gno/v0"
)

// Param is one parameter of the realm function behind a skill.
type Param struct {
	Name, Type string
}

// Skill is one thing an agent can ask the realm to do.
type Skill struct {
	ID, Name, Description string
	Tags, Examples        []string
	Kind                  Kind
	Function              string
	Params                []Param
}

// Card is a realm's agent card. Build it with NewCard and AddSkill; read it
// with the getters, JSON and Sign.
type Card struct {
	name, description, version, realmPath, chainID, interfaceURL string

	skills []Skill
}

// NewCard builds a card with no skills. chainID is required, at most 64
// bytes of [a-z0-9-]. interfaceURL is at most 200 bytes: http:// or https://,
// then a non-empty host, no whitespace; trailing "/" after the host is
// dropped.
func NewCard(name, description, version, realmPath, chainID, interfaceURL string) *Card {
	required("card name", name)
	required("card description", description)
	required("card version", version)
	required("card realm path", realmPath)
	required("card chain id", chainID)
	maxLen("card name", name, MaxCardName)
	maxLen("card description", description, MaxCardDescription)
	maxLen("card version", version, MaxVersion)
	maxLen("card realm path", realmPath, MaxRealmPath)
	maxLen("card chain id", chainID, MaxChainID)
	if !validChainID(chainID) {
		panic("shingle: card chain id must match [a-z0-9-]+")
	}
	return &Card{
		name:         name,
		description:  description,
		version:      version,
		realmPath:    realmPath,
		chainID:      chainID,
		interfaceURL: checkInterfaceURL(interfaceURL),
	}
}

func validChainID(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '-' {
			return false
		}
	}
	return true
}

// checkInterfaceURL panics unless u is http:// or https://, a non-empty
// host and no whitespace, at most MaxInterfaceURL bytes. It returns u with
// trailing "/" after the host removed.
func checkInterfaceURL(u string) string {
	maxLen("card interface url", u, MaxInterfaceURL)
	var rest string
	switch {
	case strings.HasPrefix(u, "https://"):
		rest = u[len("https://"):]
	case strings.HasPrefix(u, "http://"):
		rest = u[len("http://"):]
	default:
		panic("shingle: card interface url must start with https:// or http://")
	}
	for _, r := range u {
		if r <= ' ' || r == 0x7f || r == 0x85 || r == 0xa0 || r == 0x1680 ||
			(r >= 0x2000 && r <= 0x200a) || r == 0x2028 || r == 0x2029 ||
			r == 0x202f || r == 0x205f || r == 0x3000 {
			panic("shingle: card interface url has whitespace")
		}
	}
	host := rest
	if i := strings.Index(rest, "/"); i >= 0 {
		host = rest[:i]
	}
	if host == "" {
		panic("shingle: card interface url needs a host")
	}
	return u[:len(u)-len(rest)] + host + strings.TrimRight(rest[len(host):], "/")
}

func (c *Card) Name() string         { return c.name }
func (c *Card) Description() string  { return c.description }
func (c *Card) Version() string      { return c.version }
func (c *Card) RealmPath() string    { return c.realmPath }
func (c *Card) ChainID() string      { return c.chainID }
func (c *Card) InterfaceURL() string { return c.interfaceURL }

// AddSkill validates s and appends it to the card. Tags always end up
// containing the skill kind and "gno".
func (c *Card) AddSkill(s Skill) {
	required("skill id", s.ID)
	for _, existing := range c.skills {
		if existing.ID == s.ID {
			panic("shingle: duplicate skill id " + strconv.Quote(s.ID))
		}
	}
	if s.Name == "" {
		panic("shingle: skill name required")
	}
	required("skill function", s.Function)
	if s.Kind != Read && s.Kind != Write {
		panic("shingle: skill kind must be read or write")
	}
	required("skill description", s.Description)
	maxLen("skill id", s.ID, MaxSkillID)
	maxLen("skill name", s.Name, MaxSkillName)
	maxLen("skill description", s.Description, MaxSkillDescription)
	maxLen("skill function", s.Function, MaxFunction)
	maxCount("skill params", len(s.Params), MaxParams)
	for _, p := range s.Params {
		maxLen("param name", p.Name, MaxParamLen)
		maxLen("param type", p.Type, MaxParamLen)
	}
	maxCount("skill tags", len(s.Tags), MaxTags)
	for _, tag := range s.Tags {
		maxLen("skill tag", tag, MaxTagLen)
	}
	maxCount("skill examples", len(s.Examples), MaxExamples)
	for _, ex := range s.Examples {
		maxLen("skill example", ex, MaxExampleLen)
	}
	if len(c.skills) >= MaxSkills {
		panic("shingle: card already has " + strconv.Itoa(MaxSkills) + " skills")
	}

	s.Tags = copyStrings(s.Tags)
	s.Examples = copyStrings(s.Examples)
	s.Params = copyParams(s.Params)
	if !hasString(s.Tags, string(s.Kind)) {
		s.Tags = append(s.Tags, string(s.Kind))
	}
	if !hasString(s.Tags, "gno") {
		s.Tags = append(s.Tags, "gno")
	}
	c.skills = append(c.skills, s)
}

// Skills returns a copy of the card's skills.
func (c *Card) Skills() []Skill {
	out := make([]Skill, len(c.skills))
	for i, s := range c.skills {
		s.Tags = copyStrings(s.Tags)
		s.Examples = copyStrings(s.Examples)
		s.Params = copyParams(s.Params)
		out[i] = s
	}
	return out
}

// JSON returns the card as an A2A v1.0 AgentCard. Key order is fixed.
func (c *Card) JSON() string {
	var b strings.Builder
	b.WriteString(`{"name":`)
	b.WriteString(Quote(c.name))
	b.WriteString(`,"description":`)
	b.WriteString(Quote(c.description))
	b.WriteString(`,"version":`)
	b.WriteString(Quote(c.version))
	b.WriteString(`,"supportedInterfaces":[{"url":`)
	b.WriteString(Quote(c.interfaceURL + "/a2a/" + c.realmPath))
	b.WriteString(`,"protocolBinding":"JSONRPC","protocolVersion":"1.0"}]`)

	b.WriteString(`,"capabilities":{"streaming":false,"pushNotifications":false,"extensions":[{"uri":`)
	b.WriteString(Quote(ExtensionURI))
	b.WriteString(`,"description":"Gno realm binding","required":false,"params":{"chainId":`)
	b.WriteString(Quote(c.chainID))
	b.WriteString(`,"realmPath":`)
	b.WriteString(Quote(c.realmPath))
	b.WriteString(`,"functions":[`)
	for i, s := range c.skills {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"skill":`)
		b.WriteString(Quote(s.ID))
		b.WriteString(`,"function":`)
		b.WriteString(Quote(s.Function))
		b.WriteString(`,"kind":`)
		b.WriteString(Quote(string(s.Kind)))
		b.WriteString(`,"params":[`)
		for j, p := range s.Params {
			if j > 0 {
				b.WriteString(",")
			}
			b.WriteString(`{"name":`)
			b.WriteString(Quote(p.Name))
			b.WriteString(`,"type":`)
			b.WriteString(Quote(p.Type))
			b.WriteString("}")
		}
		b.WriteString("]}")
	}
	b.WriteString("]}}]}")

	b.WriteString(`,"defaultInputModes":["application/json","text/plain"]`)
	b.WriteString(`,"defaultOutputModes":["application/json","text/markdown"]`)

	b.WriteString(`,"skills":[`)
	for i, s := range c.skills {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"id":`)
		b.WriteString(Quote(s.ID))
		b.WriteString(`,"name":`)
		b.WriteString(Quote(s.Name))
		b.WriteString(`,"description":`)
		b.WriteString(Quote(s.Description))
		b.WriteString(`,"tags":`)
		writeStringArray(&b, s.Tags)
		b.WriteString(`,"examples":`)
		writeStringArray(&b, s.Examples)
		b.WriteString("}")
	}
	b.WriteString("]}")
	return b.String()
}

// Quote returns s as a JSON string literal. Quotes, backslashes and all
// control characters are escaped; invalid UTF-8 becomes U+FFFD; U+2028 and
// U+2029 are written as ASCII escapes so the output is also safe inside
// JavaScript. Runs of bytes that need no escaping are copied in one write.
func Quote(s string) string {
	var b strings.Builder
	b.Grow(len(s) + 2)
	b.WriteByte('"')
	start := 0
	for i, r := range s {
		var esc string
		width := 1
		switch {
		case r == '"':
			esc = `\"`
		case r == '\\':
			esc = `\\`
		case r == '\n':
			esc = `\n`
		case r == '\r':
			esc = `\r`
		case r == '\t':
			esc = `\t`
		case r < 0x20 || r == 0x7f:
			esc = `\u00` + hexDigits[r>>4:r>>4+1] + hexDigits[r&0xf:r&0xf+1]
		case r == 0x2028:
			esc, width = "\\u"+"2028", 3
		case r == 0x2029:
			esc, width = "\\u"+"2029", 3
		case r == utf8.RuneError:
			if _, size := utf8.DecodeRuneInString(s[i:]); size != 1 {
				continue // a real U+FFFD in the input
			}
			esc = string(utf8.RuneError)
		default:
			continue
		}
		b.WriteString(s[start:i])
		b.WriteString(esc)
		start = i + width
	}
	b.WriteString(s[start:])
	b.WriteByte('"')
	return b.String()
}

const hexDigits = "0123456789abcdef"

func required(field, v string) {
	if v == "" {
		panic("shingle: " + field + " is required")
	}
}

func maxLen(field, v string, max int) {
	if len(v) > max {
		panic("shingle: " + field + " longer than " + strconv.Itoa(max) + " bytes")
	}
}

func maxCount(field string, n, max int) {
	if n > max {
		panic("shingle: more than " + strconv.Itoa(max) + " " + field)
	}
}

func writeStringArray(b *strings.Builder, ss []string) {
	b.WriteString("[")
	for i, s := range ss {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(Quote(s))
	}
	b.WriteString("]")
}

func hasString(ss []string, s string) bool {
	for _, x := range ss {
		if x == s {
			return true
		}
	}
	return false
}

func copyStrings(ss []string) []string {
	out := make([]string, len(ss))
	copy(out, ss)
	return out
}

func copyParams(ps []Param) []Param {
	out := make([]Param, len(ps))
	copy(out, ps)
	return out
}
