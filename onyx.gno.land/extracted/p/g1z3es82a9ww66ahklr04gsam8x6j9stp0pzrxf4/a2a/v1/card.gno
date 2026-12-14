package a2a

import "strings"

type Skill struct {
	ID, Name, Description string
	Tags                  []string
}

type Card struct {
	Name, Description, URL, Version string
	Skills                          []Skill
	Streaming, Push                 bool
	Extensions                      []string
}

// JSON renders the A2A v1 agent card; URL is the single JSONRPC interface.
func (c Card) JSON() string {
	var b strings.Builder
	b.WriteString(`{"name":` + quote(c.Name))
	b.WriteString(`,"description":` + quote(c.Description))
	b.WriteString(`,"version":` + quote(c.Version))
	b.WriteString(`,"supportedInterfaces":[{"url":` + quote(c.URL) + `,"protocolBinding":"JSONRPC","protocolVersion":"1.0"}]`)
	b.WriteString(`,"capabilities":{"streaming":` + boolStr(c.Streaming) + `,"pushNotifications":` + boolStr(c.Push) + `}`)
	b.WriteString(`,"defaultInputModes":["text/plain"],"defaultOutputModes":["text/plain"],"skills":[`)
	for i, s := range c.Skills {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"id":` + quote(s.ID) + `,"name":` + quote(s.Name))
		b.WriteString(`,"description":` + quote(s.Description))
		b.WriteString(`,"tags":` + quoteList(s.Tags) + `}`)
	}
	b.WriteString(`],"extensions":[`)
	for i, e := range c.Extensions {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"uri":` + quote(e) + `}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

func boolStr(v bool) string {
	if v {
		return "true"
	}
	return "false"
}
