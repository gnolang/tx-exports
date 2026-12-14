// Propforge: a registry of reusable, parametric 3D models for Gno builders.
//
// Model files live off-chain (https or ipfs). The chain records who published
// what: author, version, file location, content hash, license, the model's
// adjustable parameters, and fork lineage. Versions are immutable: a new
// version is a new entry, so anything that pins "bookshelf@2" never changes
// underneath its owner.
//
// Rules enforced here:
//   - The author is always the transaction caller, never an argument.
//   - Validate before mutate. A failed call leaves state untouched.
//   - Every user-supplied string that is rendered is checked for
//     markdown-breaking characters first.
//   - Forks inherit the parent's license and record lineage. Models under a
//     "custom" license can only be forked by their own author, or by someone
//     holding a valid Wristband pass for the "propforge" venue (ForkWithPass).
//   - Wristband, the lendable expiring pass, is a feature of this same realm
//     (band.gno). Any realm, 3D or not, can use it through IsValid.
//   - A model is either a voxel program stored on-chain (package voxel), or a
//     reference to files off-chain (uri + hash).
package propforge

import (
	"bytes"
	"chain"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1xlctt0s9japau5n4afdgzqudpx5rj8eplew93q/params"
	"gno.land/p/g1xlctt0s9japau5n4afdgzqudpx5rj8eplew93q/voxel"
)

// RealmPath is this realm's package path. scripts/configure.mjs rewrites it
// together with the venue paths before deployment.
const RealmPath = "gno.land/r/g1xlctt0s9japau5n4afdgzqudpx5rj8eplew93q/propforge"

// ForkVenue is the Wristband venue whose pass lets its holder fork models
// published under the "custom" license.
const ForkVenue = "propforge"

const (
	maxModelsPerAuthor = 50
	maxVersions        = 20
	maxTags            = 5
	maxLineage         = 10
)

var allowedLicenses = []string{"CC0", "CC-BY", "CC-BY-SA", "MIT", "custom"}

// Model is one immutable version of a model.
type Model struct {
	ID          string
	Version     int
	Name        string
	Description string
	Tags        []string
	Author      address
	URI         string // where the files live (off-chain)
	ContentHash string // hex hash of the files, so a version can be verified
	License     string
	ParamSpec   string // see package params
	Program     string // voxel program (package voxel), or "" for a file-based model
	ForkedFrom  string // "id@version" of the parent, or ""
	CreatedAt   int64
}

var (
	models = make(map[string]*Model) // "id@version" -> model
	ids    []string                  // model IDs in first-publish order
	latest = make(map[string]int)    // id -> latest version
)

func key(id string, version int) string {
	return id + "@" + strconv.Itoa(version)
}

func store(m *Model) {
	if latest[m.ID] == 0 {
		ids = append(ids, m.ID)
	}
	latest[m.ID] = m.Version
	models[key(m.ID, m.Version)] = m
}

func licenseOK(l string) bool {
	for _, a := range allowedLicenses {
		if a == l {
			return true
		}
	}
	return false
}

func countByAuthor(a address) int {
	n := 0
	for _, id := range ids {
		if models[key(id, latest[id])].Author == a {
			n++
		}
	}
	return n
}

// Publish creates version 1 of a new model, or the next version of a model the
// caller authored (the license and fork lineage carry over; the license
// argument is then ignored). It returns the new "id@version".
func Publish(cur realm, id, name, description, tags, uri, contentHash, license, paramSpec, program string) (string, error) {
	caller := cur.Previous().Address()
	if caller == address("") {
		return "", errors.New("propforge: empty caller")
	}
	if !params.ValidName(id) {
		return "", errors.New("propforge: invalid model ID")
	}
	tagList, err := validate(name, description, tags, uri, contentHash, paramSpec, program)
	if err != nil {
		return "", err
	}

	v := latest[id]
	forkedFrom := ""
	if v > 0 {
		prev := models[key(id, v)]
		if prev.Author != caller {
			return "", errors.New("propforge: only the author can publish a new version")
		}
		if v >= maxVersions {
			return "", errors.New("propforge: version limit reached")
		}
		license = prev.License
		forkedFrom = prev.ForkedFrom
	} else {
		if !licenseOK(license) {
			return "", errors.New("propforge: license must be CC0, CC-BY, CC-BY-SA, MIT or custom")
		}
		if countByAuthor(caller) >= maxModelsPerAuthor {
			return "", errors.New("propforge: model limit reached for this address")
		}
	}

	m := &Model{
		ID: id, Version: v + 1, Name: name, Description: description, Tags: tagList,
		Author: caller, URI: uri, ContentHash: contentHash, License: license,
		ParamSpec: paramSpec, Program: program, ForkedFrom: forkedFrom, CreatedAt: time.Now().Unix(),
	}
	store(m)

	ref := key(id, m.Version)
	chain.Emit("ModelPublished", "ref", ref, "author", caller.String(), "license", license)
	return ref, nil
}

