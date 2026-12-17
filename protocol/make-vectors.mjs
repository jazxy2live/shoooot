// Regenerates vectors.json. Every client checks its crypto against that file.
import { createCipheriv, hkdfSync } from "node:crypto";
import { writeFileSync } from "node:fs";

const pairKey = Buffer.from(Array.from({ length: 32 }, (_, i) => i));
const derive = (info, length) => Buffer.from(hkdfSync("sha256", pairKey, Buffer.alloc(0), info, length));
const channel = derive("shoooot/v1/channel", 16).toString("hex");
const sealKey = derive("shoooot/v1/seal", 32);

function seal(purpose, context, plaintext, nonceByte) {
  const nonce = Buffer.alloc(12, nonceByte);
  const cipher = createCipheriv("aes-256-gcm", sealKey, nonce);
  cipher.setAAD(Buffer.from(`shoooot/v1/${purpose}/${context}`));
  return Buffer.concat([nonce, cipher.update(plaintext, "utf8"), cipher.final(), cipher.getAuthTag()]).toString("base64");
}

const id = "00112233445566778899aabbccddeeff";
const meta = JSON.stringify({
  kind: "text", name: "", mime: "text/plain", size: 11, text: "héllo 👋", from: "Pixel 9", sentAt: 1760000000000,
});

writeFileSync(
  new URL("vectors.json", import.meta.url),
  JSON.stringify(
    {
      pairKey: pairKey.toString("base64url"),
      hosts: ["192.168.1.20", "Sams-MacBook.local"],
      port: 47240,
      macName: "Sam's MacBook & Co",
      pairLink: `http://192.168.1.20:47240/#v=1&k=${pairKey.toString("base64url")}&h=192.168.1.20%2CSams-MacBook.local&p=47240&n=Sam%27s%20MacBook%20%26%20Co`,
      awayLink: `https://relay.example.com/#v=1&k=${pairKey.toString("base64url")}&h=192.168.1.20%2CSams-MacBook.local&p=47240&n=Sam%27s%20MacBook%20%26%20Co&r=https%3A%2F%2Frelay.example.com`,
      siteLink: `https://example.com/app/#v=1&k=${pairKey.toString("base64url")}&h=192.168.1.20%2CSams-MacBook.local&p=47240&n=Sam%27s%20MacBook%20%26%20Co`,
      channel,
      token: derive("shoooot/v1/token", 32).toString("base64url"),
      farSecret: derive("shoooot/v1/far", 32).toString("base64url"),
      farPass: derive("shoooot/v1/far-pass", 32).toString("base64url"),
      sealKey: sealKey.toString("hex"),
      boxes: [
        { purpose: "meta", context: id, plaintext: meta, sealed: seal("meta", id, meta, 7) },
        { purpose: "device", context: channel, plaintext: '{"name":"Pixel 9"}', sealed: seal("device", channel, '{"name":"Pixel 9"}', 9) },
      ],
    },
    null,
    2,
  ) + "\n",
);
