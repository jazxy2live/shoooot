# Shoooot wire protocol, v1

One Mac and one or more phones share a **pair key**: 32 random bytes the Mac generates and
shows as a QR code. Everything else is derived from it, so there are no accounts.

Items go straight to the Mac when both are on the same network. Otherwise the same conversation is
carried by iroh, see "From another network". Windows and Linux computers do everything a Mac does here.

## Pairing link

    https://jazxy2live.github.io/shoooot/app/#v=1&k=<pair key, base64url>&h=<hosts, comma-separated>&p=<port>&n=<Mac name>

A Mac that is offline shows its own address instead, `http://<host>:<port>/#…`. With a relay of your own
(`relay/`) it's the relay's, and `&r=<relay origin>` is added. Whichever it is answers with a page that offers the app and a button to pair, so any camera
will do. Browsers don't send what follows the `#`. The button, and the app, also understand the
same values as `shoooot://pair?v=1&k=…`.

Values are percent-encoded. `h` lists the Mac's IPv4 addresses, then its `.local` name, which
keeps working if the router hands out a new address.

The page also writes those values into the app as it's downloaded, as an entry with id
`0x73686f74` in the APK Signing Block, so the installed app pairs itself. That happens in the
phone's browser (`docs/app/personalize.js`), so the key still never crosses the network.

## Derived values

HKDF-SHA256, empty salt, 32-byte input key:

| Value     | `info`               | Length | Seen by the relay     |
|-----------|----------------------|--------|-----------------------|
| channel   | `shoooot/v1/channel` | 16     | yes, as lowercase hex |
| token     | `shoooot/v1/token`   | 32     | yes, as base64url (stored only as a SHA-256 hash) |
| seal key  | `shoooot/v1/seal`    | 32     | never                 |
| far secret | `shoooot/v1/far`    | 32     | never                 |
| far pass  | `shoooot/v1/far-pass` | 32    | never                 |

## Sealing

AES-256-GCM. A sealed box is `nonce(12) || ciphertext || tag(16)`. The additional data is
`shoooot/v1/<purpose>/<context>`, so a box can't be replayed as something else:

| Purpose  | Context | Plaintext |
|----------|---------|-----------|
| `meta`   | item id | JSON, below |
| `thumb`  | item id | JPEG preview |
| `blob`   | item id | the file itself |
| `device` | channel | JSON `{"name":"Pixel 9"}` |
| `offer`  | `direct` | LAN handshake, below |
| `reply`  | item id, `hello` or a nonce | LAN handshake, below |
| `push`   | nonce   | JSON, see "From the Mac to the phone" |

Item ids are 32 lowercase hex characters chosen by the phone. Sealed boxes inside JSON are
standard base64. `meta` is:

    {"kind":"image|file|text|link","name":"…","mime":"…","size":123,"text":"…","from":"Pixel 9","sentAt":1760000000000}

`text` is present for `text` and `link`, which have no blob.

## Relay HTTP API

All paths start with `/v1/channels/<channel>` and need `Authorization: Bearer <token>`.

| Request | Who | Effect |
|---|---|---|
| `PUT /` | Mac | Create the channel (idempotent) |
| `DELETE /` | Mac | Delete the channel and everything in it |
| `GET /socket` | Mac | WebSocket upgrade |
| `POST /devices` `{device}` | phone | Tell the Mac a phone paired |
| `GET /items` | Mac | Every live item |
| `PUT /items/<id>` | phone | Send an item: `length(4, big-endian)`, the offer, then the sealed blob |
| `GET /items/<id>/blob` | Mac | Download the sealed blob |
| `DELETE /items/<id>` | Mac | Remove one item |

The offer is `{"meta","thumb","size"}`. `size` is the sealed blob's byte count, `0` for text and links. `thumb`
is a small preview of an image. Sending the same id twice is safe.

The relay tells the Mac about an item as soon as it has read the offer, while the blob is still
coming in. The Mac prints the preview and starts downloading right then; the relay passes bytes
along as they arrive, so the upload and the download overlap. An item is `uploading` until its
last byte lands, then `ready`.

Socket messages to the Mac: `{"type":"item","item":{…}}`, `{"type":"removed","ids":[…]}`,
`{"type":"device","device":"<sealed>"}`. The text frame `ping` is answered with `pong`.

## LAN transfer

The Mac listens on TCP port 47240, or any free port if that's taken. The phone learns the
address from the pairing code. Frames are `length(4, big-endian) || sealed box`.
When the Mac is a guest on the phone's own hotspot its address is different each time, so the phone
asks every address there for that port.

1. phone → Mac: magic `SHT1`, then an `offer` frame: `{"id","meta","size"}`, with an optional `thumb`
2. Mac → phone: a `reply` frame `{"status":"go" | "have" | "no"}`
3. on `go`, phone → Mac: exactly `size` bytes of sealed blob
4. Mac → phone: a `reply` frame `{"status":"ok" | "no"}`

To introduce itself when pairing, a phone sends `{"device":"Pixel 9"}` as the offer instead, and
gets `{"status":"ok"}` back, sealed for the context `hello`.

Only a holder of the pair key can produce a valid reply, so the phone never counts a
delivery to the wrong machine. Anything unexpected means: not
delivered, try again later.

## From another network

`far/` carries LAN transfer over [iroh](https://docs.iroh.computer) when there's no shared network. The
far secret is the Mac's iroh secret key, so the phone can work out its public key and look it up. Only
the public relay the Mac is on gets published under that key, never its address. The two connect
directly if their networks allow it, and through that relay otherwise.

The protocol name is `shoooot/1`. Each conversation is one bidirectional stream, and starts with the
far pass. The Mac closes the connection if that's wrong. What follows is exactly what would go over
TCP on a shared network, sealed in the same way, so iroh and its relays only see ciphertext.

## From the Mac to the phone

The phone calls the Mac and stays on the line, since the Mac can't reach a phone that isn't
listening. After `SHT1` it sends `{"listen":"Pixel 9","nonce":"<32 hex characters>"}` as the offer and
gets `{"status":"ok"}` sealed for the nonce. From then on the Mac talks and the phone answers:

- `push` frame `{"id","meta":{…},"size"}`, then `size` bytes of sealed blob. The phone answers
  `{"status":"ok" | "no"}`, sealed for the item id, once it has stored the item.
- `push` frame `{"ping":true}` at least every 45 seconds. The phone answers for the nonce.

A new call replaces the previous one. What can't be delivered waits on the Mac for up to 24 hours.

## Limits

10 MiB per item before sealing, 256 KiB of inline text (longer text is sent as a `.txt`
file), 24 hours of life from the moment the relay first hears of an item.