// Fork publishes a remix of an existing model under a new ID. It inherits the
// parent's license and records lineage. parentRef is "id@version" (or "id" for
// the latest version). Models under the "custom" license can only be forked by
// their author; see ForkWithPass for the pass route.
func Fork(cur realm, parentRef, id, name, description, tags, uri, contentHash, paramSpec, program string) (string, error) {
	caller := cur.Previous().Address()
	return doFork(caller, false, parentRef, id, name, description, tags, uri, contentHash, paramSpec, program)
}

// ForkWithPass is Fork for a caller who holds a valid Wristband pass for the
// "propforge" venue. A pass can be lent for a window and expires on its own, so
// an author can let a collaborator fork a "custom" model for an hour without
// giving the license away. A failed pass check changes nothing.
func ForkWithPass(cur realm, passID, parentRef, id, name, description, tags, uri, contentHash, paramSpec, program string) (string, error) {
	caller := cur.Previous().Address()
	if !IsValid(passID, caller, ForkVenue) {
		return "", errors.New("propforge: pass not valid for the propforge venue")
	}
	return doFork(caller, true, parentRef, id, name, description, tags, uri, contentHash, paramSpec, program)
}

func doFork(caller address, passOK bool, parentRef, id, name, description, tags, uri, contentHash, paramSpec, program string) (string, error) {
	if caller == address("") {
		return "", errors.New("propforge: empty caller")
	}
	ref, err := params.ParseRef(parentRef)
	if err != nil {
		return "", err
	}
	pv := ref.Version
	if pv == 0 {
		pv = latest[ref.ID]
	}
	parent, ok := models[key(ref.ID, pv)]
	if !ok {
		return "", errors.New("propforge: parent model not found")
	}
	if parent.License == "custom" && parent.Author != caller && !passOK {
		return "", errors.New("propforge: this model's custom license does not allow forks")
	}
	if !params.ValidName(id) {
		return "", errors.New("propforge: invalid model ID")
	}
	if latest[id] > 0 {
		return "", errors.New("propforge: model ID already taken")
	}
	tagList, err := validate(name, description, tags, uri, contentHash, paramSpec, program)
	if err != nil {
		return "", err
	}
	if countByAuthor(caller) >= maxModelsPerAuthor {
		return "", errors.New("propforge: model limit reached for this address")
	}

	m := &Model{
		ID: id, Version: 1, Name: name, Description: description, Tags: tagList,
		Author: caller, URI: uri, ContentHash: contentHash, License: parent.License,
		ParamSpec: paramSpec, Program: program, ForkedFrom: key(parent.ID, parent.Version),
		CreatedAt: time.Now().Unix(),
	}
	store(m)

	out := key(id, 1)
	chain.Emit("ModelForked", "ref", out, "parent", m.ForkedFrom, "author", caller.String())
	return out, nil
}

// GetModel returns a copy of one version. Non-crossing.
func GetModel(id string, version int) (Model, bool) {
	m, ok := models[key(id, version)]
	if !ok {
		return Model{}, false
	}
	return *m, true
}

// LatestVersion returns the newest version number, or 0. Non-crossing.
func LatestVersion(id string) int {
	return latest[id]
}

// ModelCount returns the number of distinct model IDs. Non-crossing.
func ModelCount() int {
	return len(ids)
}

// Resolve looks up the model named by ref ("id@version?name=value&...") and
// returns it with every parameter resolved to a value (defaults filled in,
// unknown names and out-of-range values rejected). A ref without a version
// means the latest. Non-crossing: other realms and frontends call this.
func Resolve(refStr string) (Model, map[string]string, error) {
	ref, err := params.ParseRef(refStr)
	if err != nil {
		return Model{}, nil, err
	}
	v := ref.Version
	if v == 0 {
		v = latest[ref.ID]
	}
	m, ok := models[key(ref.ID, v)]
	if !ok {
		return Model{}, nil, errors.New("propforge: model not found")
	}
	specs, err := params.ParseSpecs(m.ParamSpec)
	if err != nil {
		return Model{}, nil, err
	}
	values, err := params.Resolve(specs, ref.Values)
	if err != nil {
		return Model{}, nil, err
	}
	return *m, values, nil
}

// Lineage returns the chain of ancestors of a model, nearest first.
func Lineage(id string, version int) []string {
	var out []string
	m, ok := models[key(id, version)]
	for ok && m.ForkedFrom != "" && len(out) < maxLineage {
		out = append(out, m.ForkedFrom)
		m, ok = models[m.ForkedFrom]
	}
	return out
}

