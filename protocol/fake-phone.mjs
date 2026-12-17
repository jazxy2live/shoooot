// Plays the phone, for trying a desktop app without one.
//   node fake-phone.mjs <pair.key> <port> hello "Pixel 9"
//   node fake-phone.mjs <pair.key> <port> send photo.png "text:Some words" "link:https://example.com"
//   node fake-phone.mjs <pair.key> <port> listen <seconds>
// Give far:<path to the `call` example in far/> as the port to come in from another network instead.
import { spawn } from "node:child_process";
import { createCipheriv, createDecipheriv, hkdfSync, randomBytes } from "node:crypto";
import { readFileSync } from "node:fs";
import { connect } from "node:net";
import { basename } from "node:path";

const [keyFile, port, command, ...rest] = process.argv.slice(2);
const derive = (info) => Buffer.from(hkdfSync("sha256", readFileSync(keyFile), Buffer.alloc(0), `shoooot/v1/${info}`, 32));
const sealKey = derive("seal");

const isFar = port.startsWith("far:");
const way = isFar ? await callFromAfar(port.slice(4)) : Number(port);

async function callFromAfar(program) {
  const bridge = spawn(program, { stdio: ["pipe", "pipe", "inherit"] });
  bridge.stdin.write(derive("far"));
  const [line] = await Promise.race([
    new Promise((resolve) => bridge.stdout.once("data", (text) => resolve([String(text)]))),
    new Promise((_, reject) => bridge.once("exit", () => reject(new Error("Can't be reached from afar")))),
  ]);
  // Nothing more to hear from it. It ends when this does.
  for (const open of [bridge, bridge.stdin, bridge.stdout]) open.unref();
  console.log(`connected ${line.trim().split(" ").slice(1).join(" ")}`);
  return parseInt(line);
}

function seal(plain, purpose, context) {
  const nonce = randomBytes(12);
  const cipher = createCipheriv("aes-256-gcm", sealKey, nonce).setAAD(Buffer.from(`shoooot/v1/${purpose}/${context}`));
  return Buffer.concat([nonce, cipher.update(plain), cipher.final(), cipher.getAuthTag()]);
}

function open(box, purpose, context) {
  const cipher = createDecipheriv("aes-256-gcm", sealKey, box.subarray(0, 12));
  cipher.setAAD(Buffer.from(`shoooot/v1/${purpose}/${context}`)).setAuthTag(box.subarray(-16));
  return Buffer.concat([cipher.update(box.subarray(12, -16)), cipher.final()]);
}

const frame = (box) => {
  const length = Buffer.alloc(4);
  length.writeUInt32BE(box.length);
  return Buffer.concat([length, box]);
};

async function dial(offer) {
  const socket = connect(way, "127.0.0.1");
  await new Promise((resolve, reject) => socket.once("connect", resolve).once("error", reject));
  const chunks = socket[Symbol.asyncIterator]();
  let buffer = Buffer.alloc(0);
  const read = async (count) => {
    while (buffer.length < count) {
      const { value, done } = await chunks.next();
      if (done) throw new Error("The computer hung up");
      buffer = Buffer.concat([buffer, value]);
    }
    const bytes = buffer.subarray(0, count);
    buffer = buffer.subarray(count);
    return bytes;
  };
  if (isFar) socket.write(derive("far-pass"));
  socket.write(Buffer.concat([Buffer.from("SHT1"), frame(seal(JSON.stringify(offer), "offer", "direct"))]));
  const readFrame = async (purpose, context) => JSON.parse(open(await read((await read(4)).readUInt32BE(0)), purpose, context));
  return { socket, read, readFrame, status: async (context) => (await readFrame("reply", context)).status };
}

if (command === "hello") {
  console.log(await (await dial({ device: rest[0] })).status("hello"));
} else if (command === "send") {
  for (const thing of rest) {
    const id = randomBytes(16).toString("hex");
    const words = /^(text|link):(.*)$/s.exec(thing);
    const file = words ? null : readFileSync(thing);
    const isImage = /\.(png|jpe?g)$/i.test(thing);
    const meta = {
      kind: words?.[1] ?? (isImage ? "image" : "file"), name: words ? "" : basename(thing),
      mime: words ? "text/plain" : isImage ? `image/${/png$/i.test(thing) ? "png" : "jpeg"}` : "application/octet-stream",
      size: file?.length ?? words[2].length, from: "Fake phone", sentAt: Date.now(), ...(words ? { text: words[2] } : {}),
    };
    const blob = file && seal(file, "blob", id);
    const call = await dial({ id, meta: seal(JSON.stringify(meta), "meta", id).toString("base64"), size: blob?.length ?? 0 });
    let status = await call.status(id);
    if (status === "go") {
      call.socket.write(blob);
      status = await call.status(id);
    }
    console.log(`${meta.kind} ${meta.name || meta.text.slice(0, 30)}: ${status}`);
    call.socket.destroy();
  }
} else if (command === "listen") {
  const nonce = randomBytes(16).toString("hex");
  const call = await dial({ listen: "Fake phone", nonce });
  console.log(`listening: ${await call.status(nonce)}`);
  setTimeout(() => process.exit(0), Number(rest[0]) * 1000);
  for (;;) {
    const push = await call.readFrame("push", nonce);
    if (push.size) push.file = open(await call.read(push.size), "blob", push.id);
    if (push.id) console.log(`got ${push.meta.kind} ${push.meta.name || push.meta.text} ${push.file?.length ?? ""}`.trim());
    call.socket.write(frame(seal('{"status":"ok"}', "reply", push.id ?? nonce)));
  }
}
process.exit(0);
