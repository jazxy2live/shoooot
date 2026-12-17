// Puts the pairing details inside the app as it's downloaded, so it's paired the moment it's
// installed. This happens in the phone's browser: the key never goes over the network.
//
// An Android package has a block of signatures just before its zip directory. Android ignores
// entries there that it doesn't know, and the signatures don't cover them, so adding one leaves
// the app exactly as valid as it was. `Seed.kt` reads it back.

const OURS = 0x73686f74; // "shot"
const PADDING = 0x42726577;
const MAGIC = "APK Sig Block 42";
const PAGE = 4096;

/** Returns a copy of the package with `text` inside. Throws if it isn't a signed package. */
export function personalize(apk, text) {
  const bytes = new Uint8Array(apk);
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);

  let end = bytes.length - 22;
  while (end >= 0 && view.getUint32(end, true) !== 0x06054b50) end--;
  if (end < 0) throw new Error("Not a zip file");
  const directory = view.getUint32(end + 16, true);

  const magic = String.fromCharCode(...bytes.subarray(directory - 16, directory));
  if (magic !== MAGIC) throw new Error("Not signed");
  const size = Number(view.getBigUint64(directory - 24, true));
  const start = directory - size - 8;

  // Entries are length(8) || id(4) || value. Keep all but the padding and any earlier one of ours.
  const entries = [];
  for (let at = start + 8; at < directory - 24; ) {
    const length = Number(view.getBigUint64(at, true));
    const id = view.getUint32(at + 8, true);
    if (id !== PADDING && id !== OURS) entries.push(bytes.subarray(at, at + 8 + length));
    at += 8 + length;
  }
  entries.push(entry(OURS, new TextEncoder().encode(text)));

  // Android expects the block to fill whole pages.
  const used = entries.reduce((total, e) => total + e.length, 0) + 32;
  const gap = (PAGE - ((used + 12) % PAGE)) % PAGE;
  entries.push(entry(PADDING, new Uint8Array(gap)));

  const length = used + 12 + gap;
  const result = new Uint8Array(start + length + (bytes.length - directory));
  const out = new DataView(result.buffer);
  result.set(bytes.subarray(0, start));
  out.setBigUint64(start, BigInt(length - 8), true);
  let at = start + 8;
  for (const e of entries) {
    result.set(e, at);
    at += e.length;
  }
  out.setBigUint64(at, BigInt(length - 8), true);
  result.set(new TextEncoder().encode(MAGIC), at + 8);
  result.set(bytes.subarray(directory), start + length);
  out.setUint32(start + length + (end - directory) + 16, start + length, true);
  return result;
}

function entry(id, value) {
  const bytes = new Uint8Array(12 + value.length);
  const view = new DataView(bytes.buffer);
  view.setBigUint64(0, BigInt(4 + value.length), true);
  view.setUint32(8, id, true);
  bytes.set(value, 12);
  return bytes;
}
