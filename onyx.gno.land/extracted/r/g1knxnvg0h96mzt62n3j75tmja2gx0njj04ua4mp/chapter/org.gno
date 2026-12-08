package chapter

import (
	"chain"
	"time"

	el "gno.land/p/g1knxnvg0h96mzt62n3j75tmja2gx0njj04ua4mp/electionlogic"
)

// CreateOrg registers an organisation. The caller becomes its founder and
// the officer of its elections. Slugs are first come, first served.
func CreateOrg(cur realm, slug, name string) {
	if !cur.IsCurrent() {
		panic(ErrNotCurrent)
	}
	caller := cur.Previous().Address()

	if err := el.ValidateSlug(slug); err != nil {
		panic(err.Error())
	}
	if err := el.ValidateText(name, el.MaxNameLen); err != nil {
		panic("name: " + err.Error())
	}
	if orgs.Has(slug) {
		panic(ErrOrgExists)
	}
	orgs.Set(slug, &org{
		slug:      slug,
		name:      name,
		founder:   caller,
		createdAt: time.Now().Unix(),
	})
	chain.Emit("OrgCreated", "org", slug, "founder", caller.String())
}