func validate(name, description, tags, uri, hash, paramSpec, program string) ([]string, error) {
	if !safeText(name, 1, 40) {
		return nil, errors.New("propforge: invalid name")
	}
	if !safeText(description, 1, 200) {
		return nil, errors.New("propforge: invalid description")
	}
	tagList, err := parseTags(tags)
	if err != nil {
		return nil, err
	}
	if len(paramSpec) > 500 {
		return nil, errors.New("propforge: params schema too long")
	}
	specs, err := params.ParseSpecs(paramSpec)
	if err != nil {
		return nil, errors.New("propforge: bad params: " + err.Error())
	}
	if program != "" {
		names := make([]string, 0, len(specs))
		for _, sp := range specs {
			names = append(names, sp.Name)
		}
		if err := voxel.Validate(program, names); err != nil {
			return nil, err
		}
		// A voxel model carries its own data: files are optional, but if one
		// is given it must be well formed.
		if uri == "" && hash == "" {
			return tagList, nil
		}
	}
	if !validURI(uri) {
		return nil, errors.New("propforge: uri must be https:// or ipfs:// with no spaces or quotes")
	}
	if !validHash(hash) {
		return nil, errors.New("propforge: content hash must be 16-128 hex characters")
	}
	return tagList, nil
}

func parseTags(tags string) ([]string, error) {
	if strings.TrimSpace(tags) == "" {
		return nil, nil
	}
	parts := strings.Split(tags, ",")
	if len(parts) > maxTags {
		return nil, errors.New("propforge: at most 5 tags")
	}
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if !validTag(p) {
			return nil, errors.New("propforge: invalid tag")
		}
		out = append(out, p)
	}
	return out, nil
}

func validTag(t string) bool {
	if len(t) < 2 || len(t) > 16 {
		return false
	}
	for i := 0; i < len(t); i++ {
		c := t[i]
		if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') {
			continue
		}
		return false
	}
	return true
}

func validURI(u string) bool {
	if len(u) > 200 {
		return false
	}
	if !strings.HasPrefix(u, "https://") && !strings.HasPrefix(u, "ipfs://") {
		return false
	}
	if u == "https://" || u == "ipfs://" {
		return false
	}
	for i := 0; i < len(u); i++ {
		c := u[i]
		if c <= ' ' || c == 127 || c == '"' || c == '\'' || c == '`' || c == '<' || c == '>' ||
			c == '\\' || c == '[' || c == ']' || c == '(' || c == ')' || c == '|' {
			return false
		}
	}
	return true
}

func validHash(h string) bool {
	if len(h) < 16 || len(h) > 128 {
		return false
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		if (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F') {
			continue
		}
		return false
	}
	return true
}

// safeText accepts printable text without characters that could break the
// markdown or JSON this realm renders.
func safeText(s string, min, max int) bool {
	if len(s) < min || len(s) > max {
		return false
	}
	if strings.TrimSpace(s) == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < ' ' || c == 127 {
			return false
		}
		switch c {
		case '`', '<', '>', '[', ']', '|', '"', '\\':
			return false
		}
	}
	return true
}

// Render serves the library, one model, and JSON views for frontends.
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "band":
		return renderBandHome(time.Now().Unix())
	case path == "venues":
		return renderVenues()
	case strings.HasPrefix(path, "pass/"):
		return renderPass(strings.TrimPrefix(path, "pass/"), time.Now().Unix())
	case path == "json/passes":
		return renderJSONPasses(time.Now().Unix())
	case path == "json/venues":
		return renderJSONVenues(time.Now().Unix())
	case path == "json/policy":
		return renderJSONPolicy(time.Now().Unix())
	case strings.HasPrefix(path, "json/pass/"):
		return renderJSONPass(strings.TrimPrefix(path, "json/pass/"), time.Now().Unix())
	case path == "json/models":
		return renderJSONModels()
	case strings.HasPrefix(path, "json/model/"):
		return renderJSONModel(strings.TrimPrefix(path, "json/model/"))
	case strings.HasPrefix(path, "model/"):
		return renderModel(strings.TrimPrefix(path, "model/"))
	default:
		return "# Not found\n\nNo such Propforge page.\n"
	}
}

func lookup(refStr string) (*Model, bool) {
	ref, err := params.ParseRef(refStr)
	if err != nil {
		return nil, false
	}
	v := ref.Version
	if v == 0 {
		v = latest[ref.ID]
	}
	m, ok := models[key(ref.ID, v)]
	return m, ok
}

