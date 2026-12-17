#!/usr/bin/env node
// `npx shoooot`: runs the installer for this computer, which sits next to this file.
const { spawnSync } = require("node:child_process");
const { join } = require("node:path");

const [command, args] =
  process.platform === "win32"
    ? ["powershell", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", `iex (Get-Content -Raw -LiteralPath '${join(__dirname, "win").replace(/'/g, "''")}')`]]
    : ["sh", [join(__dirname, "get")]];
const { status } = spawnSync(command, args, { stdio: "inherit" });
process.exit(status ?? 1);
