// ConfigUtils.js 纯逻辑单元测试（Node 直接运行，不依赖 Qt/QML）
// 运行：node hwm/prod/console/tests/config_utils_test.js
const assert = require("assert");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const srcPath = path.join(__dirname, "..", "qml", "js", "ConfigUtils.js");
const src = fs.readFileSync(srcPath, "utf8").replace(/^\s*\.pragma\s+library\s*/, "");
const sandbox = { module: { exports: {} }, exports: {} };
vm.runInNewContext(src, sandbox, { filename: "ConfigUtils.js" });
const U = sandbox.module.exports;

let passed = 0;
function test(name, fn) {
    try {
        fn();
        passed++;
        console.log("ok - " + name);
    } catch (e) {
        console.error("FAIL - " + name);
        console.error(e && e.stack ? e.stack : e);
        process.exitCode = 1;
    }
}

test("computeDiff: 相同内容无变更", () => {
    const d = U.computeDiff("a=1\n", "a=1\n");
    assert.strictEqual(d.summary, "无变更");
    assert.strictEqual(d.lines.length, 0);
});

test("computeDiff: 行级增删统计", () => {
    const d = U.computeDiff("a=1\nb=2\n", "a=1\nb=3\nc=4\n");
    assert.strictEqual(d.summary, "+2 行 / -1 行");
    const adds = d.lines.filter(x => x.type === "add");
    const dels = d.lines.filter(x => x.type === "del");
    assert.strictEqual(adds.length, 2);
    assert.strictEqual(dels.length, 1);
    assert.strictEqual(adds[0].text, "b=3");
    assert.strictEqual(dels[0].text, "b=2");
});

test("parseLineFields: env 键值对与行尾注释", () => {
    const r = U.parseLineFields("# c\nUAV_A_PORT=57008 # port\nUAV_CTRL_ALLOW=\"192.168.1.0/24\"\n");
    assert.strictEqual(r.formatLabel, "键值对");
    assert.strictEqual(r.fields.length, 2);
    assert.strictEqual(r.fields[0].path, "UAV_A_PORT");
    assert.strictEqual(r.fields[0].value, "57008");
    assert.strictEqual(r.fields[0].kind, "number");
    assert.strictEqual(r.fields[1].value, "192.168.1.0/24");
    assert.strictEqual(r.fields[1].quote, "\"");
});

test("parseLineFields: INI section 路径", () => {
    const r = U.parseLineFields("[UdpEndpoint gcs-radio]\nMode=Normal\nPort=14550\n");
    assert.strictEqual(r.formatLabel, "INI / TOML");
    assert.strictEqual(r.fields[1].path, "UdpEndpoint gcs-radio.Port");
    assert.strictEqual(r.fields[1].value, "14550");
});

test("parseLineFields: YAML 嵌套顶层键", () => {
    const r = U.parseLineFields("srtAddress: :8890\npathDefaults:\n  record: false\n");
    assert.strictEqual(r.formatLabel, "YAML");
    const addr = r.fields.find(f => f.path === "srtAddress");
    const rec = r.fields.find(f => f.path === "pathDefaults.record");
    assert.ok(addr && addr.value === ":8890");
    assert.ok(rec && rec.value === "false" && rec.kind === "boolean");
});

test("parseConfigStructure: JSON 与失败分支", () => {
    const ok = U.parseConfigStructure('{\n  "a": 1,\n  "b": {"c": true}\n}\n');
    assert.strictEqual(ok.formatLabel, "JSON");
    assert.strictEqual(ok.rebuild, true);
    assert.ok(ok.fields.some(f => f.path === "b.c" && f.value === "true"));
    const bad = U.parseConfigStructure("{bad json");
    assert.strictEqual(bad.formatLabel, "JSON 解析失败");
    assert.strictEqual(bad.rebuild, false);
    const empty = U.parseConfigStructure("   \n");
    assert.strictEqual(empty.formatLabel, "空内容");
    assert.strictEqual(empty.rebuild, false);
});

test("validateTextSyntax: env/ini/yaml 基础校验", () => {
    assert.strictEqual(U.validateTextSyntax("A=1\nexport B=2\n", "env"), "");
    assert.ok(U.validateTextSyntax("A=1\nbad line\n", "env").indexOf("第 2 行") >= 0);
    assert.strictEqual(U.validateTextSyntax("[Service]\nUser=zf\n", "ini"), "");
    assert.ok(U.validateTextSyntax("[Service]\nnot valid\n", "ini").indexOf("第 2 行") >= 0);
    assert.strictEqual(U.validateTextSyntax("a: 1\n  b: 2\n", "yaml"), "");
    assert.ok(U.validateTextSyntax("a: 1\n\tb: 2\n", "yaml").indexOf("Tab") >= 0);
});

test("validateConfigPath: 绝对路径、穿越与允许根目录", () => {
    assert.strictEqual(U.validateConfigPath("/etc/default/vision", []), "");
    assert.ok(U.validateConfigPath("relative/path", []).length > 0);
    assert.ok(U.validateConfigPath("/etc/../etc/passwd", []).indexOf("..") >= 0);
    assert.ok(U.validateConfigPath("/tmp/a.conf", ["/etc/default"]).indexOf("允许的根目录") >= 0);
    assert.strictEqual(U.validateConfigPath("/etc/default/sub/a.conf", ["/etc/default"]), "");
    assert.strictEqual(U.validateConfigPath("/etc/default", ["/etc/default/"]), "");
    assert.strictEqual(U.validateConfigPath("/a.conf", ["/"]), "");
});

test("normalizePathText: 斜杠归一与去尾斜杠", () => {
    assert.strictEqual(U.normalizePathText(" /etc/default/srt-relay/ "), "/etc/default/srt-relay");
    assert.strictEqual(U.normalizePathText("C:\\hwm\\conf\\"), "C:/hwm/conf");
});

if (process.exitCode) {
    process.exit(process.exitCode);
}
console.log("all passed: " + passed);
