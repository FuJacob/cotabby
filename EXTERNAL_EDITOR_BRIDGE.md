# External Editor Bridge

Cotabby can serve completions to editors it cannot see through Accessibility. The editor reports
the text around its caret; Cotabby runs the same generation pipeline it uses for native fields and
sends back a continuation.

This document is the contract for **any** editor client. Neovim and OpenCode are the two clients in
this workspace, but nothing here is specific to them.

## Goals

- **General.** A client only needs to read its own buffer and caret and to be able to insert text.
  It does not need Accessibility, a model, or any Cotabby internals.
- **Complete for normal editing.** Context, generation options, streaming, acceptance (pushed and
  pulled), cancellation, liveness, and engine status.
- **Boring on the wire.** Newline-delimited JSON, one object per line, a `type` discriminator.
  Unknown fields are ignored so either side can extend without a protocol break.

## Transport

| Item | Value |
| --- | --- |
| Socket | `~/Library/Application Support/Cotabby/bridge.sock` |
| Kind | Unix domain stream socket |
| Socket mode | `0600` (directory `0700`) |
| Framing | one JSON object per line (`\n`) |
| Encoding | UTF-8 |
| Auth | the socket file's mode; there is no token |

Cotabby writes a discovery file next to it, `bridge.json`, mode `0600`:

```json
{ "socket": "/Users/me/Library/Application Support/Cotabby/bridge.sock", "protocol": 2 }
```

Clients normally read `bridge.json` and fall back to the default path. Because the socket is a
single-user local file, there is no port, no token, and no LAN reach.

A socket inode left behind by a crash is replaced on the next launch. A socket that something is
still accepting connections on belongs to another running Cotabby instance (production next to a
Dev build, which share this path) and is left alone: that instance serves the same protocol.

### Versioning

`protocol` is a major version. The current version is **2**. A server rejects a different major
version with `error { code: "unsupported_protocol" }` and closes the connection. Additive fields
do not bump the version.

## Lifecycle

1. Connect to the socket.
2. Send `hello` with a client identity and optional capabilities.
3. Read `hello_ok` (server info, capabilities, current status).
4. Send `context` whenever the caret/text changes. Cotabby answers with `partial*` (if streaming)
   and/or `suggestion`, or `hide`.
5. Apply an `accept` chunk when it arrives (Cotabby's global accept key or a client
   `accept_request`).
6. `dismiss` / `cancel` when the editor loses the prompt or supersedes work.

## Client → Cotabby

### `hello`

```json
{
  "type": "hello",
  "protocol": 2,
  "client": { "name": "nvim", "version": "0.1.0" },
  "capabilities": { "streaming": false, "extraContext": false }
}
```

`client.hostBundleIdentifier` is optional. When present, Cotabby uses it to decide which client the
global accept key belongs to; otherwise it falls back to the Accessibility focus snapshot.

`capabilities.streaming` asks for cumulative `partial` messages. `capabilities.extraContext`
declares that the client will send `extraContext`. Both default to false.

### `context`

The only message that starts generation.

```json
{
  "type": "context",
  "sequence": 142,
  "filetype": "lua",
  "language": "en",
  "path": "/Users/me/project/init.lua",
  "line": 12,
  "column": 27,
  "prefix": "local greeting = ",
  "suffix": "",
  "surface": "OpenCode",
  "extraContext": "User: fix the parser\nAssistant: which suite?",
  "applicationName": "Alacritty",
  "bundleIdentifier": "org.alacritty",
  "windowTitle": "init.lua",
  "options": { "multiLine": false, "maxWords": 20 }
}
```

| Field | Required | Meaning |
| --- | --- | --- |
| `sequence` | yes | Client-owned monotonic counter. Stale replies are dropped. |
| `prefix` | yes | Exact text before the caret (bounded by the client; the server windows again). |
| `suffix` | no | Text after the caret, for mid-line context. |
| `filetype`, `language`, `path` | no | Surface metadata. |
| `line`, `column` | no | Informational caret position. |
| `surface` | no | Human-readable surface name; used as a window-title fallback. |
| `extraContext` | no | Bounded transcript/outline/reference text. **On-device engines only.** |
| `applicationName`, `bundleIdentifier`, `windowTitle` | no | Host identity when the client knows it. |
| `options.multiLine` | no | Override the user's multi-line setting for this request. |
| `options.maxWords` | no | Override the word ceiling (1–50, clamped) for this request. |

An empty `prefix` produces `hide { reason: "emptyPrefix" }` rather than a model call. Per-request
options are bounded by the normal request factory.

### `accept_request`

Some editors have their own keybinding. This asks Cotabby for the next chunk:

```json
{ "type": "accept_request", "sequence": 142, "mode": "word" }
```

`mode` is `"word"` (one word/phrase) or `"full"` (the whole remaining tail); an unknown `mode`
falls back to `"word"`. If no live suggestion matches, the answer is `error { code:
"no_suggestion" }`. While Cotabby is paused or turned off — or the client's host app is in Disabled
Apps — the answer is `error { code: "disabled" }`.

### `cancel` / `dismiss`

```json
{ "type": "cancel", "sequence": 142 }
{ "type": "dismiss" }
```

Both stop generation for the client and drop the buffered tail. `cancel` may carry the sequence it
is cancelling; a `cancel` naming a sequence that a newer `context` already superseded is ignored,
because the newer generation now owns the session. `dismiss` is unconditional. The server does not
echo a `hide` for a client-initiated dismiss.

### `ping` / `status_request`

```json
{ "type": "ping", "nonce": 7 }
{ "type": "status_request" }
```

`ping` is answered with `pong { nonce }`; `status_request` with `status`. Both are handled by the
transport and never reach the suggestion pipeline.

