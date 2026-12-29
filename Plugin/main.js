// Runs inside Bob's JavaScriptCore sandbox. No OpenAI credentials here.
var crypto = require("crypto-js");
var localURL = "http://127.0.0.1:49368/v1/";
var pairPath = "$sandbox/lingodock-v1.json";
var repair = "请打开译桥，选择「重新配对」或「安装插件」，再到 Bob 验证。";
var offline = "无法连接本机助手，请先打开 LingoDock（译桥）。";
var pairing = null, sequence = 0;
function supportLanguages() {
  return "auto zh-Hans zh-Hant yue en ja ko fr de es it ru pt pt-pt pt-br nl pl ar tr vi th id ms uk sv fi da no el he hi cs ro hu fa bn bg sk ta"
      .split(" ");
}
function pluginTimeoutInterval() {
  return 120;
}
function sign(value, key) {
  return crypto.HmacSHA256(value, key).toString();
}
function unique() {
  // A correlation label only. The assistant generates all secret keys and single-use nonces.
  return Date.now() + "-" + (++sequence) + "-" + Math.random().toString(36).slice(2);
}
function read(path) {
  try {
    if ($file.exists(path)) return JSON.parse($file.read(path).toUTF8());
  } catch (e) {
  }
  return {};
}
function call(path, data, done) {
  $http.request({
    url: localURL + path,
    method: "POST",
    timeout: 6,
    header: {"Content-Type": "application/json"},
    body: data,
    handler: function(r) {
      var v = r.data;
      if (typeof v === "string") {
        try {
          v = JSON.parse(v);
        } catch (e) {
          v = null;
        }
      }
      if (v && v.error) return done(repair);
      if (!v || r.error) return done(offline);
      done(null, v);
    }
  });
}
function pair(seed, cb) {
  if (pairing) {
    pairing.push(cb);
    return;
  }
  pairing = [cb];
  function finish(err, key) {
    var listeners = pairing;
    pairing = null;
    listeners.forEach(function(fn) {
      fn(err, key);
    });
  }
  var client = unique();
  call("pair", {client: client, proof: sign("pair|" + client, seed)}, function(err, r) {
    if (err || !r.salt) return finish(err || repair);
    var key = sign("key|" + client + "|" + r.salt, seed);
    if (r.proof !== sign("accepted|" + client, key)) return finish(repair);
    try {
      var data = JSON.stringify({key: key, tag: sign("used", seed)});
      if (!$file.write({path: pairPath, data: $data.fromUTF8(data)})) return finish(repair);
    } catch (e) {
      return finish(repair);
    }
    finish(null, key);
  });
}
function authorize(path, payload, cb) {
  var saved = read(pairPath), seed = read("/install.json").ticket;
  function start(err, key) {
    if (err || !key) return cb(err || repair);
    var client = unique();
    call("challenge", {client: client, proof: sign("hello|" + client, key)}, function(error, r) {
      if (error) return cb(error);
      if (!r.nonce || r.proof !== sign("server|" + client + "|" + r.nonce, key))
        return cb(repair);
      cb(null, {
        nonce: r.nonce,
        payload: payload,
        proof: sign("/v1/" + path + "|" + r.nonce + "|" + payload, key)
      });
    });
  }
  if (seed && saved.tag !== sign("used", seed))
    pair(seed, start);
  else
    start(null, saved.key);
}
function failure(msg) {
  return {type: "api", message: msg};
}
function pluginValidate(completion) {
  authorize("check", "", function(err, request) {
    if (err) return completion({result: false, error: failure(err)});
    call("check", request, function(error, r) {
      if (error || !r.ok || !r.ready) {
        completion({
          result: false,
          error: failure(error || ("本机已配对。" + r.status + "，请打开译桥。"))
        });
      } else
        completion({result: true});
    });
  });
}
function translate(query) {
  var from = query.detectFrom || query.from || "auto", to = query.detectTo || query.to || "auto";
  if (to === "auto") to = /^zh/.test(from) ? "en" : "zh-Hans";
  var version = $env.appVersion.split(".").map(Number);
  var modern = version[0] > 1 || (version[0] === 1 && version[1] >= 21);
  var partial = "", result = "", error = "", buf = "", finished = false;
  function pack(s) {
    var out = {from: from, to: to};
    if (modern)
      out.content = {format: "plain", text: s};
    else
      out.toParagraphs = [s];
    return {result: out};
  }
  var cancellation;
  function complete(value) {
    if (finished) return;
    finished = true;
    if (cancellation) cancellation.dispose();
    query.onCompletion(value);
  }
  if (query.cancelSignal && query.cancelSignal.subscribe) {
    cancellation = query.cancelSignal.subscribe(function() {
      complete({error: failure("已取消。")});
    });
  }
  function receive(line) {
    if (!line.trim() || error || finished) return;
    var event;
    try {
      event = JSON.parse(line);
    } catch (e) {
      error = "译桥数据不完整，请重试。";
      return;
    }
    if (event.error) error = event.error;
    if (event.delta) {
      partial += event.delta;
      if (query.onStream) query.onStream(pack(partial).result);
    }
    if (event.result) result = event.result;
  }
  var payload = JSON.stringify({from: from, to: to, text: query.text});
  authorize("translate", payload, function(err, request) {
    if (finished) return;
    if (err) return complete({error: failure(err)});
    $http.streamRequest({
      url: localURL + "translate",
      method: "POST",
      timeout: 105,
      header: {"Content-Type": "application/json"},
      body: request,
      cancelSignal: query.cancelSignal,
      streamHandler: function(chunk) {
        if (finished) return;
        buf += chunk.text || "";
        var lines = buf.split("\n");
        buf = lines.pop();
        lines.forEach(receive);
      },
      handler: function() {
        if (buf) receive(buf);
        complete(
            !error && result ? pack(result) :
                               {error: failure(error || "翻译连接中断，请打开译桥检查设置。")});
      }
    });
  });
}
