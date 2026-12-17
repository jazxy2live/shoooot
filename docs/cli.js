#!/usr/bin/env node
// `npx shoooot`: runs the installer that sits next to this file.
const { spawnSync } = require("node:child_process");
const { join } = require("node:path");

const { status } = spawnSync("sh", [join(__dirname, "get")], { stdio: "inherit" });
process.exit(status ?? 1);
