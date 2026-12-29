// Run the actual plugin in a JS VM connected to the throwaway Swift test helper.
// The fixture has no Keychain, personal plugin, or OpenAI dependencies.
"use strict";
const assert = require("node:assert/strict");
const {spawn} = require("node:child_process");
const {createHmac} = require("node:crypto");
const {readFileSync} = require("node:fs");
const {createInterface} = require("node:readline");
const vm = require("node:vm");
const script = readFileSync("Plugin/main.js", "utf8");
const proc = spawn(".build/checks", [], {stdio: ["pipe", "pipe", "inherit"]});
const lines = createInterface({input: proc.stdout})[Symbol.asyncIterator]();
const timed = setTimeout(() => {
  proc.kill();
  throw Error("Fixture timeout")
}, 30000);
async function command(name) {
  if (name) proc.stdin.write(name + "\n");
  const line = await lines.next();
  if (line.done) throw Error("The Swift checks stopped unexpectedly");
  return JSON.parse(line.value);
}
let port, calls = [], mode = "normal";
const files = new Map();
function seed(x) {
  port = x.port;
  files.set("/install.json", JSON.stringify({ticket: x.ticket}));
}
function sign(text, key) {
  return createHmac("sha256", key).update(text).digest("hex")
}
async function post(path, data, headers = {}) {
  const response = await fetch("http://127.0.0.1:" + port + "/v1/" + path, {
    method: "POST",
    headers: {"Content-Type": "application/json", ...headers},
    body: JSON.stringify(data)
  });
  return {status: response.status, text: await response.text()};
}
function bob(version) {
  const context = {
    $env: {appVersion: version},
    require: name => {
      assert.equal(name, "crypto-js");
      return {
        HmacSHA256: sign
      }
    },
    $data: {fromUTF8: s => s},
    $file: {
      exists: p => files.has(p),
      read: p => ({toUTF8: () => files.get(p)}),
      write: ({path, data}) => {
        assert.equal(path, "$sandbox/lingodock-v1.json");
        files.set(path, data);
        return true
      }
    },
    $http: {
      async request({url, body, handler}) {
        const path = url.split("/").pop();
        assert.ok(["pair", "challenge", "check"].includes(path));
        assert.ok(!("text" in body));
        calls.push({path, body});
        if (mode === "offline") return handler({error: {}, data: null});
        const response = await post(path, body);
        const data = JSON.parse(response.text);
        if (mode === "wrong" && path === "challenge") data.proof = "invalid";
        handler({data});
      },
      async streamRequest({url, body, handler, streamHandler, cancelSignal}) {
        assert.ok(url.endsWith("/v1/translate"));
        assert.ok(cancelSignal);
        calls.push({path: "translate", body});
        const response = await post("translate", body);
        assert.equal(response.status, 200);
        assert.match(response.text, /^[\x00-\x7F]+$/);
        let raw = response.text;
        if (mode === "truncated") raw = raw.split("\n")[0] + "\n";
        if (mode === "corrupt") raw = "{\n" + raw;
        // Exercise boundaries within escaped Unicode, JSON keys and delimiters.
        for (const byte of raw) streamHandler({text: byte});
        handler({});
        handler({});
      }
    }
  };
  vm.runInNewContext(script, context);
  return context;
}
function verify(c) {
  return new Promise(resolve => c.pluginValidate(resolve))
}
function translate(c, text, from = "en", to = "zh-Hans", cancel = false) {
  return new Promise(resolve => {
    const parts = [];
    let completions = 0, listener;
    const signal = {
      subscribe(fn) {
        listener = fn;
        return {
          dispose() {
            listener = null
          }
        }
      }
    };
    c.translate({
      text,
      detectFrom: from,
      detectTo: to,
      cancelSignal: signal,
      onStream: value => parts.push(value),
      onCompletion: value => {
        assert.equal(++completions, 1);
        resolve({value, parts});
      }
    });
    if (cancel) listener();
  });
}
async function tests() {
  seed(await command());
  console.log(
      "PASS OAuth state and PKCE, signed test identity, model choice, independent requests and HTTP parsing");
  console.log(
      "PASS mock token rotation, concurrent refresh, account isolation, quota, interruption, offline and revocation");
  let c = bob("1.19.0");
  const v = await verify(c);
  assert.equal(v.result, false);
  assert.match(v.error.message, /已配对/);
  assert.ok(files.has("$sandbox/lingodock-v1.json"));
  const pair = calls.find(x => x.path === "pair").body;
  const check = calls.find(x => x.path === "check").body;
  assert.equal((await post("pair", pair)).status, 403);
  assert.equal((await post("check", check)).status, 403);
  const hello = calls.find(x => x.path === "challenge").body;
  assert.equal((await post("challenge", hello, {Origin: "http://example.test"})).status, 403);
  assert.equal((await post("challenge", hello, {Referer: "http://example.test/"})).status, 403);
  assert.equal((await post("challenge", {client: "example", proof: "irrelevant"})).status, 403);
  assert.equal((await post("translate", {})).status, 403);
  assert.equal((await post("forward", {})).status, 403);
  assert.equal((await post("challenge", hello, {"Content-Type": "text/plain"})).status, 403);
  const challenge = JSON.parse((await post("challenge", hello)).text);
  assert.equal(
      (await post("check", {...check, nonce: challenge.nonce, payload: "other"})).status, 403);
  console.log(
      "PASS local pairing, replay, wrong proof, wrong origin, media type and authenticated route restrictions");
  const legacy = await translate(c, "This is a sample.");
  assert.equal(legacy.value.result.toParagraphs.join(""), "测试通过");
  assert.equal(legacy.parts.map(x => x.toParagraphs.join("")).join("|"), "测试|测试通过");
  const modern = bob("1.21.0");
  const [one, two] = await Promise.all([
    translate(modern, "独立样例 🚆", "zh-Hans", "en"),
    translate(modern, "時刻表", "ja", "zh-Hant")
  ]);
  assert.equal(one.value.result.to, "en");
  assert.equal(two.value.result.to, "zh-Hant");
  assert.equal(two.value.result.content.text, "测试通过");
  assert.equal(one.parts.map(x => x.content.text).join("|"), "测试|测试通过");
  assert.equal(calls.filter(x => x.path === "pair").length, 1);
  assert.equal((await translate(modern, " ".repeat(8))).value.error.type, "api");
  mode = "truncated";
  assert.ok((await translate(c, "truncated")).value.error);
  mode = "corrupt";
  assert.ok((await translate(c, "corrupt")).value.error);
  const before = calls.filter(x => x.path === "translate").length;
  mode = "normal";
  assert.match((await translate(c, "cancel", "en", "fr", true)).value.error.message, /取消/);
  mode = "wrong";
  assert.ok((await translate(c, "wrong destination")).value.error);
  mode = "offline";
  assert.match((await translate(c, "offline")).value.error.message, /无法连接/);
  assert.equal(calls.filter(x => x.path === "translate").length, before);
  assert.ok(!calls.some(x => JSON.stringify(x).includes("wrong destination")));
  console.log(
      "PASS 1.19 and 1.21 contract simulations, concurrent requests, byte splits, cancellation, interruption and false-server rejection");
  mode = "normal";
  port = (await command("restart")).port;
  assert.equal(
      (await translate(bob("1.19.0"), "restart")).value.result.toParagraphs[0], "测试通过");
  await command("revoke");
  assert.ok((await translate(c, "after revoke")).value.error);
  seed(await command("expired"));
  assert.ok((await translate(c, "expired")).value.error);
  seed(await command("new"));
  const results =
      await Promise.all([translate(c, "after reimport"), translate(c, "another request")]);
  assert.ok(results.every(r => r.value.result));
  console.log(
      "PASS listener restart, revoke, expired ticket, reimport and simultaneous first use");
  proc.stdin.end("end\n");
}
tests()
    .catch(error => {
      console.error(error);
      process.exitCode = 1;
      proc.kill()
    })
    .finally(() => clearTimeout(timed));
