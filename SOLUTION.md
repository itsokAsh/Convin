# SOLUTION

## What was broken

**1. Data race in `stats.Cache.Record`**
`Record()` reads and writes a shared map without holding the mutex. `Get()` correctly uses `RLock`, but the write path was unprotected. Under concurrent requests this causes lost increments and potential fatal map panics — directly explaining the drifting call counts.

**2. TOCTOU race on event deduplication**
`Ingest()` calls `EventExists()` then `InsertEvent()` as two separate operations. Two concurrent deliveries of the same `event_id` both see "not exists" and both insert. The `events` table had no `UNIQUE` constraint on `event_id`, so the database offered no safety net either. This caused duplicate records and inflated stats.

**3. Cancelled context in recording goroutine**
The background goroutine for recording processing inherited the HTTP request context. Once the handler returns 200, that context is cancelled and `MarkRecordingProcessed` fails silently — the error was swallowed by `// TODO: handle`. This is why recordings were never marked processed and nothing appeared in the logs.

**4. No graceful shutdown for background work**
Recording goroutines are fire-and-forget with no tracking. On SIGTERM, `main.go` only drains the HTTP server — background goroutines are killed mid-flight, losing any in-progress work.

## Deduplication strategy

I chose **Postgres-only deduplication** using a `UNIQUE` constraint on `events.event_id` with `INSERT ... ON CONFLICT DO NOTHING`. The insert's affected-row count tells us atomically whether the event was new or a duplicate — no separate check needed.

**Alternatives considered:**

- **Redis `SET NX`**: Fast, but not durable. If Redis accepts the key but the process crashes before the Postgres insert, the event is permanently lost. Adds a consistency gap between two data stores.
- **Redis + Postgres layered**: Redis as a fast-path cache, Postgres as the durable guarantee. Viable at scale, but adds complexity that isn't justified at current throughput. The Postgres `UNIQUE` constraint already handles the concurrent case atomically.

The Postgres approach is simpler, has zero consistency gaps, and performs well within the current load profile. One source of truth, one transaction boundary.

## Scaling to 10,000 webhooks/second

- **Message queue (Kafka/SQS)** in front of the service to absorb bursts and decouple ingestion from processing.
- **Batch inserts** — accumulate events in a short window and insert in batches of 100–500 using `COPY` or multi-row `INSERT`.
- **Connection pooling** — tune `pgbouncer` in front of Postgres; the current pool of 20 connections would saturate quickly.
- **Partition the `events` table** by time range for write throughput and efficient cleanup.
- **Move recording processing** to a dedicated worker pool consuming from a Redis or Kafka queue, rather than spawning unbounded goroutines per request.
- **Redis `SET NX`** becomes worthwhile at this scale as a fast-path dedup layer to avoid hitting Postgres for known duplicates, with the `UNIQUE` constraint as the durable fallback.
