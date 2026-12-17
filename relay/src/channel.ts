import { DurableObject } from "cloudflare:workers";

export const LIFETIME_MS = 24 * 60 * 60 * 1000;
/** 10 MiB plus the 12-byte nonce and 16-byte tag that sealing adds. */
export const MAX_BLOB = 10 * 1024 * 1024 + 28;
export const MAX_ITEMS = 500;
export const MAX_CHANNEL_BYTES = 1024 * 1024 * 1024;
const MAX_META = 600 * 1024;
const MAX_THUMB = 200 * 1024;
const MAX_JSON = MAX_META + MAX_THUMB + 4096;
const MAX_SEALED_NOTE = 4096;
/** Small enough to pass along promptly, large enough to keep rows few. SQLite's limit is 2 MB. */
const CHUNK = 256 * 1024;

type State = "uploading" | "ready";

type Row = {
  id: string;
  meta: string;
  thumb: string | null;
  size: number;
  state: State;
  created_at: number;
  expires_at: number;
};

export function error(status: number, code: string): Response {
  return Response.json({ error: code }, { status });
}

/** An upload in progress. Downloads of the same item wait on it for more bytes. */
class Upload {
  private wake!: () => void;
  private next!: Promise<void>;

  constructor() {
    this.reset();
  }

  private reset() {
    this.next = new Promise((resolve) => (this.wake = resolve));
  }

  /** Resolves when there is more to read, or no more to come. */
  more(): Promise<void> {
    return this.next;
  }

  advance() {
    const wake = this.wake;
    this.reset();
    wake();
  }
}

/**
 * One pairing: a Mac, its phones, and whatever is on the shelf right now.
 * Holds only ciphertext, and deletes each item 24 hours after hearing of it.
 *
 * Files live here in chunks rather than in object storage, so the Mac can download an item while
 * the phone is still uploading it.
 */
export class Channel extends DurableObject<Env> {
  private readonly sql: SqlStorage;
  private readonly uploads = new Map<string, Upload>();

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.createTables();
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  override async fetch(request: Request): Promise<Response> {
    const [, , , , ...path] = new URL(request.url).pathname.split("/");
    const token = request.headers.get("Authorization")?.match(/^Bearer ([\w-]{43})$/)?.[1];
    if (!token) return error(401, "unauthorized");
    const hash = await sha256(token);

    const route = `${request.method} ${path.map((p, i) => (path[0] === "items" && i === 1 ? ":id" : p)).join("/")}`;
    if (route === "PUT ") return this.create(hash);

    const owner = this.owner();
    if (!owner) return error(404, "no_channel");
    if (!sameHash(owner.token_hash, hash)) return error(401, "unauthorized");

    const id = path[1] ?? "";
    if (path[0] === "items" && path.length > 1 && !/^[0-9a-f]{32}$/.test(id)) return error(400, "bad_id");

    switch (route) {
      case "DELETE ":
        return this.destroy();
      case "GET socket":
        return this.openSocket(request);
      case "POST devices":
        return this.addDevice(request);
      case "GET items":
        return Response.json({ items: this.liveItems().map(present) });
      case "PUT items/:id":
        return this.receive(request, id);
      case "DELETE items/:id":
        return this.remove(id);
      case "GET items/:id/blob":
        return this.download(id);
      default:
        return error(404, "not_found");
    }
  }

  // Channel