func renderHome() string {
	var b bytes.Buffer
	b.WriteString("# Propforge\n\nReusable, parametric 3D models for Gno builders. ")
	b.WriteString("Pin a version, set its parameters, or fork it.\n\n")
	b.WriteString("- Wristband passes: [lend, expire, revoke](")
	b.WriteString(realmLink(RealmPath))
	b.WriteString(":band)\n")
	b.WriteString("- Models: **")
	b.WriteString(strconv.Itoa(len(ids)))
	b.WriteString("**\n\n## Models\n\n")
	if len(ids) == 0 {
		b.WriteString("_No models yet. Publish the first one._\n")
		return b.String()
	}
	for _, id := range ids {
		m := models[key(id, latest[id])]
		b.WriteString("- [")
		b.WriteString(m.Name)
		b.WriteString("](")
		b.WriteString(realmLink(RealmPath))
		b.WriteString(":model/")
		b.WriteString(key(m.ID, m.Version))
		b.WriteString(") `")
		b.WriteString(key(m.ID, m.Version))
		b.WriteString("` · ")
		b.WriteString(m.License)
		if m.ForkedFrom != "" {
			b.WriteString(" · fork of `")
			b.WriteString(m.ForkedFrom)
			b.WriteString("`")
		}
		b.WriteString("\n")
	}
	return b.String()
}

func renderModel(refStr string) string {
	m, ok := lookup(refStr)
	if !ok {
		return "# Model not found\n"
	}
	var b bytes.Buffer
	b.WriteString("# ")
	b.WriteString(m.Name)
	b.WriteString("\n\n")
	b.WriteString(m.Description)
	b.WriteString("\n\n- Ref: `")
	b.WriteString(key(m.ID, m.Version))
	b.WriteString("` (latest is ")
	b.WriteString(strconv.Itoa(latest[m.ID]))
	b.WriteString(")\n- Author: `")
	b.WriteString(m.Author.String())
	b.WriteString("`\n- License: ")
	b.WriteString(m.License)
	b.WriteString("\n- Parameters: `")
	b.WriteString(m.ParamSpec)
	b.WriteString("`\n")
	if m.Program != "" {
		b.WriteString("- Format: voxel program stored on-chain\n- Program: `")
		b.WriteString(m.Program)
		b.WriteString("`\n")
	}
	if m.URI != "" {
		b.WriteString("- Files: ")
		b.WriteString(m.URI)
		b.WriteString("\n- Hash: `")
		b.WriteString(m.ContentHash)
		b.WriteString("`\n")
	}
	if len(m.Tags) > 0 {
		b.WriteString("- Tags: ")
		b.WriteString(strings.Join(m.Tags, ", "))
		b.WriteString("\n")
	}
	if lin := Lineage(m.ID, m.Version); len(lin) > 0 {
		b.WriteString("- Lineage: ")
		b.WriteString(strings.Join(lin, " ← "))
		b.WriteString("\n")
	}
	return b.String()
}

func jsonModel(b *bytes.Buffer, m *Model) {
	b.WriteString(`{"id":`)
	b.WriteString(strconv.Quote(m.ID))
	b.WriteString(`,"version":`)
	b.WriteString(strconv.Itoa(m.Version))
	b.WriteString(`,"latest":`)
	b.WriteString(strconv.Itoa(latest[m.ID]))
	b.WriteString(`,"name":`)
	b.WriteString(strconv.Quote(m.Name))
	b.WriteString(`,"description":`)
	b.WriteString(strconv.Quote(m.Description))
	b.WriteString(`,"author":`)
	b.WriteString(strconv.Quote(m.Author.String()))
	b.WriteString(`,"uri":`)
	b.WriteString(strconv.Quote(m.URI))
	b.WriteString(`,"hash":`)
	b.WriteString(strconv.Quote(m.ContentHash))
	b.WriteString(`,"license":`)
	b.WriteString(strconv.Quote(m.License))
	b.WriteString(`,"params":`)
	b.WriteString(strconv.Quote(m.ParamSpec))
	b.WriteString(`,"program":`)
	b.WriteString(strconv.Quote(m.Program))
	b.WriteString(`,"forkedFrom":`)
	b.WriteString(strconv.Quote(m.ForkedFrom))
	b.WriteString(`,"tags":[`)
	for i, t := range m.Tags {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.Quote(t))
	}
	b.WriteString(`]}`)
}

func renderJSONModels() string {
	var b bytes.Buffer
	b.WriteString(`{"models":[`)
	for i, id := range ids {
		if i > 0 {
			b.WriteString(",")
		}
		jsonModel(&b, models[key(id, latest[id])])
	}
	b.WriteString(`]}`)
	return b.String()
}

func renderJSONModel(refStr string) string {
	m, ok := lookup(refStr)
	if !ok {
		return `{"found":false}`
	}
	var b bytes.Buffer
	b.WriteString(`{"found":true,"model":`)
	jsonModel(&b, m)
	b.WriteString(`}`)
	return b.String()
}
