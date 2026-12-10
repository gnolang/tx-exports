# affinity example: event matchmaker

A realm that imports the canonical graph and writes in its own scopes, one per event:
`event:<id>:`. It runs a child graph over the `event:` prefix attached to generation 1,
so it owns every event scope and reads the global graph live, with a one-week
half-life.

- `Create(id, title)`, `Attend(id)`: at most 32 events of 48 attendees, one live event per
  organizer, who may `Remove(id, addr)` an attendee and `Close(id)` to free the slot.
- `Reparent()`: anybody, once generation 1 is paused and its heir registered.
- `Met(id, to, weight)`: rate someone you met, in that event's scope, both attending.
- `Intros(id, addr)`: up to 5 attendees worth meeting, from addr's 16 strongest global
  ties two mutual hops out, restricted to the attendee list, minus whoever addr already
  rated at this event and whoever keeps addr away (globally or at the event). Intros read
  the global weights as declared; the event scopes' clusters and suggestions decay.

Render: the event list, `:<id>` (attendees and the pairs made there), `:<id>/<address>`
(that attendee's intros). Private: nothing imports it, so a fix redeploys it in place.
Map of the chain: [`../../README.md`](../../README.md).
