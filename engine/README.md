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
| `engine.go` | Route table, server setup, diagnostics |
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
| `MUSICFLOW_PORT` | Listen port, default 7788 |
| `MUSICFLOW_LIBRARY` | Path to `library.json` |
| `MUSICFLOW_DOWNLOAD_DIR` | Where downloads land |
| `MUSICFLOW_BACKUP_DIR` | Where backups land |
| `MUSICFLOW_DNS` | Comma-separated resolvers, e.g. `223.5.5.5,119.29.29.29` |

`MUSICFLOW_DNS` matters on Android: the OS gives a bundled binary no
`resolv.conf`, so without it every lookup fails while loopback still works.

## Endpoints

`/health`, `/diag`, `/search`, `/discover`, `/toplists`, `/hot`,
`/keywords`, `/resolve`, `/roam`, `/taste`, `/library`,
`/library/export|import|backups|save-backup|read-backup`, `/playlist/*`,
`/like`, `/history`, `/download`, `/local`, `/cover`, `/cache/clear`,
`/settings`.

`/diag` exists so a failure explains itself: it reports DNS, an outbound HTTPS
probe and the data paths in one call.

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
