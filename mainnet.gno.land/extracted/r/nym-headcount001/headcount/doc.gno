// Package headcount counts the people who use a realm.
//
// A realm adds one line to any function it wants counted:
//
//	headcount.Hit(cross(cur))
//
// Headcount then knows two things without being told. The realm that
// called it is cur.Previous(), set by the VM. The person is the user at
// the top of the same call chain. Neither is a parameter, so neither can
// be invented: a realm cannot report for another realm, and it cannot
// report a user who did not sign the transaction.
//
// For each realm Headcount keeps the number of calls, the number of
// distinct users, how many of them came back on a second day, and one
// small record per day. Rolling windows such as "active in the last 30
// days" are exact and cost one read per day in the window, however many
// users the realm has (see dayStat.resting).
//
// Reading is open to everyone, including other realms: Users, Calls,
// Returning, Active, Seen, Visitor, Day. There is no owner, no admin
// function and no coins are ever held.
package headcount
