# AList v3 Wire Contract Used by AListTV

Only the fields and routes below are in scope. JSON request keys are snake_case. Requests and responses use UTF-8 JSON.

## Common envelope

```text
{
  "code": Int,
  "message": String,
  "data": Payload | null
}
```

A successful application response has `code == 200`. Relevant error codes are 401 (unauthorized), 402 (OTP required/invalid), 403 (forbidden), and 429 (rate limited). The client examines both HTTP status and envelope code.

Authenticated requests send:

```text
Authorization: <raw token>
Client-Id: <stable UUID>
Accept: application/json
```

`Authorization` is not a Bearer value.

## POST `/api/auth/login`

Headers: `Client-Id`, `Accept: application/json`, `Content-Type: application/json`.

Request:

```text
{
  "username": String,
  "password": String,
  "otp_code": String?   // omitted when absent
}
```

Success data:

```text
{
  "token": String,
  "device_key": String?
}
```

`server/handles/auth.go::LoginReq` defines `otp_code`. `loginHash` returns code 402 for a failed/missing OTP and produces `token` plus `device_key` after ensuring the device session using `Client-Id`.

## GET `/api/me`

No request body. Requires authenticated headers.

The client consumes this subset of success data; additional server fields are ignored:

```text
{
  "id": UInt64,
  "username": String
}
```

## POST `/api/fs/list`

Requires authenticated headers and `Content-Type: application/json`.

Request:

```text
{
  "path": String,
  "page": Int,
  "per_page": Int,
  "refresh": Bool
}
```

Success data consumed by the client:

```text
{
  "content": [AListObject],
  "has_more": Bool?,
  "page": Int?,
  "per_page": Int?
}
```

`has_more`, `page`, and `per_page` are optional for compatibility with older v3 servers. The requested page size is 200; `server/handles/fsread.go` allows at most 500.

## POST `/api/fs/get`

Requires authenticated headers and `Content-Type: application/json`.

Request:

```text
{
  "path": String
}
```

Success data consumed by the client:

```text
{
  "raw_url": String,
  "virtual_path": String?,
  "name": String,
  "size": Int64,
  "is_dir": Bool,
  "modified": String?,
  "created": String?,
  "type": Int?,
  "thumb": String?
}
```

## `AListObject`

The list content representation consumed by the client is:

```text
{
  "virtual_path": String?,
  "name": String,
  "size": Int64,
  "is_dir": Bool,
  "modified": String?,
  "created": String?,
  "type": Int?,
  "thumb": String?
}
```

The app derives a missing `virtual_path` from the requested parent path and `name`; malformed names are rejected. Dates remain raw strings so server precision changes do not invalidate the envelope.

## Shared TMDB metadata (`tvos-server` fork only)

A store the app keeps its TMDB results in, so every device on the server shares them. The server treats payloads as opaque JSON. Stock AList has no such routes and answers with its web page, so the app keeps the metadata on the device.

All three routes are `POST`, need authenticated headers and refuse guests. `kind` names the record type and version (`match.v2`, `movie.v1`, `show.v1`, `season.v1`, `genres.v1`), and `language` is the TMDB language. A `Revision` is an `Int64`; clients only compare it for equality.

`/api/media_metadata/get` returns the entries that differ from what the client has. `known` maps each key to the client's revision, or 0. Keys the server doesn't have come back in `missing`; it never lists keys nobody asked for.

```text
{ "kind": String, "language": String, "known": { key: Revision } }
-> { "entries": { key: { "revision": Revision, "payload": JSON } }, "missing": [key] }
```

`/api/media_metadata/save` stores entries. `base` is the revision a change replaces, or 0. An entry that changed since is left alone and returned in `conflicts`, unless `force` is true.

```text
{ "kind": String, "language": String, "force": Bool, "entries": { key: { "base": Revision, "payload": JSON } } }
-> { "revision": Revision, "conflicts": { key: { "revision": Revision, "payload": JSON } } }
```

`/api/media_metadata/clear` removes every entry in every language. It needs an administrator; others get code 403.

```text
{} -> { "removed": Int64 }
```

Limits: 8 MB per request, 1000 entries, 512 KB per payload, 512 bytes per key.

## Repository evidence

- `server/router.go` registers `POST /api/auth/login`, authenticated `GET /api/me`, and authenticated `/api/fs/list` and `/api/fs/get`.
- `server/handles/auth.go::LoginReq` uses `otp_code`; `loginHash` reads `Client-Id` and returns `token` and `device_key`.
- `server/middlewares/auth.go::Auth` reads the raw `Authorization` value; `HandleSession` reads the same `Client-Id` for stable device sessions.
- `server/handles/fsread.go::FsList` normalizes pagination with a 500-item maximum and emits `content`, `page`, `per_page`, and `has_more`.
- `server/handles/fsread.go::FsGet` emits `raw_url`, including local `/p` proxy URLs or storage-provided direct URLs.
- `server/handles/media_metadata.go` (`tvos-server` fork) implements `/api/media_metadata/get`, `/save` and `/clear`; `server/router.go` adds `AuthNotGuest` to all three and `AuthAdmin` to `/clear`.