  private createTables() {
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS channel (token_hash TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS items (
        id TEXT PRIMARY KEY,
        meta TEXT NOT NULL,
        thumb TEXT,
        size INTEGER NOT NULL,
        state TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS chunks (
        id TEXT NOT NULL,
        n INTEGER NOT NULL,
        bytes BLOB NOT NULL,
        PRIMARY KEY (id, n)
      ) WITHOUT ROWID;
      CREATE INDEX IF NOT EXISTS items_expiry ON items (expires_at);
    `);
  }

  private owner() {
    return this.sql.exec<{ token_hash: string }>("SELECT token_hash FROM channel").toArray()[0];
  }

  private create(hash: string): Response {
    const owner = this.owner();
    if (owner) return sameHash(owner.token_hash, hash) ? Response.json({ ok: true }) : error(401, "unauthorized");
    this.sql.exec("INSERT INTO channel (token_hash) VALUES (?)", hash);
    return Response.json({ ok: true }, { status: 201 });
  }

  private async destroy(): Promise<Response> {
    for (const id of this.uploads.keys()) this.stopUpload(id);
    for (const socket of this.ctx.getWebSockets()) socket.close(4001, "channel deleted");
    await this.ctx.storage.deleteAlarm();
    await this.ctx.storage.deleteAll();
    this.createTables();
    return Response.json({ ok: true });
  }

  // The Mac's live connection

  private openSocket(request: Request): Response {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return error(426, "expected_websocket");
    const { 0: client, 1: server } = new WebSocketPair();
    this.ctx.acceptWebSocket(server);
    return new Response(null, { status: 101, webSocket: client });
  }

  override webSocketMessage() {
    // The Mac only listens. Its pings are answered without waking this object.
  }

  override webSocketClose(socket: WebSocket, code: number) {
    // 1005 and 1006 are reserved: they describe a close, they can't be sent.
    socket.close(code === 1005 || code === 1006 ? 1000 : code);
  }

  private broadcast(message: object) {
    const text = JSON.stringify(message);
    for (const socket of this.ctx.getWebSockets()) {
      try {
        socket.send(text);
      } catch {
        // Already closing. The Mac lists items again when it reconnects.
      }
    }
  }

  private async addDevice(request: Request): Promise<Response> {
    const body = await readJson(request, MAX_SEALED_NOTE + 100);
    if (!body || !isNote(body.device)) return error(400, "bad_request");
    this.broadcast({ type: "device", device: body.device });
    return Response.json({ ok: true });
  }

  // Items

  private liveItems(): Row[] {
    return this.sql.exec<Row>("SELECT * FROM items WHERE expires_at > ? ORDER BY created_at", Date.now()).toArray();
  }

  private find(id: string): Row | undefined {
    return this.sql.exec<Row>("SELECT * FROM items WHERE id = ? AND expires_at > ?", id, Date.now()).toArray()[0];
  }

  /**
   * Takes an item in a single request: `length(4) || offer JSON || sealed blob`. The Mac hears
   * of it as soon as the offer is in, and can be reading the blob while it is still arriving.
   */
  private async receive(request: Request, id: string): Promise<Response> {
    const total = Number(request.headers.get("Content-Length") ?? Number.NaN);
    if (!(total > 4) || !request.body) return error(400, "bad_request");
    if (total > 4 + MAX_JSON + MAX_BLOB) return error(413, "too_large");

    const body = new BodyReader(request.body);
    const length = new DataView((await body.take(4)).buffer).getUint32(0);
    if (length === 0 || length > MAX_JSON || length > total - 4) return error(400, "bad_request");
    const offer = parseOffer(await body.take(length));
    if (!offer || offer.size !== total - 4 - length) return error(400, "bad_request");
    if (offer.size > MAX_BLOB) return error(413, "too_large");

    let row = this.find(id);
    if (row?.state === "ready") return Response.json({ state: "ready" });
    if (!row) {
      const used = this.sql
        .exec<{ count: number; bytes: number }>("SELECT COUNT(*) AS count, COALESCE(SUM(size), 0) AS bytes FROM items")
        .one();
      if (used.count >= MAX_ITEMS || used.bytes + offer.size > MAX_CHANNEL_BYTES) return error(507, "shelf_full");

      const now = Date.now();
      row = {
        id,
        ...offer,
        state: offer.size === 0 ? "ready" : "uploading",
        created_at: now,
        expires_at: now + LIFETIME_MS,
      };
      this.sql.exec(
        "INSERT OR REPLACE INTO items (id, meta, thumb, size, state, created_at, expires_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        row.id, row.meta, row.thumb, row.size, row.state, row.created_at, row.expires_at,
      );
      await this.scheduleExpiry();
    }
    if (row.state === "ready") {
      this.broadcast({ type: "item", item: present(row) });
      return Response.json({ state: "ready" });
    }
    return this.store(body, row);
  }

  private async store(body: BodyReader, row: Row): Promise<Response> {
    // A phone that lost its connection starts again from the top.
    this.stopUpload(row.id);
    const upload = new Upload();
    this.uploads.set(row.id, upload);
    this.broadcast({ type: "item", item: present(row) });

    try {
      for (let n = 0, left = row.size; left > 0; n++) {
        const bytes = await body.take(Math.min(CHUNK, left));
        // Replaced by a newer attempt, removed by the Mac, or expired.
        if (this.uploads.get(row.id) !== upload) return error(409, "stopped");
        this.sql.exec("INSERT INTO chunks (id, n, bytes) VALUES (?, ?, ?)", row.id, n, bytes);
        left -= bytes.byteLength;
        upload.advance();
      }
    } catch {
      if (this.uploads.get(row.id) === upload) this.stopUpload(row.id);
      return error(400, "interrupted");
    }
    this.sql.exec("UPDATE items SET state = 'ready' WHERE id = ?", row.id);
    this.uploads.delete(row.id);
    upload.advance();
    return Response.json({ state: "ready" });
  }

  /** Ends an upload and forgets the part that arrived. */
  private stopUpload(id: string) {
    const upload = this.uploads.get(id);
    this.uploads.delete(id);
    this.sql.exec("DELETE FROM chunks WHERE id = ?", id);
    upload?.advance();
  }

  private download(id: string): Response {
    const row = this.find(id);
    if (!row || row.size === 0 || (row.state !== "ready" && !this.uploads.has(id))) return error(404, "no_blob");

    let n = 0;
    let left = row.size;
    const stream = new ReadableStream<Uint8Array>({
      pull: async (controller) => {
        for (;;) {
          const chunk = this.sql
            .exec<{ bytes: ArrayBuffer }>("SELECT bytes FROM chunks WHERE id = ? AND n = ?", id, n)
            .toArray()[0];
          if (chunk) {
            controller.enqueue(new Uint8Array(chunk.bytes));
            n += 1;
            left -= chunk.bytes.byteLength;
            if (left === 0) controller.close();
            return;
          }
          const upload = this.uploads.get(id);
          if (!upload) return controller.error(new Error("The upload stopped"));
          await upload.more();
        }
      },
    });
    return new Response(stream.pipeThrough(new FixedLengthStream(row.size)), {
      headers: { "Content-Type": "application/octet-stream" },
    });
  }

  private remove(id: string): Response {
    this.forget([id]);
    return Response.json({ ok: true });
  }

  private forget(ids: string[]) {
    for (const id of ids) {
      this.stopUpload(id);
      this.sql.exec("DELETE FROM items WHERE id = ?", id);
    }
    this.broadcast({ type: "removed", ids });
  }

  // Expiry

  private async scheduleExpiry() {
    const next = this.sql.exec<{ at: number | null }>("SELECT MIN(expires_at) AS at FROM items").one().at;
    if (next !== null) await this.ctx.storage.setAlarm(next);
  }

  override async alarm() {
    const expired = this.sql
      .exec<{ id: string }>("SELECT id FROM items WHERE expires_at <= ?", Date.now())
      .toArray()
      .map((row) => row.id);
    if (expired.length > 0) this.forget(expired);
    await this.scheduleExpiry();
  }
}

/** Reads a request body in pieces of exactly the size asked for. */
class BodyReader {
  private readonly reader: ReadableStreamDefaultReader<Uint8Array>;
  private spare = new Uint8Array(0);

  constructor(body: ReadableStream<Uint8Array>) {
    this.reader = body.getReader();
  }

  async take(count: number): Promise<Uint8Array<ArrayBuffer>> {
    const piece = new Uint8Array(count);
    let filled = 0;
    while (filled < count) {
      if (this.spare.byteLength === 0) {
        const { done, value } = await this.reader.read();
        if (done) throw new Error("The body ended early");
        this.spare = new Uint8Array(value);
      }
      const part = this.spare.subarray(0, count - filled);
      piece.set(part, filled);
      filled += part.byteLength;
      this.spare = this.spare.subarray(part.byteLength);
    }
    return piece;
  }
}

function parseOffer(bytes: Uint8Array): { meta: string; thumb: string | null; size: number } | null {
  let offer: unknown;
  try {
    offer = JSON.parse(new TextDecoder().decode(bytes));
  } catch {
    return null;
  }
  if (!isRecord(offer)) return null;
  const { meta, thumb = null, size } = offer;
  if (typeof meta !== "string" || meta.length === 0 || meta.length > MAX_META) return null;
  if (thumb !== null && (typeof thumb !== "string" || thumb.length > MAX_THUMB)) return null;
  if (typeof size !== "number" || !Number.isInteger(size) || size < 0) return null;
  return { meta, thumb, size };
}

function present(row: Row) {
  return {
    id: row.id,
    meta: row.meta,
    thumb: row.thumb,
    size: row.size,
    state: row.state,
    createdAt: row.created_at,
    expiresAt: row.expires_at,
  };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isNote(value: unknown): value is string {
  return typeof value === "string" && value.length > 0 && value.length <= MAX_SEALED_NOTE;
}

async function readJson(request: Request, limit: number): Promise<Record<string, unknown> | null> {
  const length = Number(request.headers.get("Content-Length") ?? Number.NaN);
  if (!(length <= limit)) return null;
  try {
    const body: unknown = await request.json();
    return isRecord(body) ? body : null;
  } catch {
    return null;
  }
}

async function sha256(text: string): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));
  return digest.toHex();
}

function sameHash(a: string, b: string): boolean {
  const encoder = new TextEncoder();
  const left = encoder.encode(a);
  const right = encoder.encode(b);
  return left.byteLength === right.byteLength && crypto.subtle.timingSafeEqual(left, right);
}
