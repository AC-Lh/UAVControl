.pragma library

// 配置模块纯逻辑：差异计算、结构解析、语法校验、路径校验。
// 与 QML 界面解耦，可在 Node 下单独做单元测试（console/tests/config_utils_test.js）。

function computeDiff(origText, curText) {
    var orig = origText || "";
    var cur = curText || "";
    if (orig === cur)
        return { lines: [], summary: "无变更" };
    var a = orig.split(/\r?\n/);
    var b = cur.split(/\r?\n/);
    var n = a.length;
    var m = b.length;
    var lines = [];
    var addCount = 0;
    var delCount = 0;
    if (n * m > 160000) {
        var pre = 0;
        while (pre < n && pre < m && a[pre] === b[pre])
            pre++;
        var suf = 0;
        while (suf < n - pre && suf < m - pre && a[n - 1 - suf] === b[m - 1 - suf])
            suf++;
        for (var i = 0; i < pre; i++)
            lines.push({ type: "same", text: a[i], oldNo: i + 1, newNo: i + 1 });
        for (var i2 = pre; i2 < n - suf; i2++) {
            lines.push({ type: "del", text: a[i2], oldNo: i2 + 1, newNo: 0 });
            delCount++;
        }
        for (var i3 = pre; i3 < m - suf; i3++) {
            lines.push({ type: "add", text: b[i3], oldNo: 0, newNo: i3 + 1 });
            addCount++;
        }
        for (var i4 = n - suf; i4 < n; i4++)
            lines.push({ type: "same", text: a[i4], oldNo: i4 + 1, newNo: m - suf + (i4 - (n - suf)) + 1 });
    } else {
        var dp = [];
        for (var r = 0; r <= n; r++) {
            dp.push(new Array(m + 1));
            dp[r][0] = 0;
        }
        for (var c = 0; c <= m; c++)
            dp[0][c] = 0;
        for (var i5 = 1; i5 <= n; i5++) {
            for (var j = 1; j <= m; j++) {
                if (a[i5 - 1] === b[j - 1])
                    dp[i5][j] = dp[i5 - 1][j - 1] + 1;
                else
                    dp[i5][j] = dp[i5 - 1][j] >= dp[i5][j - 1] ? dp[i5 - 1][j] : dp[i5][j - 1];
            }
        }
        var x = n;
        var y = m;
        var rev = [];
        while (x > 0 || y > 0) {
            if (x > 0 && y > 0 && a[x - 1] === b[y - 1]) {
                rev.push({ type: "same", text: a[x - 1], oldNo: x, newNo: y });
                x--;
                y--;
            } else if (y > 0 && (x === 0 || dp[x][y - 1] >= dp[x - 1][y])) {
                rev.push({ type: "add", text: b[y - 1], oldNo: 0, newNo: y });
                addCount++;
                y--;
            } else {
                rev.push({ type: "del", text: a[x - 1], oldNo: x, newNo: 0 });
                delCount++;
                x--;
            }
        }
        lines = rev.reverse();
    }
    var parts = [];
    if (addCount > 0)
        parts.push("+" + addCount + " 行");
    if (delCount > 0)
        parts.push("-" + delCount + " 行");
    return { lines: lines, summary: parts.length > 0 ? parts.join(" / ") : "有修改" };
}

function flattenJsonFields(obj, prefix, out) {
    var group = "顶层";
    var label = prefix;
    var dot = prefix.lastIndexOf(".");
    if (dot >= 0) {
        group = prefix.substring(0, dot);
        label = prefix.substring(dot + 1);
    }
    if (obj === null || typeof obj !== "object") {
        var kind = typeof obj === "number" ? "number" : (typeof obj === "boolean" ? "boolean" : "string");
        if (obj === null)
            kind = "json";
        out.push({ group: group, label: label.length > 0 ? label : "根值", path: prefix, value: obj === null ? "null" : String(obj), kind: kind });
        return;
    }
    if (Array.isArray(obj)) {
        out.push({ group: group, label: label.length > 0 ? label : "根数组", path: prefix, value: JSON.stringify(obj), kind: "json" });
        return;
    }
    var keys = Object.keys(obj);
    if (keys.length === 0) {
        out.push({ group: group, label: label.length > 0 ? label : "空对象", path: prefix, value: "{}", kind: "json" });
        return;
    }
    for (var i = 0; i < keys.length; i++) {
        var k = keys[i];
        flattenJsonFields(obj[k], prefix === "" ? k : prefix + "." + k, out);
    }
}

