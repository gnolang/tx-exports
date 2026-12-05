// portregistry stores project ownership and metadata commitments.
// The module path is the funded Onyx account g1wsvjgk5q9le7hmu6pfncde0x3ps9z5ssuxca54.
// That account must sign addpkg. The key is not stored in this repository.
// Username namespaces are not assumed to be available.
package portregistry

import (
	"chain"
	"errors"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

var (
	errExists    = errors.New("project already exists")
	errMissing   = errors.New("project not found")
	errForbidden = errors.New("caller is not allowed")
	errID        = errors.New("invalid project id")

	projects avl.Tree
)

type project struct {
	id        string
	owner     address
	metadata  string
	status    string
	created   int64
	version   int64
	managers  avl.Tree
	tokenPaths avl.Tree
}

func validID(id string) bool {
	if len(id) < 2 || len(id) > 48 {
		return false
	}
	for _, c := range id {
		if (c < 'a' || c > 'z') && (c < '0' || c > '9') && c != '-' {
			return false
		}
	}
	return !strings.HasPrefix(id, "-") && !strings.HasSuffix(id, "-")
}

func must(id string) *project {
	value := projects.Get(id)
	if value == nil {
		panic(errMissing)
	}
	return value.(*project)
}

func assertManager(cur realm, id string) *project {
	item := must(id)
	caller := cur.Previous().Address()
	if caller == item.owner {
		return item
	}
	if item.managers.Get(caller.String()) == nil {
		panic(errForbidden)
	}
	return item
}

func Create(cur realm, id string, metadata string) {
	if !validID(id) {
		panic(errID)
	}
	if projects.Has(id) {
		panic(errExists)
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic(errForbidden)
	}
	item := &project{
		id:       id,
		owner:    caller,
		metadata: metadata,
		status:   "registered",
		created:  time.Now().Unix(),
		version:  1,
	}
	projects.Set(id, item)
	chain.Emit("ProjectCreated", "id", id, "owner", caller.String())
}

func SetMetadata(cur realm, id string, metadata string) {
	item := assertManager(cur, id)
	item.metadata = metadata
	item.version++
}

func AddManager(cur realm, id string, manager address) {
	item := must(id)
	if cur.Previous().Address() != item.owner {
		panic(errForbidden)
	}
	if !manager.IsValid() {
		panic(errors.New("invalid address"))
	}
	item.managers.Set(manager.String(), true)
}

func RegisterToken(cur realm, id string, packagePath string) {
	item := assertManager(cur, id)
	if !strings.HasPrefix(packagePath, "gno.land/r/") {
		panic(errors.New("token path must be a realm"))
	}
	item.tokenPaths.Set(packagePath, true)
	item.version++
	chain.Emit("TokenRegistered", "id", id, "path", packagePath)
}

func ProjectOwner(id string) address {
	return must(id).owner
}

func Render(path string) string {
	if path == "" {
		return "# Port registry\n\nOpen a project id to read its public commitment.\nVerification stored here is ownership of this record, not a security certification.\n"
	}
	item := projects.Get(path)
	if item == nil {
		return "Project not found.\n"
	}
	current := item.(*project)
	return ufmt.Sprintf("# %s\n\n- Owner: %s\n- Status: %s\n- Metadata: %s\n- Version: %d\n", current.id, current.owner, current.status, current.metadata, current.version)
}
