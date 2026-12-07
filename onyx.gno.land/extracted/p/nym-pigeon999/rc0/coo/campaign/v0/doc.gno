// Package campaign is the domain model of Coo gift campaigns:
// the Campaign and Link entities, their rules and state transitions, service fees,
// and the AddLinks entry format.
//
// Nothing here touches storage or moves funds.
// A realm loads entities from gno.land/p/nym-pigeon999/rc0/coo/v0, validates a call with the Check* methods,
// applies the transition (Apply*/Record* methods), persists it and then pays.
// Methods return *fault.Error values for bad input; broken invariants panic through fault.Invariant.
package campaign