function parseLineFields(text) {
    var rawLines = text.split(/\r?\n/);
    var lineEnding = text.indexOf("\r\n") >= 0 ? "\r\n" : "\n";
    var fields = [];
    var groupStack = [];
    var currentSection = "";
    var hasSection = false;
    var hasYamlParent = false;
    for (var i = 0; i < rawLines.length; i++) {
        var line = rawLines[i];
        var trimmedLine = line.trim();
        if (trimmedLine === "" || trimmedLine.charAt(0) === "#" || trimmedLine.charAt(0) === ";" || trimmedLine.indexOf("//") === 0)
            continue;
        var secMatch = /^\s*\[([^\]]+)\]\s*(?:[#;].*)?$/.exec(line);
        if (secMatch) {
            currentSection = secMatch[1].trim();
            groupStack = [];
            hasSection = true;
            continue;
        }
        var indent = line.match(/^\s*/)[0].length;
        var m = /^(\s*)([A-Za-z0-9_.\-\[\]"']+)\s*(=|:)\s*(.*)$/.exec(line);
        if (!m)
            continue;
        var key = m[2];
        var sep = m[3];
        var rest = m[4];
        var valuePart = rest;
        var suffix = "";
        var quoteChar = "";
        var inQuote = false;
        var commentIdx = -1;
        for (var c = 0; c < rest.length; c++) {
            var ch = rest.charAt(c);
            if (inQuote) {
                if (ch === quoteChar)
                    inQuote = false;
                continue;
            }
            if (ch === '"' || ch === "'") {
                inQuote = true;
                quoteChar = ch;
                continue;
            }
            if ((ch === "#" || ch === ";") && (c === 0 || rest.charAt(c - 1) === " " || rest.charAt(c - 1) === "\t")) {
                commentIdx = c;
                break;
            }
        }
        if (commentIdx >= 0) {
            valuePart = rest.substring(0, commentIdx);
            suffix = rest.substring(commentIdx);
        }
        var leading = valuePart.match(/^\s*/)[0];
        var noTrail = valuePart.replace(/\s+$/, "");
        var trailing = valuePart.substring(noTrail.length);
        var core = noTrail.trim();
        suffix = trailing + suffix;
        if (sep === ":" && core === "") {
            while (groupStack.length > 0 && indent <= groupStack[groupStack.length - 1].indent)
                groupStack.pop();
            groupStack.push({ indent: indent, key: key });
            hasYamlParent = true;
            continue;
        }
        while (groupStack.length > 0 && indent <= groupStack[groupStack.length - 1].indent)
            groupStack.pop();
        var groupParts = [];
        if (currentSection !== "")
            groupParts.push(currentSection);
        for (var g = 0; g < groupStack.length; g++)
            groupParts.push(groupStack[g].key);
        var group = groupParts.length > 0 ? groupParts.join(".") : "基础";
        var valueStart = m[0].length - rest.length;
        var prefix = line.substring(0, valueStart) + leading;
        var quote = "";
        var inner = core;
        if (core.length >= 2 && ((core.charAt(0) === '"' && core.charAt(core.length - 1) === '"') || (core.charAt(0) === "'" && core.charAt(core.length - 1) === "'"))) {
            quote = core.charAt(0);
            inner = core.substring(1, core.length - 1);
        }
        var kind = "string";
        if (quote === "" && /^-?\d+(\.\d+)?([eE][+-]?\d+)?$/.test(inner))
            kind = "number";
        else if (quote === "" && (inner === "true" || inner === "false"))
            kind = "boolean";
        var fieldPath = group === "基础" ? key : group + "." + key;
        fields.push({ group: group, label: key, line: i, prefix: prefix, suffix: suffix, quote: quote, value: inner, kind: kind, path: fieldPath });
    }
    var formatLabel = "未识别格式";
    if (fields.length > 0) {
        if (hasSection)
            formatLabel = "INI / TOML";
        else if (hasYamlParent)
            formatLabel = "YAML";
        else
            formatLabel = "键值对";
    }
    return { fields: fields, formatLabel: formatLabel, lineEnding: lineEnding };
}

function parseConfigStructure(text) {
    var src = text || "";
    var trimmed = src.trim();
    if (trimmed.length === 0)
        return { fields: [], formatLabel: "空内容", lineEnding: "\n", rebuild: false };
    if (trimmed.charAt(0) === "{" || trimmed.charAt(0) === "[") {
        var obj = null;
        try {
            obj = JSON.parse(src);
        } catch (e) {
            obj = null;
        }
        if (obj !== null) {
            var fields = [];
            flattenJsonFields(obj, "", fields);
            return { fields: fields, formatLabel: "JSON", lineEnding: "\n", rebuild: true };
        }
        return { fields: [], formatLabel: "JSON 解析失败", lineEnding: "\n", rebuild: false };
    }
    var parsed = parseLineFields(src);
    parsed.rebuild = true;
    return parsed;
}

function validateTextSyntax(text, fmt) {
    var lines = text.split(/\r?\n/);
    for (var i = 0; i < lines.length; i++) {
        var line = lines[i];
        var t = line.trim();
        if (t === "" || t.charAt(0) === "#" || t.charAt(0) === ";")
            continue;
        if (fmt === "env") {
            if (t.indexOf("export ") !== 0 && !/^[A-Za-z_][A-Za-z0-9_]*\s*=/.test(t))
                return "第 " + (i + 1) + " 行不是合法的 KEY=VALUE 形式";
        } else if (fmt === "ini") {
            if (t.charAt(0) === "[" && t.charAt(t.length - 1) === "]")
                continue;
            if (t.indexOf("=") < 0 && t.indexOf(":") < 0)
                return "第 " + (i + 1) + " 行缺少 = 或 :（INI/systemd 格式不合法）";
        } else if (fmt === "yaml") {
            if (/^\t/.test(line))
                return "第 " + (i + 1) + " 行以 Tab 缩进，YAML 仅允许空格";
        }
    }
    return "";
}

function normalizePathText(p) {
    p = String(p || "").trim().replace(/\\/g, "/");
    while (p.length > 1 && p.charAt(p.length - 1) === "/")
        p = p.substring(0, p.length - 1);
    return p;
}

function validateConfigPath(rawPath, allowedRoots) {
    var raw = String(rawPath || "").trim();
    if (raw.length === 0)
        return "请输入文件路径";
    if (raw.length > 512)
        return "路径过长（上限 512）";
    if (raw.indexOf("\u0000") >= 0)
        return "路径包含非法字符";
    if (raw.charAt(0) !== "/" && !/^[A-Za-z]:[\\/]/.test(raw))
        return "请输入绝对路径（以 / 开头）";
    var parts = raw.split(/[\\/]/);
    for (var i = 0; i < parts.length; i++) {
        if (parts[i] === "..")
            return "路径不能包含 .. 段";
    }
    var roots = allowedRoots || [];
    if (roots.length > 0) {
        var norm = normalizePathText(raw);
        var under = false;
        var preview = [];
        for (var j = 0; j < roots.length; j++) {
            var rootPath = normalizePathText(roots[j]);
            if (rootPath === "")
                continue;
            preview.push(rootPath);
            if (rootPath === "/" ? norm.charAt(0) === "/"
                                 : (norm === rootPath || norm.indexOf(rootPath + "/") === 0))
                under = true;
        }
        if (!under && preview.length > 0)
            return "路径不在节点允许的根目录内：" + preview.join("、");
    }
    return "";
}

if (typeof module !== "undefined" && module.exports) {
    module.exports = {
        computeDiff: computeDiff,
        parseLineFields: parseLineFields,
        parseConfigStructure: parseConfigStructure,
        validateTextSyntax: validateTextSyntax,
        normalizePathText: normalizePathText,
        validateConfigPath: validateConfigPath
    };
}
