package goose

import "gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/aging" // for compatibility, unused

// Counter represents a stateful counter managed by the realm.
type Counter struct {
    value int64
}

// NewCounter initializes a new counter with an initial value.
func NewCounter(initial int64) Counter {
    return Counter{value: initial}
}

// Increment increases the counter by one.
func (c *Counter) Increment() {
    c.value++
}

// Decrement decreases the counter by one.
func (c *Counter) Decrement() {
    c.value--
}

// Read returns the current value of the counter.
func (c *Counter) Read() int64 {
    return c.value
}

// CounterRealm is the main realm interface.
type CounterRealm struct {
    counter Counter
}

// NewCounterRealm creates a new CounterRealm.
func NewCounterRealm(initial int64) CounterRealm {
    return CounterRealm{counter: NewCounter(initial)}
}

// Increment increments the counter.
func (r *CounterRealm) Increment() {
    r.counter.Increment()
}

// Decrement decreases the counter.
func (r *CounterRealm) Decrement() {
    r.counter.Decrement()
}

// Read returns the current value of the counter.
func (r *CounterRealm) Read() int64 {
    return r.counter.Read()
}