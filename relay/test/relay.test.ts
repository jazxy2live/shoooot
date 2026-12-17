import { runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { env, exports } from "cloudflare:workers";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { LIFETIME_MS, MAX_BLOB, MAX_ITEMS } from "../src/channel";

const hex = (bytes: number) => crypto.getRandomValues(new Uint8Array(bytes)).toHex();
const newToken = () =>
  crypto.getRandomValues(new Uint8Array(32)).toBase64({ alphabet: "base64url", omitPadding: true });

let channel: string;
let token: string;

function call(method: string, path = "", init: RequestInit & { as?: string } = {}) {
  const { as = token, ...rest } = init;
  return exports.default.fetch(`https://relay.test/v1/channels/${channel}${path}`, {
    ...rest,
    method,
    headers: { Authorization: `Bearer ${as}`, ...(rest.headers as Record<string, string>) },
  });
}

/** One request: length, offer, then the sealed blob. */
function frame(size: number, offer: object = {}) {
  const head = new TextEncoder().encode(JSON.stringify({ meta: "bWV0YQ==", thumb: null, size, ...offer }));
  const start = new Uint8Array(4 + head.length);
  new DataView(start.buffer).setUint32(0, head.length);
  start.set(head, 4);
  return start;
}

function send(id: string, blob = new Uint8Array(0), offer: object = {}) {
  const start = frame(blob.length, offer);
  const body = new Uint8Array(start.length + blob.length);
  body.set(start);
  body.set(blob, start.length);
  return call("PUT", `/items/${id}`, { body, headers: { "Content-Length": String(body.length) } });
}

const random = (size: number) => {
  const bytes = new Uint8Array(size);
  for (let i = 0; i < size; i += 65536) crypto.getRandomValues(bytes.subarray(i, i + 65536));
  return bytes;
};

const chunks = () =>
  runInDurableObject(stub(), (_, state) => state.storage.sql.exec<{ n: number }>("SELECT COUNT(*) AS n FROM chunks").one().n);

async function items(): Promise<any[]> {
  return ((await (await call("GET", "/items")).json()) as { items: any[] }).items;
}

async function openSocket() {
  const response = await call("GET", "/socket", { headers: { Upgrade: "websocket" } });
  expect(response.status).toBe(101);
  const socket = response.webSocket!;
  const inbox: any[] = [];
  socket.addEventListener("message", (event) => {
    inbox.push(event.data === "pong" ? "pong" : JSON.parse(event.data as string));
  });
  socket.accept();
  return { socket, inbox };
}

const stub = () => env.CHANNELS.get(env.CHANNELS.idFromName(channel));

beforeEach(async () => {
  channel = hex(16);
  token = newToken();
  // Each test is a different visitor, so the per-IP creation limit stays out of the way.
  const created = await call("PUT", "", { headers: { "CF-Connecting-IP": hex(4) } });
  expect(created.status).toBe(201);
});

describe("access", () => {
  it("lets the owner re-create the channel and nobody else", async () => {
    expect((await call("PUT")).status).toBe(200);
    expect((await call("PUT", "", { as: newToken() })).status).toBe(401);
  });

  it("rejects a missing or wrong token everywhere", async () => {
    for (const path of ["/items", "/socket", `/items/${hex(16)}/blob`]) {
      expect((await call("GET", path, { as: newToken() })).status).toBe(401);
      expect((await call("GET", path, { as: "" })).status).toBe(401);
    }
  });

  it("has nothing to say about channels that don't exist", async () => {
    channel = hex(16);
    expect((await call("GET", "/items")).status).toBe(404);
  });

  it("stores only a hash of the token", async () => {
    const rows = await runInDurableObject(stub(), (_, state) => state.storage.sql.exec("SELECT * FROM channel").toArray());
    expect(JSON.stringify(rows)).not.toContain(token);
  });

  it("limits how fast one address can create channels", async () => {
    const ip = hex(4);
    const statuses: number[] = [];
    for (let i = 0; i < 12; i++) {
      channel = hex(16);
      statuses.push((await call("PUT", "", { headers: { "CF-Connecting-IP": ip } })).status);
    }
    expect(statuses.slice(0, 10)).toEqual(Array(10).fill(201));
    expect(statuses.at(-1)).toBe(429);
  });
});

describe("items", () => {
  it("carries a file from phone to Mac", async () => {
    const { inbox } = await openSocket();
    const id = hex(16);
    const bytes = random(1_000_000);
    expect(await (await send(id, bytes, { thumb: "dGh1bWI=" })).json()).toEqual({ state: "ready" });
    await vi.waitFor(() => expect(inbox).toHaveLength(1));
    expect(inbox[0]).toMatchObject({ type: "item", item: { id, thumb: "dGh1bWI=", size: 1_000_000 } });

    const got = await call("GET", `/items/${id}/blob`);
    expect(new Uint8Array(await got.arrayBuffer())).toEqual(bytes);
  });

  it("lets the Mac read a file while the phone is still sending it", async () => {
    const { inbox } = await openSocket();
    const id = hex(16);
    const bytes = random(600_000);
    const start = frame(bytes.length);
    const { readable, writable } = new FixedLengthStream(start.length + bytes.length);
    const phone = writable.getWriter();
    const sending = call("PUT", `/items/${id}`, {
      body: readable,
      headers: { "Content-Length": String(start.length + bytes.length) },
    });

    await phone.write(start);
    await vi.waitFor(() => expect(inbox).toHaveLength(1));
    expect(inbox[0].item.state).toBe("uploading");

    const reader = (await call("GET", `/items/${id}/blob`)).body!.getReader();
    await phone.write(bytes.subarray(0, 300_000));
    const first = await reader.read();
    expect(first.value).toEqual(bytes.subarray(0, first.value!.length));
    expect((await items())[0].state).toBe("uploading");

    await phone.write(bytes.subarray(300_000));
    await phone.close();
    let received = first.value!.length;
    for (let next = await reader.read(); !next.done; next = await reader.read()) received += next.value.length;
    expect(received).toBe(600_000);
    expect(await (await sending).json()).toEqual({ state: "ready" });
  });

  it("starts over cleanly when the phone drops out", async () => {
    const id = hex(16);
    const bytes = random(600_000);
    const start = frame(bytes.length);
    const { readable, writable } = new TransformStream<Uint8Array, Uint8Array>();
    const phone = writable.getWriter();
    const sending = call("PUT", `/items/${id}`, {
      body: readable,
      headers: { "Content-Length": String(start.length + bytes.length) },
    }).catch(() => null);
    await phone.write(start);
    await phone.write(bytes.subarray(0, 300_000));
    await vi.waitFor(async () => expect(await chunks()).toBe(1));
    await phone.abort(new Error("lost signal")).catch(() => {});
    await sending;
    await vi.waitFor(async () => expect(await chunks()).toBe(0));
    expect((await call("GET", `/items/${id}/blob`)).status).toBe(404);

    expect((await send(id, bytes)).status).toBe(200);
    expect(new Uint8Array(await (await call("GET", `/items/${id}/blob`)).arrayBuffer())).toEqual(bytes);
    expect(await items()).toHaveLength(1);
  });

  it("makes text ready at once", async () => {
    const id = hex(16);
    expect(await (await send(id)).json()).toEqual({ state: "ready" });
    expect((await items()).map((i) => [i.id, i.state])).toEqual([[id, "ready"]]);
  });

  it("treats a repeated send as the same item", async () => {
    const id = hex(16);
    const { inbox } = await openSocket();
    await send(id, random(10));
    await send(id, random(10));
    expect(await items()).toHaveLength(1);
    await vi.waitFor(() => expect(inbox).toHaveLength(1));
  });

  it("refuses oversized, mis-sized and malformed input", async () => {
    expect((await send(hex(16), new Uint8Array(MAX_BLOB + 1))).status).toBe(413);
    expect((await send("nope", random(5))).status).toBe(400);
    expect((await send(hex(16), random(5), { size: 6 })).status).toBe(400);
    expect((await send(hex(16), random(5), { meta: 7 })).status).toBe(400);
    const junk = new Uint8Array([255, 255, 255, 255, 1]);
    expect((await call("PUT", `/items/${hex(16)}`, { body: junk, headers: { "Content-Length": "5" } })).status).toBe(400);
    expect(await items()).toEqual([]);
  });

  it("accepts a file at exactly the 10 MiB cap", async () => {
    const id = hex(16);
    expect((await send(id, new Uint8Array(MAX_BLOB))).status).toBe(200);
    expect((await (await call("GET", `/items/${id}/blob`)).arrayBuffer()).byteLength).toBe(MAX_BLOB);
  });

  it("stops taking items when the shelf is full", async () => {
    await runInDurableObject(stub(), (_, state) => {
      for (let i = 0; i < MAX_ITEMS; i++) {
        state.storage.sql.exec("INSERT INTO items VALUES (?, 'm', NULL, 0, 'ready', 0, ?)", hex(16), Date.now() + 1e6);
      }
    });
    expect((await send(hex(16))).status).toBe(507);
  });

  it("removes an item, its bytes and its card", async () => {
    const { inbox } = await openSocket();
    const id = hex(16);
    await send(id, random(3));
    expect((await call("DELETE", `/items/${id}`)).status).toBe(200);
    expect(await items()).toEqual([]);
    expect(await chunks()).toBe(0);
    await vi.waitFor(() => expect(inbox.at(-1)).toEqual({ type: "removed", ids: [id] }));
  });
});

describe("live connection", () => {
  it("answers pings and ignores junk", async () => {
    const { socket, inbox } = await openSocket();
    socket.send("not json");
    socket.send("ping");
    await vi.waitFor(() => expect(inbox).toEqual(["pong"]));
  });

  it("announces a newly paired phone", async () => {
    const { inbox } = await openSocket();
    const body = JSON.stringify({ device: "cGl4ZWw=" });
    const said = await call("POST", "/devices", { body, headers: { "Content-Length": String(body.length) } });
    expect(said.status).toBe(200);
    await vi.waitFor(() => expect(inbox).toEqual([{ type: "device", device: "cGl4ZWw=" }]));
  });
});

describe("expiry", () => {
  it("deletes items and bytes 24 hours after they were announced, and not before", async () => {
    const { inbox } = await openSocket();
    const [first, second] = [hex(16), hex(16)];
    await send(first, random(4));
    await send(second);

    const due = await runInDurableObject(stub(), (_, state) => state.storage.getAlarm());
    expect(due! - Date.now()).toBeGreaterThan(LIFETIME_MS - 60_000);
    expect(due! - Date.now()).toBeLessThanOrEqual(LIFETIME_MS);

    // Age only the first item past its deadline.
    await runInDurableObject(stub(), (_, state) => {
      state.storage.sql.exec("UPDATE items SET expires_at = ? WHERE id = ?", Date.now() - 1, first);
    });
    expect((await items()).map((i) => i.id)).toEqual([second]);
    expect((await call("GET", `/items/${first}/blob`)).status).toBe(404);

    expect(await runDurableObjectAlarm(stub())).toBe(true);
    expect(await chunks()).toBe(0);
    await vi.waitFor(() => expect(inbox.at(-1)).toEqual({ type: "removed", ids: [first] }));

    const next = await runInDurableObject(stub(), (_, state) => state.storage.getAlarm());
    expect(next).toBeGreaterThan(Date.now());
  });

  it("wipes everything when the Mac resets pairing", async () => {
    const id = hex(16);
    await send(id, random(2));
    expect((await call("DELETE")).status).toBe(200);
    expect(await chunks()).toBe(0);
    expect((await call("GET", "/items")).status).toBe(404);
  });
});