## Cotabby → client

### `hello_ok`

```json
{
  "type": "hello_ok",
  "protocol": 2,
  "server": { "name": "cotabby", "version": "1.0" },
  "capabilities": {
    "streaming": true,
    "acceptModes": ["word", "full"],
    "extraContext": "on-device-only",
    "generationOptions": true,
    "maxPrefixCharacters": 14000,
    "multiClient": true
  },
  "status": { "enabled": true, "engine": "llamaOpenSource", "model": "gemma-4-E2B…" }
}
```

### `suggestion`

```json
{
  "type": "suggestion",
  "sequence": 142,
  "requestID": "req_ab12",
  "text": "\"hello \" .. name",
  "kind": "continuation",
  "replaceLength": 0
}
```

`text` continues the context's `prefix`. `kind` is `"continuation"` (insert at the caret) or
`"correction"` (replace `replaceLength` UTF-16 units before the caret). This version emits
continuations; the correction fields are reserved.

### `partial` (streaming clients only)

```json
{ "type": "partial", "sequence": 142, "text": "\"hello \" .." }
```

Cumulative, best-effort. The final `suggestion` is authoritative and may shorten or replace a
partial.

### `accept`

```json
{
  "type": "accept",
  "sequence": 142,
  "text": "\"hello \"",
  "mode": "word",
  "remaining": " .. name"
}
```

`text` is the exact chunk to insert at the caret. `remaining` is what would still be offered for
the next accept. After a word accept the server also sends a fresh `suggestion` carrying
`remaining`, so clients that render from `suggestion` stay in sync.

### `hide`

```json
{ "type": "hide", "sequence": 142, "reason": "notEligible" }
```

Reasons include `notEligible`, `disabled`, `disabledApp`, `engineError`, `emptyPrefix`,
`emptySuggestion`, `focusChanged`, plus any suppression reason the engine reports for that
generation. A `hide` whose `sequence` is present names the context it retires; a client should ignore
one for a sequence it has already superseded.

### `status`

```json
{ "type": "status", "status": { "enabled": true, "engine": "openAICompatible", "model": "qwen", "reason": null } }
```

`enabled` is the global switch; `reason` is set (`"paused"`, `"disabled"`) when suggestions are
paused or off.

### `pong` / `error`

```json
{ "type": "pong", "nonce": 7 }
{ "type": "error", "code": "no_suggestion", "message": "No active suggestion", "sequence": 142 }
```

Error codes: `malformed_message`, `hello_required`, `unsupported_protocol`, `no_suggestion`,
`disabled`.
`malformed_message`, `hello_required`, and `unsupported_protocol` also close the connection, after
the error frame has been flushed.

## Semantics

### Sessions, sequence, and staleness

Each connection is a **session** with its own context, in-flight generation, and buffered tail.
Several editor windows can be connected at once; a suggestion or `accept` is routed to the
connection that produced it. `sequence` is the client's monotonic counter: a result whose sequence
no longer matches is dropped, and a new `context` cancels the older work.

Generation is debounced with the user's Cotabby debounce setting. A client does not need to
debounce; sending one `context` per keystroke is fine.

### Acceptance and the global key

Cotabby normally owns acceptance: while a suggestion is live for a client, its global accept tap
consumes the configured key and sends `accept`. The client does not register a keybinding. The
transport gates this on the focused application matching the host identity the context came from
(`context.bundleIdentifier`, else `hello.client.hostBundleIdentifier`, else the application that was
focused when the context arrived), so a stale suggestion cannot steal a key in another app. This is
deliberately not the native pipeline's terminal blocklist: an editor embedded in a terminal Cotabby
does not enumerate (or in Ghostty) still accepts, while a client whose offer belongs to another app
never consumes this app's key. A client that cannot establish a host identity should use
`accept_request`, which is not gated on focus.

Pausing or turning Cotabby off cancels in-flight work and hides live offers; a `context` sent while
disabled is answered with `hide { reason: "disabled" }` instead of a suggestion. Apps on the Disabled
Apps list behave the same way per app (`hide { reason: "disabledApp" }`), and neither the global key
nor `accept_request` accepts an offer for one.

Clients that want their own gesture can send `accept_request` instead; both paths share the same
buffered tail and rules.

### Streaming

If (and only if) `hello.capabilities.streaming` is true, Cotabby forwards cumulative
`partial` messages. The final `suggestion` is always authoritative; clients must be able to drop or
replace a partial.

### Generation options

`context.options.multiLine` and `context.options.maxWords` override the user's settings for that
request only. They are clamped by the same policy the native path uses. Sampling parameters
(temperature, top-k, …) remain Cotabby's settings.

### Extra context privacy

`extraContext` is reference material the model conditions on; it is never treated as text to
continue. It is **dense memory**: Cotabby drops it when the selected engine is a remote
OpenAI-compatible endpoint. `hello_ok.capabilities.extraContext` states this explicitly.

## Security

- The socket lives in `~/Library/Application Support/Cotabby` (`0700`) and is mode `0600`. Any
  process running as the user can connect; nothing else can.
- No TCP listener, so the bridge is not reachable from the network.
- Framing caps an unframed buffer at 4 MiB and drops the client.
- Context bounds (`prefix`, `suffix`, `extraContext`) are re-checked server-side; a client cannot
  flood the prompt.

## Reference client loop (pseudo-code)

```text
connect(socket)
send hello {protocol:2, client, capabilities}
on hello_ok: record capabilities/status
on caret/text change:
    sequence += 1
    send context {sequence, prefix, suffix, ...}
on suggestion: render text at the caret
on accept: insert text at the caret; remaining is informational
on hide: clear
on status: update the indicator
on disconnect: reconnect with backoff, re-read bridge.json
```
