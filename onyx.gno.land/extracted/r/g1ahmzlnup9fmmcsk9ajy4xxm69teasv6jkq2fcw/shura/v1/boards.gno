package shura

import (
	"gno.land/p/gnoland/boards/exts/permissions/v0"
	"gno.land/p/gnoland/boards/v0"
)

// boards2 adapter.
//
// boards2 lets a board use any boards.Permissions. BoardPolicy returns one
// that behaves like a normal board policy, except that flagging a thread or a
// reply does not hide anything at once: it opens a Shura case and holds the
// board's own hide action until the room decides "hide".
//
// Install it from a `gnokey maketx run` script (a transaction cannot carry an
// interface value, so it cannot be a plain call):
//
//	p := shura.BoardPolicy(cross(cur), "tavern", boardOwner)
//	boards2.SetPermissions(cross(cur), boardID, p)

// Role and permission values from r/gnoland/boards2/v0. They are copied, not
// imported, so any app built on p/gnoland/boards can use this policy.
const (
	roleOwner     boards.Role = "owner"
	roleModerator boards.Role = "moderator"

	permReplyCreate  boards.Permission = 12
	permReplyFlag    boards.Permission = 14
	permThreadCreate boards.Permission = 16
	permThreadFlag   boards.Permission = 19
)

// BoardApp is the app path recorded on cases opened from boards2 flags.
const BoardApp = "gno.land/r/gnoland/boards2/v0"

type boardPolicy struct {
	room  string
	inner *permissions.Permissions
}

// BoardPolicy creates a boards.Permissions for a board, moderated by a room.
// Only the room owner can create one. boardOwner keeps full control of the
// board's settings; flags go through the room.
func BoardPolicy(cur realm, room string, boardOwner address) boards.Permissions {
	r := mustRoom(room)
	assertOwner(r, cur.Previous().Address())
	inner := permissions.New(permissions.UseSingleUserRole(), permissions.WithSuperRole(roleOwner))
	inner.AddRole(roleModerator, permThreadCreate, permReplyCreate, permThreadFlag, permReplyFlag)
	inner.SetUserRoles(boardOwner, roleOwner)
	r.note(r.Owner, "Created a boards2 policy for board owner "+boardOwner.String())
	return &boardPolicy{room: room, inner: inner}
}

func (p *boardPolicy) HasRole(a address, role boards.Role) bool { return p.inner.HasRole(a, role) }

func (p *boardPolicy) HasPermission(a address, perm boards.Permission) bool {
	if perm == permThreadFlag || perm == permReplyFlag || perm == permThreadCreate || perm == permReplyCreate {
		return p.canFlag(a)
	}
	return p.inner.HasPermission(a, perm)
}

func (p *boardPolicy) SetUserRoles(a address, roles ...boards.Role) { p.inner.SetUserRoles(a, roles...) }
func (p *boardPolicy) RemoveUser(a address) bool                    { return p.inner.RemoveUser(a) }
func (p *boardPolicy) HasUser(a address) bool                       { return p.inner.HasUser(a) }
func (p *boardPolicy) UsersCount() int                              { return p.inner.UsersCount() }
func (p *boardPolicy) IterateUsers(start, n int, fn boards.UsersIterFn) bool {
	return p.inner.IterateUsers(start, n, fn)
}

// WithPermission is where boards2 asks before acting. Flags become cases.
func (p *boardPolicy) WithPermission(a address, perm boards.Permission, args boards.Args, cb func()) {
	if (perm == permThreadCreate || perm == permReplyCreate) && !p.inner.HasUser(a) && p.canFlag(a) {
		cb() // room members can post on the board
		return
	}
	if perm != permThreadFlag && perm != permReplyFlag {
		p.inner.WithPermission(a, perm, args, cb)
		return
	}
	if !p.canFlag(a) {
		panic("only board users and members of the room can flag")
	}
	// Thread flag args: caller, boardID, threadID, reason.
	// Reply flag args:  caller, boardID, threadID, replyID, reason.
	boardID := args[1].(boards.ID)
	threadID := args[2].(boards.ID)
	item := boardID.String() + "/" + threadID.String()
	reason := ""
	if perm == permReplyFlag {
		item += "/" + args[3].(boards.ID).String()
		reason = args[4].(string)
	} else {
		reason = args[3].(string)
	}
	r := mustRoom(p.room)
	r.open(BoardApp, item, "", "", "", a, 0, reason, cb)
}

func (p *boardPolicy) canFlag(a address) bool {
	if p.inner.HasUser(a) {
		return true
	}
	v := rooms.Get(p.room)
	return v != nil && v.(*Room).isMember(a)
}
