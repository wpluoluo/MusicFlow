# MusicFlow Engine

Local HTTP service that searches several music platforms, resolves playable
streams, and owns the user's library. The Flutter app never talks to a platform
directly; it only talks to this process on `127.0.0.1:7788`.

## Why a separate process

Search and stream resolution need a mature set of per-platform clients, and those
exist in Go. Keeping them behind HTTP means the UI can be rebuilt or replaced
without touching any of that, and the same binary serves desktop and Android.

## Layout

| File | Responsibility |
| --- | --- |
| `engine.go` | Route table, server setup, diagnostics, streaming search merge |
| `wide_search.go` | Per-platform wide search for songs, artists and albums |
| `rank.go` | Query relevance scoring and deterministic result ordering |
| `netx.go` | HTTP transport, DNS resolver, embedded CA bundle |
| `library.go` | Playlists, likes, history, taste profile |
| `portable.go` | Export/import bundle format |
| `backup.go` | Backup files on disk |
| `resolve.go` | Turns a song into a playable URL across sources |
| `discover.go` | Recommendations, charts, hot lists |
| `roam.go` | Taste-driven queues |
| `lyrics.go`, `cover.go` | Cross-source lyric/artwork backfill with bounded caches |
| `download.go` | Async downloads |
| `eq_controller` (app side) | Equaliser, applied through the player |

## Configuration

All optional; sensible defaults apply.

| Variable | Meaning |
| --- | --- |
| `MUSICFLOW_PORT` | Listen port, default 7788. The launcher picks it: an engine left by an earlier build is stopped, and a port owned by anything else is left alone and a free one is used instead. |
| `MUSICFLOW_LIBRARY` | Path to `library.json` |
| `MUSICFLOW_DOWNLOAD_DIR` | Where downloads land |
| `MUSICFLOW_BACKUP_DIR` | Where backups land |
| `MUSICFLOW_DNS` | Comma-separated resolvers, e.g. `223.5.5.5,119.29.29.29` |

`MUSICFLOW_DNS` matters on Android: the OS gives a bundled binary no
`resolv.conf`, so without it every lookup fails while loopback still works.

## Endpoints

`/health`, `/diag`, `/search`, `/search/stream`, `/discover`, `/toplists`,
`/hot`, `/keywords`, `/resolve`, `/roam`, `/taste`, `/library`,
`/library/export|import|backups|save-backup|read-backup`, `/playlist/*`,
`/playlists/search`, `/albums/search`, `/artists/search`, `/artist/songs`,
`/like`, `/history`, `/download`, `/local`, `/cover`, `/cache/clear`,
`/settings`.

`/playlist/songs` takes `kind=chart` for charts and `kind=album` for albums:
charts, playlists and albums are three different endpoints on every platform.

`/search` takes `q` and an optional 1-based `page` (default 1, up to 12). Each
page is one request per platform, so the client can keep the first page instant
and fetch deeper pages only when the user scrolls. The response carries `page`
and `hasMore`; `hasMore` is true while any platform filled its page, which is
how a short page is told apart from a platform that ran out of matches.

`/search/stream` is the same search as NDJSON: one merged snapshot per line as
each platform answers, flushed immediately, ending with `final: true`. Rows are
ranked by how well they answer the query (title exact > prefix > contains >
artist > album, with an artist-search override so searching a singer lists that
singer's songs first), tie-broken by the platform's own result index, platform
priority, name and id. A late source's match is therefore inserted at its ranked
position and the order never depends on which source answered first.

`/diag` exists so a failure explains itself: it reports DNS, an outbound HTTPS
probe and the data paths in one call.

`/health` reports `app`, `pid` and `exe` alongside `ok` and `sources`. The
launcher uses them to tell this engine apart from an unrelated program that
happens to own the port, and from an engine left by an earlier build — adopting
one of those is what made a new UI call routes its engine did not have.

## Build

```
go build -trimpath -ldflags "-s -w" -o musicflow-engine ./cmd/server
```

Android ships the same code as a native library so the OS will execute it:

```
GOOS=linux GOARCH=arm64 CGO_ENABLED=0 go build -o libmusicflow_engine.so ./cmd/server
```

## Test

```
go test ./...
```
