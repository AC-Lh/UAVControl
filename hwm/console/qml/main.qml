import QtQuick 2.12
import QtQuick.Window 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12
import "."

ApplicationWindow {
    id: root
    visible: true
    width: 1320
    height: 840
    minimumWidth: 1120
    minimumHeight: 720
    title: "HWM 主机与工作机管理端"
    color: theme.bg

    QtObject {
        id: theme
        readonly property color bg: "#eef1f4"
        readonly property color surface: "#ffffff"
        readonly property color surfaceAlt: "#f6f8fa"
        readonly property color surfaceHover: "#eaf1f8"
        readonly property color line: "#cfd6de"
        readonly property color lineSoft: "#e3e8ee"
        readonly property color text: "#1f2933"
        readonly property color textDim: "#5c6b7a"
        readonly property color textMuted: "#8a97a5"
        readonly property color accent: "#1f5fa8"
        readonly property color accentSoft: "#e4eef8"
        readonly property color success: "#1f7a4d"
        readonly property color warning: "#a15c00"
        readonly property color danger: "#b42318"
        readonly property color terminalBg: "#111820"
        readonly property color terminalText: "#d7e0e8"
        readonly property color terminalDim: "#7d8d9b"
        readonly property string fontUi: "Microsoft YaHei UI"
        readonly property string fontMono: "Consolas"
    }

    property string token: ""
    property string userName: ""
    property string userRole: ""
    property string roleCode: ""
    property bool loggedIn: false
    property string page: "overview"

    property var enrollTokens: []
    property var users: []
    property var configs: []
    property string newToken: ""
    property int confirmKillPid: -1

    property var nodes: []
    property string selectedNodeId: ""
    property var selectedNode: null
    property var metricsHistory: []
    property var processes: []
    property var services: []
    property real detailCpu: 0
    property real detailMem: 0
    property real detailDisk: 0
    property real detailLoad: 0
    property real detailRx: 0
    property real detailTx: 0

    property var alerts: []
    property var auditLogs: []
    property var overview: ({})
    property var policies: ({})
    property string policyText: ""
    property int policyVersion: 0
    property int policyBaseVersion: 0
    property string policyStatus: ""
    property var commands: []

    property string activeCommandId: ""
    property string cmdOutput: ""
    property string cmdStatus: ""
    property int cmdExitCode: -999
    property string cmdError: ""

    property string loginError: ""
    property string auditVerifyText: ""
    property bool auditVerifyOk: false
    property string toastText: ""
    property bool showToast: false
    property bool networkDown: false
    property bool smokeMode: typeof demoSmokeMode !== "undefined" ? demoSmokeMode : false
    property int smokeStep: 0

    Component.onCompleted: {
        if (smokeMode)
            smokeTimer.start();
    }

    function api(method, path, body, cb, idemKey) {
        var xhr = new XMLHttpRequest();
        xhr.open(method, demoApiBase + path, true);
        xhr.setRequestHeader("Content-Type", "application/json");
        if (root.token.length > 0)
            xhr.setRequestHeader("Authorization", "Bearer " + root.token);
        if (idemKey && idemKey.length > 0)
            xhr.setRequestHeader("Idempotency-Key", idemKey);
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE)
                return;
            var data = {};
            try {
                data = JSON.parse(xhr.responseText);
            } catch (e) {
                data = { code: "BAD_RESPONSE", message: xhr.responseText || "网络错误" };
            }
            if (xhr.status === 0) {
                if (root.loggedIn && !root.networkDown) {
                    root.networkDown = true;
                    root.toast("服务端连接中断，正在自动重试…");
                }
            } else if (root.networkDown) {
                root.networkDown = false;
                root.toast("服务端连接已恢复");
            }
            if (xhr.status === 401 && root.loggedIn && path !== "/api/v1/auth/login") {
                root.token = "";
                root.loggedIn = false;
                root.loginError = "会话已过期，请重新登录";
                root.toast("会话已过期");
            }
            if (cb)
                cb(xhr.status, data);
        };
        xhr.send(body ? JSON.stringify(body) : null);
    }

    function toast(msg) {
        root.toastText = msg;
        root.showToast = true;
        toastTimer.restart();
    }

    function fmtTime(ts) {
        if (!ts)
            return "—";
        var d = new Date(ts * 1000);
        function p(n) { return n < 10 ? "0" + n : "" + n; }
        return p(d.getHours()) + ":" + p(d.getMinutes()) + ":" + p(d.getSeconds());
    }

    function fmtAgo(ts) {
        if (!ts)
            return "—";
        var diff = Math.max(0, Math.floor(Date.now() / 1000 - ts));
        if (diff < 60)
            return diff + " 秒前";
        if (diff < 3600)
            return Math.floor(diff / 60) + " 分钟前";
        return fmtTime(ts);
    }

    function statusText(s) {
        if (s === "online") return "在线";
        if (s === "offline") return "离线";
        if (s === "running") return "运行中";
        if (s === "stopped") return "已停止";
        if (s === "pending") return "排队中";
        if (s === "succeeded") return "成功";
        if (s === "failed") return "失败";
        if (s === "canceled") return "已取消";
        if (s === "timeout") return "超时";
        return s || "—";
    }

    function resultLabel(r) {
        if (r === "ok" || r === "succeeded") return "成功";
        if (r === "failed") return "失败";
        if (r === "denied") return "拒绝";
        return r || "—";
    }

    function resultOk(r) {
        return r === "ok" || r === "succeeded";
    }

    function nodeStateText(s) {
        if (s === "pending") return "待审批";
        if (s === "online") return "在线";
        if (s === "offline") return "离线";
        if (s === "disabled") return "已禁用";
        if (s === "rejected") return "已拒绝";
        return s || "—";
    }

    function nodeStateColor(s) {
        if (s === "online") return theme.success;
        if (s === "offline") return theme.textDim;
        if (s === "pending") return theme.warning;
        return theme.danger;
    }

    function tokenState(t) {
        if (t.revoked) return "已撤销";
        if (t.used_at) return "已使用";
        if ((t.expires_at || 0) < Date.now() / 1000) return "已过期";
        return "未使用";
    }

    function configStateText(s) {
        if (s === "pending") return "待应用";
        if (s === "applied") return "已应用";
        if (s === "drift") return "已漂移";
        if (s === "missing") return "缺失";
        if (s === "failed") return "失败";
        return s || "—";
    }

    function configStateColor(s) {
        if (s === "applied") return theme.success;
        if (s === "pending") return theme.textDim;
        return theme.danger;
    }

    function login() {
        root.loginError = "";
        api("POST", "/api/v1/auth/login", {
            username: loginUser.text,
            password: loginPass.text
        }, function(code, data) {
            if (code === 200 && data.token) {
                root.token = data.token;
                root.userName = data.user.username;
                root.roleCode = data.user.role;
                root.userRole = data.user.role_name || data.user.role;
                root.loggedIn = true;
                root.page = "overview";
                root.refreshAll();
                root.refreshAudit();
                root.loadPolicies();
                root.toast("已登录：" + root.userRole);
            } else {
                root.loginError = data.message || "登录失败";
            }
        });
    }

    function logout() {
        if (root.token.length > 0)
            api("POST", "/api/v1/auth/logout", {}, function() {});
        root.token = "";
        root.loggedIn = false;
        root.userName = "";
        root.userRole = "";
        root.roleCode = "";
        root.selectedNodeId = "";
        root.selectedNode = null;
        root.nodes = [];
        root.alerts = [];
        root.auditLogs = [];
        root.overview = ({});
        root.policies = ({});
        root.commands = [];
        root.enrollTokens = [];
        root.users = [];
        root.configs = [];
        root.newToken = "";
        root.activeCommandId = "";
        root.cmdOutput = "";
        root.cmdStatus = "";
        root.page = "overview";
    }

    function refreshAll() {
        refreshOverview();
        refreshNodes();
        refreshAlerts();
        refreshCommands();
        refreshConfigs();
        refreshEnrollTokens();
        refreshUsers();
    }

    function refreshOverview() {
        api("GET", "/api/v1/overview", null, function(code, data) {
            if (code === 200)
                root.overview = data;
        });
    }

    function refreshNodes() {
        api("GET", "/api/v1/nodes", null, function(code, data) {
            if (code === 200) {
                root.nodes = data.nodes || [];
                if (root.selectedNodeId !== "") {
                    var found = false;
                    for (var i = 0; i < root.nodes.length; i++) {
                        if (root.nodes[i].id === root.selectedNodeId) {
                            found = true;
                            break;
                        }
                    }
                    if (!found) {
                        root.selectedNodeId = "";
                        root.selectedNode = null;
                    }
                }
            }
        });
    }

    function refreshAlerts() {
        api("GET", "/api/v1/alerts", null, function(code, data) {
            if (code === 200)
                root.alerts = data.alerts || [];
        });
    }

    function refreshCommands() {
        api("GET", "/api/v1/commands?limit=20", null, function(code, data) {
            if (code === 200)
                root.commands = data.commands || [];
        });
    }

    function refreshConfigs() {
        api("GET", "/api/v1/configs", null, function(code, data) {
            if (code === 200)
                root.configs = data.configs || [];
        });
    }

    function refreshEnrollTokens() {
        api("GET", "/api/v1/enrollment-tokens", null, function(code, data) {
            if (code === 200)
                root.enrollTokens = data.tokens || [];
        });
    }

    function refreshUsers() {
        api("GET", "/api/v1/users", null, function(code, data) {
            if (code === 200)
                root.users = data.users || [];
        });
    }

    function nodeAction(id, action) {
        if (action === "delete") {
            api("DELETE", "/api/v1/nodes/" + encodeURIComponent(id), null, function(code, data) {
                if (code === 200) {
                    root.toast("节点已删除");
                    if (root.selectedNodeId === id) {
                        root.selectedNodeId = "";
                        root.selectedNode = null;
                    }
                    root.refreshAll();
                } else {
                    root.toast(data.message || "操作失败");
                }
            });
            return;
        }
        api("POST", "/api/v1/nodes/" + encodeURIComponent(id) + "/" + action, {}, function(code, data) {
            if (code === 200) {
                root.toast("节点操作成功：" + action);
                root.refreshAll();
                if (root.selectedNodeId === id)
                    root.refreshSelectedNode();
            } else {
                root.toast(data.message || "操作失败");
            }
        });
    }

    function createEnrollToken() {
        var group = tokenGroup.text.trim();
        if (group.length === 0)
            group = "未分组";
        api("POST", "/api/v1/enrollment-tokens", {
            group: group,
            node_type: tokenType.currentIndex === 1 ? "workstation" : "host",
            ttl_minutes: parseInt(tokenTtl.text) || 30,
            auto_approve: tokenAuto.currentIndex === 1,
            note: ""
        }, function(code, data) {
            if (code === 201) {
                root.newToken = data.token || "";
                root.toast("注册令牌已生成（仅显示一次）");
                root.refreshEnrollTokens();
            } else {
                root.toast(data.message || "生成失败");
            }
        });
    }

    function revokeToken(id) {
        api("DELETE", "/api/v1/enrollment-tokens/" + encodeURIComponent(id), null, function(code, data) {
            if (code === 200) {
                root.toast("令牌已撤销");
                root.refreshEnrollTokens();
            } else {
                root.toast(data.message || "撤销失败");
            }
        });
    }

    function createUser() {
        var uname = newUser.text.trim();
        var pwd = newPass.text;
        if (uname.length === 0 || pwd.length < 8) {
            root.toast("用户名必填，口令至少 8 位");
            return;
        }
        var roles = ["operator", "viewer", "admin"];
        api("POST", "/api/v1/users", {
            username: uname, password: pwd, role: roles[newRole.currentIndex]
        }, function(code, data) {
            if (code === 201) {
                root.toast("用户已创建：" + uname);
                newUser.text = "";
                newPass.text = "";
                root.refreshUsers();
            } else {
                root.toast(data.message || "创建失败");
            }
        });
    }

    function setUserStatus(u, status) {
        api("PUT", "/api/v1/users/" + u.id, { role: u.role, status: status }, function(code, data) {
            if (code === 200) {
                root.toast("用户状态已更新");
                root.refreshUsers();
            } else {
                root.toast(data.message || "更新失败");
            }
        });
    }

    function deleteUser(u) {
        api("DELETE", "/api/v1/users/" + u.id, null, function(code, data) {
            if (code === 200) {
                root.toast("用户已删除");
                root.refreshUsers();
            } else {
                root.toast(data.message || "删除失败");
            }
        });
    }

    function applyConfig() {
        if (root.nodes.length === 0 || cfgNodeCombo.currentIndex < 0) {
            root.toast("请先选择节点");
            return;
        }
        var nodeId = root.nodes[cfgNodeCombo.currentIndex].id;
        var path = cfgPath.text.trim();
        if (path.length === 0) {
            root.toast("请输入目标路径");
            return;
        }
        if (path.length > 512) {
            root.toast("路径过长");
            return;
        }
        api("POST", "/api/v1/nodes/" + encodeURIComponent(nodeId) + "/configs", {
            path: path, content: cfgContent.text
        }, function(code, data) {
            if (code === 202) {
                root.toast("配置已下发，等待节点应用");
                root.refreshConfigs();
            } else {
                root.toast(data.message || "下发失败");
            }
        });
    }

    function killProcess(pid, name) {
        if (root.selectedNodeId === "")
            return;
        if (root.confirmKillPid !== pid) {
            root.confirmKillPid = pid;
            root.toast("再次点击确认结束进程 " + name + " (" + pid + ")");
            return;
        }
        root.confirmKillPid = -1;
        api("POST", "/api/v1/nodes/" + encodeURIComponent(root.selectedNodeId) +
            "/processes/" + pid + "/kill", { force: false }, function(code, data) {
                if (code === 202) {
                    root.toast("已下发结束进程：" + name + " · " + (data.trace_id || ""));
                } else {
                    root.toast(data.message || "结束进程失败");
                }
            });
    }

    function refreshAudit() {
        api("GET", "/api/v1/audit-logs?limit=100", null, function(code, data) {
            if (code === 200)
                root.auditLogs = data.logs || [];
        });
    }

    function selectNode(id) {
        root.confirmKillPid = -1;
        root.selectedNodeId = id;
        root.refreshSelectedNode();
    }

    function refreshSelectedNode() {
        if (root.selectedNodeId === "")
            return;
        api("GET", "/api/v1/nodes/" + encodeURIComponent(root.selectedNodeId), null, function(code, data) {
            if (code !== 200 || !data.node)
                return;
            var node = data.node;
            var ms = node.metrics || [];
            var last = ms.length > 0 ? ms[ms.length - 1] : null;
            node.cpu_pct = last ? last.cpu_pct : 0;
            node.mem_pct = last ? last.mem_pct : 0;
            node.disk_pct = last ? last.disk_pct : 0;
            node.load1 = last ? last.load1 : 0;
            node.net_rx_bps = last ? last.net_rx_bps : 0;
            node.net_tx_bps = last ? last.net_tx_bps : 0;
            root.selectedNode = node;
            root.metricsHistory = ms;
            root.processes = node.processes || [];
            root.services = node.services || [];
            root.detailCpu = node.cpu_pct || 0;
            root.detailMem = node.mem_pct || 0;
            root.detailDisk = node.disk_pct || 0;
            root.detailLoad = node.load1 || 0;
            root.detailRx = node.net_rx_bps || 0;
            root.detailTx = node.net_tx_bps || 0;
            if (chart)
                chart.requestPaint();
        });
    }

    function serviceAction(name, action) {
        if (root.selectedNodeId === "")
            return;
        api("POST", "/api/v1/nodes/" + encodeURIComponent(root.selectedNodeId) +
            "/services/" + encodeURIComponent(name) + "/action", { action: action },
            function(code, data) {
                if (code === 202) {
                    root.toast("已下发：" + action + " " + name + " · " + (data.trace_id || ""));
                    root.refreshSelectedNode();
                } else {
                    root.toast(data.message || "服务操作失败");
                }
            });
    }

    function openCommandForNode(id) {
        root.selectNode(id);
        for (var i = 0; i < root.nodes.length; i++) {
            if (root.nodes[i].id === id) {
                cmdNodeCombo.currentIndex = i;
                cmdShell.currentIndex = root.nodes[i].type === "workstation" ? 1 : 0;
                break;
            }
        }
        root.page = "commands";
    }

    function runCommand() {
        if (root.nodes.length === 0 || cmdNodeCombo.currentIndex < 0) {
            root.toast("请先选择目标节点");
            return;
        }
        var nodeId = root.nodes[cmdNodeCombo.currentIndex].id;
        var content = cmdInput.text.trim();
        if (content.length === 0) {
            root.toast("请输入命令");
            return;
        }
        if (content.length > 16384) {
            root.toast("命令内容不能超过 16 KB");
            return;
        }
        root.cmdError = "";
        var idemKey = "ui-" + Date.now() + "-" + Math.floor(Math.random() * 100000);
        api("POST", "/api/v1/commands", {
            node_ids: [nodeId],
            shell: cmdShell.currentText,
            content: content,
            timeout_sec: parseInt(cmdTimeout.text) || 60
        }, function(code, data) {
            if ((code === 200 || code === 201) && data.commands && data.commands.length > 0) {
                root.activeCommandId = data.commands[0].command_id;
                root.cmdOutput = "";
                root.cmdStatus = "pending";
                root.cmdExitCode = -999;
                root.cmdError = "";
                root.refreshCommand();
                root.refreshCommands();
                root.toast("命令已下发 · " + (data.trace_id || ""));
            } else {
                root.cmdError = data.message || "下发失败";
                root.toast(root.cmdError);
            }
        }, idemKey);
    }

    function loadCommand(id) {
        root.activeCommandId = id;
        root.cmdOutput = "";
        root.cmdStatus = "pending";
        root.cmdExitCode = -999;
        root.refreshCommand();
    }

    function refreshCommand() {
        if (root.activeCommandId === "")
            return;
        api("GET", "/api/v1/commands/" + encodeURIComponent(root.activeCommandId), null, function(code, data) {
            if (code !== 200 || !data.command)
                return;
            var c = data.command;
            root.cmdStatus = c.status || "";
            root.cmdOutput = c.output || "";
            root.cmdExitCode = (c.exit_code === null || c.exit_code === undefined) ? -999 : c.exit_code;
            if (root.cmdStatus === "succeeded" || root.cmdStatus === "failed" || root.cmdStatus === "canceled") {
                root.refreshCommands();
                root.refreshAudit();
            }
        });
    }

    function cancelActiveCommand() {
        if (root.activeCommandId === "")
            return;
        api("POST", "/api/v1/commands/" + encodeURIComponent(root.activeCommandId) + "/cancel", {},
            function(code, data) {
                if (code === 200) {
                    root.toast("已请求取消命令");
                    root.refreshCommand();
                } else {
                    root.toast(data.message || "取消失败");
                }
            });
    }

    function loadPolicies() {
        api("GET", "/api/v1/policies", null, function(code, data) {
            if (code !== 200)
                return;
            root.policies = data;
            if (data.global) {
                root.policyText = JSON.stringify(data.global.config, null, 2);
                root.policyVersion = data.global.version;
                root.policyBaseVersion = data.global.version;
                root.policyStatus = "已加载 v" + data.global.version;
            }
        });
    }

    function savePolicy() {
        var cfg;
        try {
            cfg = JSON.parse(root.policyText);
        } catch (e) {
            root.policyStatus = "JSON 解析失败：" + e.message;
            root.toast(root.policyStatus);
            return;
        }
        api("PUT", "/api/v1/policies/global/global", {
            base_version: root.policyBaseVersion,
            config: cfg
        }, function(code, data) {
            if (code === 200) {
                root.policyVersion = data.version;
                root.policyBaseVersion = data.version;
                root.policyStatus = "已保存 v" + data.version + "，等待节点心跳同步";
                root.toast("策略已保存 v" + data.version);
                root.loadPolicies();
                root.refreshNodes();
            } else if (code === 409) {
                root.policyStatus = "版本冲突：" + (data.message || "请重新加载");
                root.toast("策略版本冲突，已重新加载");
                root.loadPolicies();
            } else {
                root.policyStatus = data.message || "保存失败";
                root.toast(root.policyStatus);
            }
        });
    }

    function verifyAudit() {
        api("GET", "/api/v1/audit-logs/verify", null, function(code, data) {
            if (code === 200 && data.ok) {
                root.auditVerifyOk = true;
                root.auditVerifyText = "校验通过 · " + data.count + " 条 · head " + (data.head_hash || "").substring(0, 12);
            } else {
                root.auditVerifyOk = false;
                root.auditVerifyText = code === 200 ? ("校验失败 · 断点 #" + data.broken_id) : (data.message || "校验失败");
            }
            root.toast(root.auditVerifyText);
        });
    }

    function ackAlert(id) {
        api("POST", "/api/v1/alerts/" + encodeURIComponent(id) + "/ack", {}, function(code, data) {
            if (code === 200) {
                root.toast("告警已知悉");
                root.refreshAlerts();
                root.refreshOverview();
            } else {
                root.toast(data.message || "操作失败");
            }
        });
    }

    function paintChart(ctx, w, h) {
        ctx.clearRect(0, 0, w, h);
        var left = 34;
        var top = 6;
        var right = 8;
        var bottom = 18;
        var pw = Math.max(1, w - left - right);
        var ph = Math.max(1, h - top - bottom);
        ctx.font = "10px sans-serif";
        ctx.fillStyle = "#8a97a5";
        ctx.strokeStyle = "#e3e8ee";
        ctx.lineWidth = 1;
        for (var i = 0; i <= 4; i++) {
            var gy = top + ph * i / 4;
            ctx.beginPath();
            ctx.moveTo(left, gy);
            ctx.lineTo(left + pw, gy);
            ctx.stroke();
            var label = (100 - i * 25) + "%";
            ctx.fillText(label, 2, gy + 3);
        }
        ctx.fillStyle = "#8a97a5";
        ctx.fillText("最近 60 个采样", left, h - 4);
        var data = root.metricsHistory || [];
        if (data.length < 2)
            return;
        drawSeries(ctx, left, top, pw, ph, data, "cpu_pct", "#1f5fa8");
        drawSeries(ctx, left, top, pw, ph, data, "mem_pct", "#a15c00");
    }

    function drawSeries(ctx, left, top, pw, ph, data, field, color) {
        ctx.strokeStyle = color;
        ctx.lineWidth = 2;
        ctx.beginPath();
        var n = data.length;
        for (var i = 0; i < n; i++) {
            var x = left + pw * i / (n - 1);
            var v = Math.max(0, Math.min(100, data[i][field] || 0));
            var y = top + ph - (v / 100) * ph;
            if (i === 0)
                ctx.moveTo(x, y);
            else
                ctx.lineTo(x, y);
        }
        ctx.stroke();
    }

    Timer {
        id: lightTimer
        interval: 1500
        repeat: true
        running: root.loggedIn
        onTriggered: {
            root.refreshOverview();
            root.refreshNodes();
            root.refreshAlerts();
        }
    }

    Timer {
        id: heavyTimer
        interval: 3000
        repeat: true
        running: root.loggedIn
        onTriggered: {
            root.refreshAudit();
            root.loadPolicies();
            root.refreshCommands();
            root.refreshConfigs();
            root.refreshEnrollTokens();
            root.refreshUsers();
        }
    }

    Timer {
        id: detailTimer
        interval: 1000
        repeat: true
        running: root.loggedIn && root.selectedNodeId !== ""
        onTriggered: root.refreshSelectedNode()
    }

    Timer {
        id: cmdTimer
        interval: 450
        repeat: true
        running: root.loggedIn && root.activeCommandId !== "" &&
                 (root.cmdStatus === "pending" || root.cmdStatus === "running")
        onTriggered: root.refreshCommand()
    }

    Timer {
        id: toastTimer
        interval: 2600
        onTriggered: root.showToast = false
    }

    Timer {
        id: smokeTimer
        interval: 1000
        repeat: true
        onTriggered: {
            root.smokeStep += 1;
            if (root.smokeStep === 1) {
                root.login();
            } else if (root.smokeStep === 2 && root.loggedIn) {
                if (root.nodes.length > 0)
                    root.selectNode(root.nodes[0].id);
                root.page = "nodes";
            } else if (root.smokeStep === 3 && root.loggedIn) {
                root.page = "commands";
                if (cmdNodeCombo.currentIndex < 0 && root.nodes.length > 0)
                    cmdNodeCombo.currentIndex = 0;
                if (root.nodes.length > 0 && cmdNodeCombo.currentIndex >= 0)
                    cmdShell.currentIndex = root.nodes[cmdNodeCombo.currentIndex].type === "workstation" ? 1 : 0;
                cmdInput.text = "uname -a";
                root.runCommand();
            } else if (root.smokeStep === 4 && root.loggedIn) {
                root.page = "policies";
                root.loadPolicies();
            } else if (root.smokeStep === 5 && root.loggedIn) {
                root.page = "audit";
                root.refreshAudit();
                root.verifyAudit();
            } else if (root.smokeStep === 6 && root.loggedIn) {
                root.page = "alerts";
                root.refreshAlerts();
            } else if (root.smokeStep === 7 && root.loggedIn) {
                root.page = "enroll";
                root.refreshEnrollTokens();
            } else if (root.smokeStep === 8 && root.loggedIn) {
                root.page = "configs";
                root.refreshConfigs();
            } else if (root.smokeStep === 9 && root.loggedIn) {
                root.page = "users";
                root.refreshUsers();
            } else if (root.smokeStep === 10) {
                smokeTimer.stop();
                root.page = "overview";
            }
        }
    }

    // ===================== 登录页 =====================
    Rectangle {
        anchors.fill: parent
        visible: !root.loggedIn
        color: theme.bg

        Rectangle {
            width: 400
            height: 360
            anchors.centerIn: parent
            color: theme.surface
            border.color: theme.line
            border.width: 1

            Rectangle {
                width: parent.width
                height: 36
                color: "#1f2933"
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 14
                    anchors.verticalCenter: parent.verticalCenter
                    text: "HWM 主机与工作机管理端"
                    color: "#eef3f8"
                    font.pixelSize: 12
                    font.bold: true
                }
                Text {
                    anchors.right: parent.right
                    anchors.rightMargin: 14
                    anchors.verticalCenter: parent.verticalCenter
                    text: "本地演示"
                    color: "#9fb0c0"
                    font.pixelSize: 11
                }
            }

            Column {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.topMargin: 36
                anchors.leftMargin: 28
                anchors.rightMargin: 28
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 0
                spacing: 8

                Item { height: 14 }
                Text { text: "登录"; color: theme.text; font.pixelSize: 16; font.bold: true }
                Text { text: "使用管理端账号登录本地演示服务"; color: theme.textDim; font.pixelSize: 12 }
                Item { height: 8 }

                Text { text: "账号"; color: theme.textDim; font.pixelSize: 12 }
                HwmField {
                    id: loginUser
                    width: parent.width
                    text: "admin"
                    onAccepted: loginPass.forceActiveFocus()
                }
                Text { text: "口令"; color: theme.textDim; font.pixelSize: 12 }
                HwmField {
                    id: loginPass
                    width: parent.width
                    text: "admin123"
                    echoMode: TextInput.Password
                    onAccepted: root.login()
                }
                Text {
                    text: root.loginError
                    visible: root.loginError.length > 0
                    color: theme.danger
                    font.pixelSize: 12
                }
                Item { height: 4 }
                HwmButton {
                    width: parent.width
                    height: 32
                    text: "登录"
                    primary: true
                    onClicked: root.login()
                }
                Item { height: 8 }
                Rectangle { width: parent.width; height: 1; color: theme.lineSoft }
                Text {
                    width: parent.width
                    text: "演示账号：admin / admin123（只读：viewer / viewer123）"
                    color: theme.textMuted
                    font.pixelSize: 11
                    wrapMode: Text.Wrap
                }
            }
        }
    }

    // ===================== 主界面 =====================
    Column {
        anchors.fill: parent
        visible: root.loggedIn

        // 顶栏
        Rectangle {
            width: parent.width
            height: 40
            color: "#1f2933"

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 14
                anchors.rightMargin: 10
                spacing: 10

                Text { text: "HWM 主机与工作机管理端"; color: "#eef3f8"; font.pixelSize: 13; font.bold: true }
                Rectangle { width: 1; height: 14; color: "#465666" }
                Text { text: "本地演示"; color: "#9fb0c0"; font.pixelSize: 11 }
                Item { Layout.fillWidth: true }
                Text {
                    text: "在线 " + (root.overview.nodes_online || 0) + " / " + (root.overview.nodes_total || 0)
                    color: "#c9d6e2"
                    font.pixelSize: 11
                }
                Text { text: "策略 v" + (root.policyVersion || 0); color: "#c9d6e2"; font.pixelSize: 11 }
                Rectangle { width: 1; height: 14; color: "#465666" }
                Text { text: root.userName + "（" + root.userRole + "）"; color: "#eef3f8"; font.pixelSize: 11 }
                HwmButton { text: "退出"; small: true; ghost: true; onDark: true; onClicked: root.logout() }
            }
        }

        // 主体：左侧导航 + 内容区
        Item {
            width: parent.width
            height: parent.height - 40 - 24

            Rectangle {
                width: 168
                height: parent.height
                color: theme.surfaceAlt
                border.color: theme.line
                border.width: 1

                Column {
                    anchors.fill: parent
                    spacing: 0

                    Item { width: parent.width; height: 12 }
                    Text {
                        x: 14
                        text: "功能"
                        color: theme.textMuted
                        font.pixelSize: 11
                    }
                    Item { width: 1; height: 6 }

                    Repeater {
                        model: [
                            { key: "overview", label: "运行总览" },
                            { key: "nodes", label: "节点管理" },
                            { key: "enroll", label: "节点纳管", adminOnly: true },
                            { key: "commands", label: "远程命令" },
                            { key: "configs", label: "配置下发" },
                            { key: "policies", label: "下行策略" },
                            { key: "audit", label: "审计日志" },
                            { key: "alerts", label: "告警中心" },
                            { key: "users", label: "用户管理", adminOnly: true }
                        ]
                        delegate: Rectangle {
                            width: parent.width
                            height: (!modelData.adminOnly || root.roleCode === "admin") ? 34 : 0
                            visible: !modelData.adminOnly || root.roleCode === "admin"
                            color: root.page === modelData.key ? theme.accentSoft
                                   : (navMouse.containsMouse ? "#edf1f5" : "transparent")

                            Rectangle {
                                width: 3
                                height: parent.height
                                anchors.left: parent.left
                                color: root.page === modelData.key ? theme.accent : "transparent"
                            }
                            Text {
                                text: modelData.label
                                color: root.page === modelData.key ? theme.accent : theme.text
                                font.pixelSize: 13
                                font.bold: root.page === modelData.key
                                anchors.left: parent.left
                                anchors.leftMargin: 16
                                anchors.verticalCenter: parent.verticalCenter
                            }
                            MouseArea {
                                id: navMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                onClicked: {
                                    root.page = modelData.key;
                                    if (modelData.key === "nodes" && root.selectedNodeId === "" && root.nodes.length > 0)
                                        root.selectNode(root.nodes[0].id);
                                    if (modelData.key === "audit")
                                        root.refreshAudit();
                                    if (modelData.key === "policies")
                                        root.loadPolicies();
                                    if (modelData.key === "alerts")
                                        root.refreshAlerts();
                                    if (modelData.key === "enroll")
                                        root.refreshEnrollTokens();
                                    if (modelData.key === "configs")
                                        root.refreshConfigs();
                                    if (modelData.key === "users")
                                        root.refreshUsers();
                                }
                            }
                        }
                    }

                }
                Text {
                    x: 14
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 10
                    text: "HWM 0.1.0-demo"
                    color: theme.textMuted
                    font.pixelSize: 10
                }
            }

            Item {
                x: 168
                width: parent.width - 168
                height: parent.height
                clip: true

                // ---------------- 总览 ----------------
                Item {
                    anchors.fill: parent
                    visible: root.page === "overview"

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 12
                        spacing: 10

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 28
                            spacing: 10
                            Text { text: "运行总览"; color: theme.text; font.pixelSize: 15; font.bold: true }
                            Text { text: "节点状态、告警与最近操作"; color: theme.textDim; font.pixelSize: 12 }
                            Item { Layout.fillWidth: true }
                            Text { text: "自动刷新 1.5s"; color: theme.textMuted; font.pixelSize: 11 }
                            HwmButton { text: "刷新"; small: true; onClicked: root.refreshAll() }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 60
                            color: theme.surface
                            border.color: theme.line
                            border.width: 1

                            Row {
                                anchors.fill: parent
                                spacing: 0
                                Repeater {
                                    model: [
                                        { label: "节点总数", value: String(root.overview.nodes_total || 0), color: theme.text },
                                        { label: "在线节点", value: String(root.overview.nodes_online || 0), color: theme.success },
                                        { label: "离线节点", value: String(root.overview.nodes_offline || 0), color: theme.warning },
                                        { label: "活跃告警", value: String(root.overview.alerts_firing || 0), color: theme.danger }
                                    ]
                                    delegate: Item {
                                        width: parent.width / 4
                                        height: parent.height
                                        Column {
                                            anchors.left: parent.left
                                            anchors.leftMargin: 16
                                            anchors.verticalCenter: parent.verticalCenter
                                            spacing: 2
                                            Text { text: modelData.label; color: theme.textDim; font.pixelSize: 11 }
                                            Text {
                                                text: modelData.value
                                                color: modelData.color
                                                font.pixelSize: 20
                                                font.bold: true
                                                font.family: theme.fontMono
                                            }
                                        }
                                        Rectangle {
                                            width: 1
                                            height: parent.height
                                            anchors.right: parent.right
                                            color: theme.lineSoft
                                        }
                                    }
                                }
                            }
                        }

                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true

                            Rectangle {
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                anchors.right: overviewRightPanel.left
                                anchors.rightMargin: 10
                                color: theme.surface
                                border.color: theme.line
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    spacing: 0

                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 30
                                        color: theme.surfaceAlt
                                        border.color: theme.lineSoft
                                        border.width: 1
                                        Text {
                                            anchors.left: parent.left
                                            anchors.leftMargin: 10
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "节点状态"
                                            color: theme.text
                                            font.pixelSize: 12
                                            font.bold: true
                                        }
                                    }

                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 26
                                        color: theme.surfaceAlt
                                        Row {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            spacing: 0
                                            Text { width: 52; text: "状态"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 100; text: "节点"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 130; text: "类型 / 分组"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 56; text: "CPU"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 56; text: "内存"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 56; text: "磁盘"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { text: "最近心跳"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.line }
                                    }

                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        model: root.nodes
                                        delegate: Rectangle {
                                            width: ListView.view.width
                                            height: 32
                                            color: index % 2 === 0 ? theme.surface : "#fafbfc"
                                            Row {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                spacing: 0
                                                Text {
                                                    width: 52
                                                    text: root.nodeStateText(modelData.status)
                                                    color: root.nodeStateColor(modelData.status)
                                                    font.pixelSize: 11
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    width: 100
                                                    text: modelData.name
                                                    color: theme.text
                                                    font.pixelSize: 12
                                                    elide: Text.ElideRight
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    width: 130
                                                    text: (modelData.type === "workstation" ? "工作机" : "主机") + " · " + (modelData.group_name || "")
                                                    color: theme.textDim
                                                    font.pixelSize: 11
                                                    elide: Text.ElideRight
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    width: 56
                                                    text: (modelData.cpu_pct || 0).toFixed(0) + "%"
                                                    color: theme.text
                                                    font.pixelSize: 11
                                                    font.family: theme.fontMono
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    width: 56
                                                    text: (modelData.mem_pct || 0).toFixed(0) + "%"
                                                    color: theme.text
                                                    font.pixelSize: 11
                                                    font.family: theme.fontMono
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    width: 56
                                                    text: (modelData.disk_pct || 0).toFixed(0) + "%"
                                                    color: theme.text
                                                    font.pixelSize: 11
                                                    font.family: theme.fontMono
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    text: modelData.status === "online" ? root.fmtAgo(modelData.last_seen) : "—"
                                                    color: theme.textDim
                                                    font.pixelSize: 11
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                            MouseArea {
                                                anchors.fill: parent
                                                onClicked: {
                                                    root.selectNode(modelData.id);
                                                    root.page = "nodes";
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            ColumnLayout {
                                id: overviewRightPanel
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: 330
                                spacing: 10

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 190
                                    color: theme.surface
                                    border.color: theme.line
                                    border.width: 1

                                    ColumnLayout {
                                        anchors.fill: parent
                                        spacing: 0
                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 30
                                            color: theme.surfaceAlt
                                            border.color: theme.lineSoft
                                            border.width: 1
                                            Text {
                                                anchors.left: parent.left
                                                anchors.leftMargin: 10
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: "活跃告警"
                                                color: theme.text
                                                font.pixelSize: 12
                                                font.bold: true
                                            }
                                        }
                                        Text {
                                            visible: (root.overview.firing_alerts || []).length === 0
                                            Layout.fillWidth: true
                                            Layout.topMargin: 14
                                            horizontalAlignment: Text.AlignHCenter
                                            text: "无活跃告警"
                                            color: theme.textMuted
                                            font.pixelSize: 12
                                        }
                                        ListView {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            clip: true
                                            model: root.overview.firing_alerts || []
                                            delegate: Rectangle {
                                                width: ListView.view.width
                                                height: 40
                                                color: theme.surface
                                                Column {
                                                    anchors.left: parent.left
                                                    anchors.leftMargin: 10
                                                    anchors.right: parent.right
                                                    anchors.rightMargin: 10
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    spacing: 2
                                                    Text {
                                                        text: modelData.title
                                                        color: theme.text
                                                        font.pixelSize: 11
                                                        elide: Text.ElideRight
                                                        width: parent.width
                                                    }
                                                    Text {
                                                        text: (modelData.node_name || modelData.node_id) + " · " + root.fmtTime(modelData.created_at)
                                                        color: theme.textDim
                                                        font.pixelSize: 10
                                                    }
                                                }
                                                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                            }
                                        }
                                    }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    color: theme.surface
                                    border.color: theme.line
                                    border.width: 1

                                    ColumnLayout {
                                        anchors.fill: parent
                                        spacing: 0
                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 30
                                            color: theme.surfaceAlt
                                            border.color: theme.lineSoft
                                            border.width: 1
                                            Text {
                                                anchors.left: parent.left
                                                anchors.leftMargin: 10
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: "最近审计"
                                                color: theme.text
                                                font.pixelSize: 12
                                                font.bold: true
                                            }
                                        }
                                        ListView {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            clip: true
                                            model: root.overview.recent_audit || []
                                            delegate: Rectangle {
                                                width: ListView.view.width
                                                height: 28
                                                color: index % 2 === 0 ? theme.surface : "#fafbfc"
                                                Row {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: 10
                                                    spacing: 6
                                                    Text { width: 54; text: root.fmtTime(modelData.ts); color: theme.textDim; font.pixelSize: 10; font.family: theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { width: 72; text: modelData.actor; color: theme.text; font.pixelSize: 10; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { text: modelData.action; color: theme.textDim; font.pixelSize: 10; elide: Text.ElideRight; width: parent.width - 190; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { text: root.resultLabel(modelData.result); color: root.resultOk(modelData.result) ? theme.success : theme.danger; font.pixelSize: 10; anchors.verticalCenter: parent.verticalCenter }
                                                }
                                                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // ---------------- 节点 ----------------
                Item {
                    anchors.fill: parent
                    visible: root.page === "nodes"

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 12
                        spacing: 10

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 28
                            spacing: 10
                            Text { text: "节点管理"; color: theme.text; font.pixelSize: 15; font.bold: true }
                            Text { text: "节点指标、进程快照与服务状态"; color: theme.textDim; font.pixelSize: 12 }
                            Item { Layout.fillWidth: true }
                            Text {
                                text: "节点 " + root.nodes.length + " · 在线 " + (root.overview.nodes_online || 0)
                                color: theme.textDim
                                font.pixelSize: 11
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            spacing: 10

                            Rectangle {
                                Layout.preferredWidth: 252
                                Layout.fillHeight: true
                                color: theme.surface
                                border.color: theme.line
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    spacing: 0
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 30
                                        color: theme.surfaceAlt
                                        border.color: theme.lineSoft
                                        border.width: 1
                                        Text {
                                            anchors.left: parent.left
                                            anchors.leftMargin: 10
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "节点列表"
                                            color: theme.text
                                            font.pixelSize: 12
                                            font.bold: true
                                        }
                                    }
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 24
                                        color: theme.surfaceAlt
                                        Row {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            spacing: 0
                                            Text { width: 44; text: "状态"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 130; text: "节点"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { text: "CPU"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.line }
                                    }
                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        model: root.nodes
                                        delegate: Rectangle {
                                            width: ListView.view.width
                                            height: 34
                                            color: root.selectedNodeId === modelData.id ? theme.accentSoft
                                                   : (index % 2 === 0 ? theme.surface : "#fafbfc")
                                            Rectangle {
                                                width: 2
                                                height: parent.height
                                                anchors.left: parent.left
                                                color: root.selectedNodeId === modelData.id ? theme.accent : "transparent"
                                            }
                                            Row {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                spacing: 0
                                                Text {
                                                    width: 44
                                                    text: root.nodeStateText(modelData.status)
                                                    color: root.nodeStateColor(modelData.status)
                                                    font.pixelSize: 11
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    width: 130
                                                    text: modelData.name
                                                    color: theme.text
                                                    font.pixelSize: 12
                                                    elide: Text.ElideRight
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    text: (modelData.cpu_pct || 0).toFixed(0) + "%"
                                                    color: theme.textDim
                                                    font.pixelSize: 11
                                                    font.family: theme.fontMono
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                            MouseArea {
                                                anchors.fill: parent
                                                onClicked: root.selectNode(modelData.id)
                                            }
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                color: theme.surface
                                border.color: theme.line
                                border.width: 1

                                Item {
                                    anchors.fill: parent
                                    visible: root.selectedNode !== null

                                    ColumnLayout {
                                        anchors.fill: parent
                                        spacing: 0

                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 42
                                            color: theme.surface
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.line }
                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 12
                                                anchors.rightMargin: 12
                                                spacing: 10
                                                Text {
                                                    text: root.selectedNode ? root.selectedNode.name : ""
                                                    color: theme.text
                                                    font.pixelSize: 14
                                                    font.bold: true
                                                }
                                                Text {
                                                    text: root.selectedNode ? root.nodeStateText(root.selectedNode.status) : ""
                                                    color: root.selectedNode ? root.nodeStateColor(root.selectedNode.status) : theme.textDim
                                                    font.pixelSize: 11
                                                }
                                                Text {
                                                    text: root.selectedNode ? ((root.selectedNode.type === "workstation" ? "工作机" : "主机") +
                                                          " · " + (root.selectedNode.group_name || "") + " · " + (root.selectedNode.labels || "")) : ""
                                                    color: theme.textDim
                                                    font.pixelSize: 11
                                                    elide: Text.ElideRight
                                                    Layout.fillWidth: true
                                                }
                                                Text {
                                                    text: root.selectedNode ? (root.selectedNode.policy_synced
                                                          ? "策略 v" + root.selectedNode.policy_version + " 已同步"
                                                          : "策略 v" + root.selectedNode.policy_version + " 待同步") : ""
                                                    color: root.selectedNode && root.selectedNode.policy_synced ? theme.success : theme.warning
                                                    font.pixelSize: 11
                                                }
                                                HwmButton {
                                                    text: "执行命令"
                                                    small: true
                                                    primary: true
                                                    onClicked: root.openCommandForNode(root.selectedNodeId)
                                                }
                                            }
                                        }

                                        Item {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 54
                                            Row {
                                                anchors.fill: parent
                                                spacing: 0
                                                Repeater {
                                                    model: [
                                                        { label: "CPU", value: root.detailCpu.toFixed(1) + "%" },
                                                        { label: "内存", value: root.detailMem.toFixed(1) + "%" },
                                                        { label: "磁盘", value: root.detailDisk.toFixed(1) + "%" },
                                                        { label: "负载", value: root.detailLoad.toFixed(2) },
                                                        { label: "下行", value: (root.detailRx / 1024).toFixed(0) + " KB/s" },
                                                        { label: "上行", value: (root.detailTx / 1024).toFixed(0) + " KB/s" }
                                                    ]
                                                    delegate: Item {
                                                        width: parent.width / 6
                                                        height: parent.height
                                                        Column {
                                                            anchors.left: parent.left
                                                            anchors.leftMargin: 12
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            spacing: 2
                                                            Text { text: modelData.label; color: theme.textDim; font.pixelSize: 11 }
                                                            Text {
                                                                text: modelData.value
                                                                color: theme.text
                                                                font.pixelSize: 14
                                                                font.bold: true
                                                                font.family: theme.fontMono
                                                            }
                                                        }
                                                        Rectangle { width: 1; height: parent.height; anchors.right: parent.right; color: theme.lineSoft }
                                                    }
                                                }
                                            }
                                        }

                                        Item {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 168
                                            Text {
                                                x: 12
                                                y: 8
                                                text: "资源趋势"
                                                color: theme.textDim
                                                font.pixelSize: 11
                                            }
                                            Row {
                                                anchors.right: parent.right
                                                anchors.rightMargin: 12
                                                y: 8
                                                spacing: 12
                                                Rectangle { width: 14; height: 2; color: "#1f5fa8"; anchors.verticalCenter: parent.verticalCenter }
                                                Text { text: "CPU"; color: theme.textDim; font.pixelSize: 10 }
                                                Rectangle { width: 14; height: 2; color: "#a15c00"; anchors.verticalCenter: parent.verticalCenter }
                                                Text { text: "内存"; color: theme.textDim; font.pixelSize: 10 }
                                            }
                                            Canvas {
                                                id: chart
                                                anchors.fill: parent
                                                anchors.leftMargin: 12
                                                anchors.rightMargin: 12
                                                anchors.topMargin: 26
                                                anchors.bottomMargin: 6
                                                onPaint: root.paintChart(getContext("2d"), width, height)
                                            }
                                        }

                                        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: theme.line }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            spacing: 0

                                            Item {
                                                Layout.fillWidth: true
                                                Layout.fillHeight: true
                                                ColumnLayout {
                                                    anchors.fill: parent
                                                    spacing: 0
                                                    Rectangle {
                                                        Layout.fillWidth: true
                                                        Layout.preferredHeight: 26
                                                        color: theme.surfaceAlt
                                                        Text {
                                                            anchors.left: parent.left
                                                            anchors.leftMargin: 10
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            text: "进程快照（身份键：exe + cmdline）"
                                                            color: theme.textDim
                                                            font.pixelSize: 11
                                                        }
                                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                                    }
                                                    Row {
                                                        width: parent.width
                                                        height: 22
                                                        anchors.leftMargin: 10
                                                        spacing: 0
                                                        Text { width: 42; text: "PID"; color: theme.textDim; font.pixelSize: 10; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 100; text: "名称"; color: theme.textDim; font.pixelSize: 10; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 48; text: "CPU"; color: theme.textDim; font.pixelSize: 10; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 52; text: "内存"; color: theme.textDim; font.pixelSize: 10; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 60; text: "用户"; color: theme.textDim; font.pixelSize: 10; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: Math.max(60, parent.width - 390); text: "命令行"; color: theme.textDim; font.pixelSize: 10; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 52; text: "操作"; color: theme.textDim; font.pixelSize: 10; anchors.verticalCenter: parent.verticalCenter }
                                                    }
                                                    ListView {
                                                        Layout.fillWidth: true
                                                        Layout.fillHeight: true
                                                        clip: true
                                                        model: root.processes
                                                        delegate: Rectangle {
                                                            width: ListView.view.width
                                                            height: 24
                                                            color: index % 2 === 0 ? theme.surface : "#fafbfc"
                                                            Row {
                                                                anchors.fill: parent
                                                                anchors.leftMargin: 10
                                                                spacing: 0
                                                                Text { width: 42; text: modelData.pid; color: theme.textDim; font.pixelSize: 10; font.family: theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                                Text { width: 100; text: modelData.name; color: theme.text; font.pixelSize: 10; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                                Text { width: 48; text: (modelData.cpu_pct || 0).toFixed(1) + "%"; color: theme.text; font.pixelSize: 10; font.family: theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                                Text { width: 52; text: (modelData.mem_mb || 0).toFixed(0) + " MB"; color: theme.textDim; font.pixelSize: 10; font.family: theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                                Text { width: 60; text: modelData.user; color: theme.textDim; font.pixelSize: 10; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                                Text { width: Math.max(60, parent.width - 390); text: modelData.cmdline; color: theme.textDim; font.pixelSize: 10; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                                Item {
                                                                    width: 52
                                                                    height: 24
                                                                    anchors.verticalCenter: parent.verticalCenter
                                                                    HwmButton {
                                                                        text: root.confirmKillPid === modelData.pid ? "确认" : "结束"
                                                                        small: true
                                                                        danger: root.confirmKillPid === modelData.pid
                                                                        anchors.verticalCenter: parent.verticalCenter
                                                                        onClicked: root.killProcess(modelData.pid, modelData.name)
                                                                    }
                                                                }
                                                            }
                                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                                        }
                                                    }
                                                }
                                            }

                                            Rectangle { width: 1; height: parent.height; color: theme.line }

                                            Item {
                                                Layout.preferredWidth: 268
                                                Layout.fillHeight: true
                                                ColumnLayout {
                                                    anchors.fill: parent
                                                    spacing: 0
                                                    Rectangle {
                                                        Layout.fillWidth: true
                                                        Layout.preferredHeight: 26
                                                        color: theme.surfaceAlt
                                                        Text {
                                                            anchors.left: parent.left
                                                            anchors.leftMargin: 10
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            text: "服务 / 单元"
                                                            color: theme.textDim
                                                            font.pixelSize: 11
                                                        }
                                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                                    }
                                                    ListView {
                                                        Layout.fillWidth: true
                                                        Layout.fillHeight: true
                                                        clip: true
                                                        model: root.services
                                                        delegate: Rectangle {
                                                            width: ListView.view.width
                                                            height: 34
                                                            color: index % 2 === 0 ? theme.surface : "#fafbfc"
                                                            Row {
                                                                anchors.fill: parent
                                                                anchors.leftMargin: 10
                                                                anchors.rightMargin: 8
                                                                spacing: 6
                                                                Text {
                                                                    width: 92
                                                                    text: modelData.name
                                                                    color: theme.text
                                                                    font.pixelSize: 11
                                                                    elide: Text.ElideRight
                                                                    anchors.verticalCenter: parent.verticalCenter
                                                                }
                                                                Text {
                                                                    width: 44
                                                                    text: statusText(modelData.status)
                                                                    color: modelData.status === "running" ? theme.success
                                                                           : (modelData.status === "stopped" ? theme.danger : theme.warning)
                                                                    font.pixelSize: 11
                                                                    anchors.verticalCenter: parent.verticalCenter
                                                                }
                                                                HwmButton {
                                                                    text: "重启"
                                                                    small: true
                                                                    onClicked: root.serviceAction(modelData.name, "restart")
                                                                }
                                                                HwmButton {
                                                                    text: modelData.status === "running" ? "停止" : "启动"
                                                                    small: true
                                                                    onClicked: root.serviceAction(modelData.name, modelData.status === "running" ? "stop" : "start")
                                                                }
                                                            }
                                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                                Text {
                                    anchors.centerIn: parent
                                    visible: root.selectedNode === null
                                    text: "请从左侧选择节点"
                                    color: theme.textMuted
                                    font.pixelSize: 13
                                }
                            }
                        }
                    }
                }

                // ---------------- 节点纳管 ----------------
                Item {
                    anchors.fill: parent
                    visible: root.page === "enroll"

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 12
                        spacing: 10

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 28
                            spacing: 10
                            Text { text: "节点纳管"; color: theme.text; font.pixelSize: 15; font.bold: true }
                            Text { text: "一次性注册令牌 · 待审批节点 · 禁用 / 启用 / 删除"; color: theme.textDim; font.pixelSize: 12 }
                            Item { Layout.fillWidth: true }
                            HwmButton { text: "刷新"; small: true; onClicked: { root.refreshAll(); root.refreshEnrollTokens(); } }
                        }

                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true

                            Rectangle {
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                anchors.right: enrollRightPanel.left
                                anchors.rightMargin: 10
                                color: theme.surface
                                border.color: theme.line
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    spacing: 0
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 30
                                        color: theme.surfaceAlt
                                        border.color: theme.lineSoft
                                        border.width: 1
                                        Text {
                                            anchors.left: parent.left
                                            anchors.leftMargin: 10
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "节点（注册 / 审批 / 启停）"
                                            color: theme.text
                                            font.pixelSize: 12
                                            font.bold: true
                                        }
                                    }
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 26
                                        color: theme.surfaceAlt
                                        Row {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            spacing: 0
                                            Text { width: 54; text: "状态"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 110; text: "节点"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 76; text: "分组"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 56; text: "类型"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 64; text: "版本"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { text: "操作"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.line }
                                    }
                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        model: root.nodes
                                        delegate: Rectangle {
                                            width: ListView.view.width
                                            height: 34
                                            color: index % 2 === 0 ? theme.surface : "#fafbfc"
                                            Row {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                spacing: 0
                                                Text {
                                                    width: 54
                                                    text: root.nodeStateText(modelData.status)
                                                    color: root.nodeStateColor(modelData.status)
                                                    font.pixelSize: 11
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text { width: 110; text: modelData.name; color: theme.text; font.pixelSize: 11; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                Text { width: 76; text: modelData.group_name; color: theme.textDim; font.pixelSize: 11; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                Text { width: 56; text: modelData.type === "workstation" ? "工作机" : "主机"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                                Text { width: 64; text: modelData.agent_version || "—"; color: theme.textDim; font.pixelSize: 10; font.family: theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                Item {
                                                    width: 154
                                                    height: 30
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    Row {
                                                        spacing: 4
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        HwmButton { text: "批准"; small: true; primary: true; visible: modelData.status === "pending"; onClicked: root.nodeAction(modelData.id, "approve") }
                                                        HwmButton { text: "拒绝"; small: true; danger: true; visible: modelData.status === "pending"; onClicked: root.nodeAction(modelData.id, "reject") }
                                                        HwmButton { text: "禁用"; small: true; visible: modelData.status === "online" || modelData.status === "offline"; onClicked: root.nodeAction(modelData.id, "disable") }
                                                        HwmButton { text: "启用"; small: true; visible: modelData.status === "disabled"; onClicked: root.nodeAction(modelData.id, "enable") }
                                                        HwmButton { text: "删除"; small: true; danger: true; onClicked: root.nodeAction(modelData.id, "delete") }
                                                    }
                                                }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                        }
                                    }
                                }
                            }

                            ColumnLayout {
                                id: enrollRightPanel
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: 360
                                spacing: 10

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 246
                                    color: theme.surface
                                    border.color: theme.line
                                    border.width: 1

                                    ColumnLayout {
                                        anchors.fill: parent
                                        anchors.margins: 12
                                        spacing: 8
                                        Text { text: "生成注册令牌"; color: theme.text; font.pixelSize: 12; font.bold: true }
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 8
                                            Text { text: "分组"; color: theme.textDim; font.pixelSize: 11 }
                                            HwmField { id: tokenGroup; text: "未分组"; Layout.fillWidth: true }
                                            Text { text: "类型"; color: theme.textDim; font.pixelSize: 11 }
                                            HwmCombo { id: tokenType; model: ["主机", "工作机"]; Layout.preferredWidth: 104 }
                                        }
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 8
                                            Text { text: "有效期(分)"; color: theme.textDim; font.pixelSize: 11 }
                                            HwmField { id: tokenTtl; text: "30"; Layout.preferredWidth: 56; validator: IntValidator { bottom: 1; top: 1440 } }
                                            Text { text: "审批"; color: theme.textDim; font.pixelSize: 11 }
                                            HwmCombo { id: tokenAuto; model: ["需要管理员审批", "注册后自动批准"]; Layout.fillWidth: true }
                                        }
                                        HwmButton { text: "生成令牌"; primary: true; onClicked: root.createEnrollToken() }
                                        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: theme.lineSoft }
                                        Text { text: "新令牌（仅显示一次）"; color: theme.textDim; font.pixelSize: 11 }
                                        HwmField {
                                            Layout.fillWidth: true
                                            text: root.newToken
                                            readOnly: true
                                            placeholderText: "生成后显示，复制到 Agent --token"
                                            font.family: theme.fontMono
                                            font.pixelSize: 11
                                        }
                                    }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    color: theme.surface
                                    border.color: theme.line
                                    border.width: 1

                                    ColumnLayout {
                                        anchors.fill: parent
                                        spacing: 0
                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 30
                                            color: theme.surfaceAlt
                                            border.color: theme.lineSoft
                                            border.width: 1
                                            Text {
                                                anchors.left: parent.left
                                                anchors.leftMargin: 10
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: "令牌记录"
                                                color: theme.text
                                                font.pixelSize: 12
                                                font.bold: true
                                            }
                                        }
                                        ListView {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            clip: true
                                            model: root.enrollTokens
                                            delegate: Rectangle {
                                                width: ListView.view.width
                                                height: 32
                                                color: index % 2 === 0 ? theme.surface : "#fafbfc"
                                                Row {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: 10
                                                    anchors.rightMargin: 8
                                                    spacing: 6
                                                    Text { width: 90; text: modelData.group_name; color: theme.text; font.pixelSize: 11; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { width: 48; text: modelData.node_type === "workstation" ? "工作机" : "主机"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                                    Text {
                                                        width: 52
                                                        text: root.tokenState(modelData)
                                                        color: root.tokenState(modelData) === "未使用" ? theme.success : theme.textDim
                                                        font.pixelSize: 11
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }
                                                    HwmButton {
                                                        text: "撤销"
                                                        small: true
                                                        visible: root.tokenState(modelData) === "未使用"
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        onClicked: root.revokeToken(modelData.id)
                                                    }
                                                }
                                                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // ---------------- 配置下发 ----------------
                Item {
                    anchors.fill: parent
                    visible: root.page === "configs"

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 12
                        spacing: 10

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 28
                            spacing: 10
                            Text { text: "配置下发"; color: theme.text; font.pixelSize: 15; font.bold: true }
                            Text { text: "文件级配置 · 允许根目录校验 · 多版本备份 · 漂移上报"; color: theme.textDim; font.pixelSize: 12 }
                            Item { Layout.fillWidth: true }
                            Text { text: "配置记录 " + root.configs.length; color: theme.textDim; font.pixelSize: 11 }
                            HwmButton { text: "刷新"; small: true; onClicked: root.refreshConfigs() }
                        }

                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true

                            Rectangle {
                                id: cfgLeftPanel
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: 360
                                color: theme.surface
                                border.color: theme.line
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 12
                                    spacing: 8
                                    Text { text: "下发配置"; color: theme.text; font.pixelSize: 12; font.bold: true }
                                    Text { text: "目标节点"; color: theme.textDim; font.pixelSize: 11 }
                                    HwmCombo {
                                        id: cfgNodeCombo
                                        Layout.fillWidth: true
                                        model: root.nodes
                                        textRole: "name"
                                    }
                                    Text { text: "目标路径（绝对路径）"; color: theme.textDim; font.pixelSize: 11 }
                                    HwmField {
                                        id: cfgPath
                                        Layout.fillWidth: true
                                        placeholderText: "例如 D:\\hwm-agent-files\\app.conf"
                                        font.family: theme.fontMono
                                        font.pixelSize: 11
                                    }
                                    Text { text: "文件内容"; color: theme.textDim; font.pixelSize: 11 }
                                    TextArea {
                                        id: cfgContent
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        Layout.minimumWidth: 0
                                        implicitWidth: 0
                                        clip: true
                                        color: theme.text
                                        font.family: theme.fontMono
                                        font.pixelSize: 12
                                        wrapMode: TextEdit.NoWrap
                                        selectByMouse: true
                                        background: Rectangle {
                                            color: "#fbfcfd"
                                            border.color: theme.lineSoft
                                            border.width: 1
                                        }
                                    }
                                    HwmButton { text: "下发配置"; primary: true; onClicked: root.applyConfig() }
                                    Text {
                                        Layout.fillWidth: true
                                        text: "Agent 仅允许写入启动参数 --allowed-root 内的路径；替换前自动备份旧版本。"
                                        color: theme.textMuted
                                        font.pixelSize: 11
                                        wrapMode: Text.Wrap
                                    }
                                }
                            }

                            Rectangle {
                                anchors.left: cfgLeftPanel.right
                                anchors.leftMargin: 10
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                color: theme.surface
                                border.color: theme.line
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    spacing: 0
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 30
                                        color: theme.surfaceAlt
                                        border.color: theme.lineSoft
                                        border.width: 1
                                        Text {
                                            anchors.left: parent.left
                                            anchors.leftMargin: 10
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "配置清单"
                                            color: theme.text
                                            font.pixelSize: 12
                                            font.bold: true
                                        }
                                    }
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 26
                                        color: theme.surfaceAlt
                                        Row {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            spacing: 0
                                            Text { width: 110; text: "节点"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: Math.max(100, parent.width - 274); text: "路径"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 40; text: "版本"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 56; text: "状态"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 68; text: "更新时间"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.line }
                                    }
                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        model: root.configs
                                        delegate: Rectangle {
                                            width: ListView.view.width
                                            height: 30
                                            color: index % 2 === 0 ? theme.surface : "#fafbfc"
                                            Row {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                spacing: 0
                                                Text { width: 110; text: modelData.node_name || modelData.node_id; color: theme.text; font.pixelSize: 11; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                Text { width: Math.max(100, parent.width - 274); text: modelData.path; color: theme.textDim; font.pixelSize: 11; font.family: theme.fontMono; elide: Text.ElideMiddle; anchors.verticalCenter: parent.verticalCenter }
                                                Text { width: 40; text: "v" + (modelData.version || 0); color: theme.textDim; font.pixelSize: 10; font.family: theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                Text { width: 56; text: root.configStateText(modelData.status); color: root.configStateColor(modelData.status); font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                                Text { width: 68; text: root.fmtTime(modelData.updated_at); color: theme.textDim; font.pixelSize: 10; font.family: theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // ---------------- 命令 ----------------
                Item {
                    anchors.fill: parent
                    visible: root.page === "commands"

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 12
                        spacing: 10

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 28
                            spacing: 10
                            Text { text: "远程命令"; color: theme.text; font.pixelSize: 15; font.bold: true }
                            Text { text: "向在线节点下发命令并回显输出"; color: theme.textDim; font.pixelSize: 12 }
                            Item { Layout.fillWidth: true }
                            Text { text: "Idempotency-Key 防重 · 输出上限 2 MB"; color: theme.textMuted; font.pixelSize: 11 }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 78
                            color: theme.surface
                            border.color: theme.line
                            border.width: 1

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 12
                                spacing: 8

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8
                                    Text { text: "目标节点"; color: theme.textDim; font.pixelSize: 11 }
                                    HwmCombo {
                                        id: cmdNodeCombo
                                        model: root.nodes
                                        textRole: "name"
                                        Layout.preferredWidth: 170
                                    }
                                    Text { text: "Shell"; color: theme.textDim; font.pixelSize: 11 }
                                    HwmCombo {
                                        id: cmdShell
                                        model: ["bash", "cmd", "powershell"]
                                        Layout.preferredWidth: 96
                                    }
                                    Text { text: "超时(s)"; color: theme.textDim; font.pixelSize: 11 }
                                    HwmField {
                                        id: cmdTimeout
                                        text: "60"
                                        Layout.preferredWidth: 56
                                        validator: IntValidator { bottom: 1; top: 3600 }
                                    }
                                    Item { Layout.fillWidth: true }
                                    HwmButton {
                                        text: "执行"
                                        primary: true
                                        enabled: cmdInput.text.trim().length > 0
                                        onClicked: root.runCommand()
                                    }
                                    HwmButton {
                                        text: "取消"
                                        danger: true
                                        visible: root.activeCommandId !== "" && (root.cmdStatus === "pending" || root.cmdStatus === "running")
                                        onClicked: root.cancelActiveCommand()
                                    }
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8
                                    Text { text: "命令"; color: theme.textDim; font.pixelSize: 11 }
                                    HwmField {
                                        id: cmdInput
                                        Layout.fillWidth: true
                                        placeholderText: "例如：uname -a / hostname / systemctl status vision_service / whoami"
                                        font.family: theme.fontMono
                                        onAccepted: root.runCommand()
                                    }
                                    Text { text: root.cmdError; color: theme.danger; font.pixelSize: 11 }
                                }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            spacing: 10

                            Rectangle {
                                Layout.preferredWidth: 280
                                Layout.fillHeight: true
                                color: theme.surface
                                border.color: theme.line
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    spacing: 0
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 30
                                        color: theme.surfaceAlt
                                        border.color: theme.lineSoft
                                        border.width: 1
                                        Text {
                                            anchors.left: parent.left
                                            anchors.leftMargin: 10
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "最近命令"
                                            color: theme.text
                                            font.pixelSize: 12
                                            font.bold: true
                                        }
                                    }
                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        model: root.commands
                                        delegate: Rectangle {
                                            width: ListView.view.width
                                            height: 42
                                            color: root.activeCommandId === modelData.id ? theme.accentSoft
                                                   : (index % 2 === 0 ? theme.surface : "#fafbfc")
                                            Rectangle {
                                                width: 2
                                                height: parent.height
                                                anchors.left: parent.left
                                                color: root.activeCommandId === modelData.id ? theme.accent : "transparent"
                                            }
                                            Column {
                                                anchors.left: parent.left
                                                anchors.leftMargin: 10
                                                anchors.right: parent.right
                                                anchors.rightMargin: 8
                                                anchors.verticalCenter: parent.verticalCenter
                                                spacing: 2
                                                Text {
                                                    text: modelData.content
                                                    color: theme.text
                                                    font.pixelSize: 11
                                                    elide: Text.ElideRight
                                                    width: parent.width
                                                }
                                                Text {
                                                    text: statusText(modelData.status) + " · " + root.fmtTime(modelData.created_at)
                                                    color: modelData.status === "succeeded" ? theme.success
                                                           : (modelData.status === "failed" ? theme.danger : theme.textDim)
                                                    font.pixelSize: 10
                                                }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                            MouseArea {
                                                anchors.fill: parent
                                                onClicked: root.loadCommand(modelData.id)
                                            }
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                Layout.minimumWidth: 0
                                color: theme.surface
                                border.color: theme.line
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    spacing: 0
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 32
                                        color: theme.surfaceAlt
                                        border.color: theme.lineSoft
                                        border.width: 1
                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            anchors.rightMargin: 10
                                            spacing: 10
                                            Text { text: "执行输出"; color: theme.text; font.pixelSize: 12; font.bold: true }
                                            Text {
                                                text: root.activeCommandId === "" ? "未选择命令"
                                                      : (root.activeCommandId + " · " + statusText(root.cmdStatus) +
                                                         (root.cmdExitCode !== -999 ? " · exit " + root.cmdExitCode : ""))
                                                color: root.cmdStatus === "succeeded" ? theme.success
                                                       : (root.cmdStatus === "failed" ? theme.danger : theme.textDim)
                                                font.pixelSize: 11
                                                font.family: theme.fontMono
                                            }
                                            Item { Layout.fillWidth: true }
                                        }
                                    }
                                    Item {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        TextArea {
                                            id: cmdOutputArea
                                            anchors.fill: parent
                                            readOnly: true
                                            clip: true
                                            text: root.cmdOutput
                                            color: theme.terminalText
                                            font.family: theme.fontMono
                                            font.pixelSize: 12
                                            wrapMode: TextEdit.NoWrap
                                            selectByMouse: true
                                            background: Rectangle { color: theme.terminalBg }
                                        }
                                        Text {
                                            visible: root.cmdOutput.length === 0
                                            anchors.left: parent.left
                                            anchors.top: parent.top
                                            anchors.margins: 12
                                            text: root.activeCommandId === "" ? "在上方输入命令，或从左侧选择历史命令" : "等待输出…"
                                            color: theme.terminalDim
                                            font.pixelSize: 12
                                            font.family: theme.fontMono
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // ---------------- 策略 ----------------
                Item {
                    anchors.fill: parent
                    visible: root.page === "policies"

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 12
                        spacing: 10

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 28
                            spacing: 10
                            Text { text: "下行策略"; color: theme.text; font.pixelSize: 15; font.bold: true }
                            Text { text: "三级合并 · schema v1 · base_version 乐观锁 · 心跳同步并回报哈希"; color: theme.textDim; font.pixelSize: 12 }
                            Item { Layout.fillWidth: true }
                            Text { text: "策略 v" + (root.policyVersion || 0); color: theme.textDim; font.pixelSize: 11 }
                        }

                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true

                            ColumnLayout {
                                id: leftPolicyPanel
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: 300
                                spacing: 10

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    color: theme.surface
                                    border.color: theme.line
                                    border.width: 1

                                    ColumnLayout {
                                        anchors.fill: parent
                                        spacing: 0
                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 30
                                            color: theme.surfaceAlt
                                            border.color: theme.lineSoft
                                            border.width: 1
                                            Text {
                                                anchors.left: parent.left
                                                anchors.leftMargin: 10
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: "节点同步状态"
                                                color: theme.text
                                                font.pixelSize: 12
                                                font.bold: true
                                            }
                                        }
                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 24
                                            color: theme.surfaceAlt
                                            Row {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                spacing: 0
                                                Text { width: 130; text: "节点"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                                Text { width: 44; text: "版本"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                                Text { text: "状态"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.line }
                                        }
                                        ListView {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            clip: true
                                            model: root.nodes
                                            delegate: Rectangle {
                                                width: ListView.view.width
                                                height: 30
                                                color: index % 2 === 0 ? theme.surface : "#fafbfc"
                                                Row {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: 10
                                                    spacing: 0
                                                    Text { width: 130; text: modelData.name; color: theme.text; font.pixelSize: 11; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { width: 44; text: "v" + (modelData.policy_version || 0); color: theme.textDim; font.pixelSize: 11; font.family: theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                    Text {
                                                        text: modelData.policy_synced ? "已同步"
                                                              : (modelData.status === "online" ? "待同步" : "离线")
                                                        color: modelData.policy_synced ? theme.success
                                                               : (modelData.status === "online" ? theme.warning : theme.textMuted)
                                                        font.pixelSize: 11
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }
                                                }
                                                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                            }
                                        }
                                    }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 164
                                    color: theme.surface
                                    border.color: theme.line
                                    border.width: 1

                                    ColumnLayout {
                                        anchors.fill: parent
                                        spacing: 0
                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 30
                                            color: theme.surfaceAlt
                                            border.color: theme.lineSoft
                                            border.width: 1
                                            Text {
                                                anchors.left: parent.left
                                                anchors.leftMargin: 10
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: "版本记录"
                                                color: theme.text
                                                font.pixelSize: 12
                                                font.bold: true
                                            }
                                        }
                                        ListView {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            clip: true
                                            model: root.policies.versions || []
                                            delegate: Rectangle {
                                                width: ListView.view.width
                                                height: 24
                                                color: index % 2 === 0 ? theme.surface : "#fafbfc"
                                                Row {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: 10
                                                    spacing: 8
                                                    Text { text: "v" + modelData.version; color: theme.text; font.pixelSize: 10; font.family: theme.fontMono; width: 30; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { text: modelData.created_by; color: theme.textDim; font.pixelSize: 10; width: 70; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { text: root.fmtTime(modelData.created_at); color: theme.textDim; font.pixelSize: 10; font.family: theme.fontMono; width: 54; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { text: (modelData.sha256 || "").substring(0, 8); color: theme.textMuted; font.pixelSize: 9; font.family: theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                }
                                                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                            }
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                anchors.left: leftPolicyPanel.right
                                anchors.leftMargin: 10
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                color: theme.surface
                                border.color: theme.line
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    spacing: 0
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 34
                                        color: theme.surfaceAlt
                                        border.color: theme.lineSoft
                                        border.width: 1
                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            anchors.rightMargin: 8
                                            spacing: 8
                                            Text { text: "全局策略 JSON"; color: theme.text; font.pixelSize: 12; font.bold: true }
                                            Text {
                                                text: root.policyStatus
                                                color: (root.policyStatus.indexOf("失败") >= 0 || root.policyStatus.indexOf("冲突") >= 0) ? theme.danger : theme.textDim
                                                font.pixelSize: 11
                                            }
                                            Item { Layout.fillWidth: true }
                                            HwmButton { text: "重新加载"; small: true; onClicked: root.loadPolicies() }
                                            HwmButton { text: "保存策略"; small: true; primary: true; onClicked: root.savePolicy() }
                                        }
                                    }
                                    TextArea {
                                        id: policyArea
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        Layout.minimumWidth: 0
                                        implicitWidth: 0
                                        clip: true
                                        text: root.policyText
                                        color: theme.text
                                        font.family: theme.fontMono
                                        font.pixelSize: 12
                                        wrapMode: TextEdit.NoWrap
                                        selectByMouse: true
                                        onTextChanged: {
                                            if (root.policyText !== text)
                                                root.policyText = text;
                                        }
                                        background: Rectangle { color: "#fbfcfd" }
                                    }
                                    Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: theme.lineSoft }
                                    Text {
                                        Layout.fillWidth: true
                                        Layout.leftMargin: 10
                                        Layout.rightMargin: 10
                                        Layout.topMargin: 6
                                        Layout.bottomMargin: 6
                                        text: "硬约束：upgrade.signature_required 固定 true；configpush.allow_symlink_target 不可配置；downlink.enabled=false 时仍允许 PolicySync / 取消 / 紧急恢复。"
                                        color: theme.textMuted
                                        font.pixelSize: 11
                                        wrapMode: Text.Wrap
                                    }
                                }
                            }
                        }
                    }
                }

                // ---------------- 审计 ----------------
                Item {
                    anchors.fill: parent
                    visible: root.page === "audit"

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 12
                        spacing: 10

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 28
                            spacing: 10
                            Text { text: "审计日志"; color: theme.text; font.pixelSize: 15; font.bold: true }
                            Text { text: "哈希链校验 · 单写者串行 · 1 分钟签名锚点（Demo 简化）"; color: theme.textDim; font.pixelSize: 12 }
                            Item { Layout.fillWidth: true }
                            Text {
                                text: root.auditVerifyText
                                color: root.auditVerifyOk ? theme.success : theme.danger
                                font.pixelSize: 11
                            }
                            HwmButton { text: "校验审计链"; small: true; primary: true; onClicked: root.verifyAudit() }
                            HwmButton { text: "刷新"; small: true; onClicked: root.refreshAudit() }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            color: theme.surface
                            border.color: theme.line
                            border.width: 1

                            ColumnLayout {
                                anchors.fill: parent
                                spacing: 0
                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 26
                                    color: theme.surfaceAlt
                                    Row {
                                        anchors.fill: parent
                                        anchors.leftMargin: 10
                                        spacing: 0
                                        Text { width: 66; text: "时间"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 100; text: "操作者"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 138; text: "动作"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 170; text: "目标"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 56; text: "结果"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 180; text: "详情"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { text: "记录哈希"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                    }
                                    Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.line }
                                }
                                ListView {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    clip: true
                                    model: root.auditLogs
                                    delegate: Rectangle {
                                        width: ListView.view.width
                                        height: 26
                                        color: index % 2 === 0 ? theme.surface : "#fafbfc"
                                        Row {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            spacing: 0
                                            Text { width: 66; text: root.fmtTime(modelData.ts); color: theme.textDim; font.pixelSize: 10; font.family: theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 100; text: modelData.actor; color: theme.text; font.pixelSize: 10; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 138; text: modelData.action; color: theme.textDim; font.pixelSize: 10; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 170; text: modelData.target; color: theme.text; font.pixelSize: 10; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 56; text: root.resultLabel(modelData.result); color: root.resultOk(modelData.result) ? theme.success : theme.danger; font.pixelSize: 10; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 180; text: modelData.detail; color: theme.textDim; font.pixelSize: 10; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                            Text { text: (modelData.record_hash || "").substring(0, 12); color: theme.textMuted; font.pixelSize: 9; font.family: theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                    }
                                }
                            }
                        }
                    }
                }

                // ---------------- 用户管理 ----------------
                Item {
                    anchors.fill: parent
                    visible: root.page === "users"

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 12
                        spacing: 10

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 28
                            spacing: 10
                            Text { text: "用户管理"; color: theme.text; font.pixelSize: 15; font.bold: true }
                            Text { text: "账号、角色与启用状态（仅管理员可操作）"; color: theme.textDim; font.pixelSize: 12 }
                            Item { Layout.fillWidth: true }
                            HwmButton { text: "刷新"; small: true; onClicked: root.refreshUsers() }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 68
                            color: theme.surface
                            border.color: theme.line
                            border.width: 1

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 12
                                anchors.rightMargin: 12
                                spacing: 8
                                Text { text: "用户名"; color: theme.textDim; font.pixelSize: 11 }
                                HwmField { id: newUser; Layout.preferredWidth: 130; placeholderText: "新账号" }
                                Text { text: "口令"; color: theme.textDim; font.pixelSize: 11 }
                                HwmField { id: newPass; Layout.preferredWidth: 130; echoMode: TextInput.Password; placeholderText: "至少 8 位" }
                                Text { text: "角色"; color: theme.textDim; font.pixelSize: 11 }
                                HwmCombo { id: newRole; Layout.preferredWidth: 144; model: ["运维操作员", "只读观察员", "超级管理员"] }
                                HwmButton { text: "新增用户"; primary: true; onClicked: root.createUser() }
                                Item { Layout.fillWidth: true }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            color: theme.surface
                            border.color: theme.line
                            border.width: 1

                            ColumnLayout {
                                anchors.fill: parent
                                spacing: 0
                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 26
                                    color: theme.surfaceAlt
                                    Row {
                                        anchors.fill: parent
                                        anchors.leftMargin: 10
                                        spacing: 0
                                        Text { width: 130; text: "用户名"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 110; text: "角色"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 70; text: "状态"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 100; text: "最近登录"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { text: "操作"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                    }
                                    Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.line }
                                }
                                ListView {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    clip: true
                                    model: root.users
                                    delegate: Rectangle {
                                        width: ListView.view.width
                                        height: 34
                                        color: index % 2 === 0 ? theme.surface : "#fafbfc"
                                        Row {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            spacing: 0
                                            Text { width: 130; text: modelData.username; color: theme.text; font.pixelSize: 12; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 110; text: modelData.role_name || modelData.role; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                            Text {
                                                width: 70
                                                text: modelData.status === "active" ? "启用" : "禁用"
                                                color: modelData.status === "active" ? theme.success : theme.danger
                                                font.pixelSize: 11
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                            Text { width: 100; text: modelData.last_login ? root.fmtTime(modelData.last_login) : "—"; color: theme.textDim; font.pixelSize: 10; font.family: theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                            Item {
                                                width: 130
                                                height: 30
                                                anchors.verticalCenter: parent.verticalCenter
                                                Row {
                                                    spacing: 4
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    HwmButton {
                                                        text: modelData.status === "active" ? "禁用" : "启用"
                                                        small: true
                                                        onClicked: root.setUserStatus(modelData, modelData.status === "active" ? "disabled" : "active")
                                                    }
                                                    HwmButton {
                                                        text: "删除"
                                                        small: true
                                                        danger: true
                                                        onClicked: root.deleteUser(modelData)
                                                    }
                                                }
                                            }
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                    }
                                }
                            }
                        }
                    }
                }

                // ---------------- 告警 ----------------
                Item {
                    anchors.fill: parent
                    visible: root.page === "alerts"

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 12
                        spacing: 10

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 28
                            spacing: 10
                            Text { text: "告警中心"; color: theme.text; font.pixelSize: 15; font.bold: true }
                            Text { text: "阈值来自下行策略 alert.*；恢复后保留历史"; color: theme.textDim; font.pixelSize: 12 }
                            Item { Layout.fillWidth: true }
                            Text { text: "活跃 " + (root.overview.alerts_firing || 0); color: theme.danger; font.pixelSize: 11 }
                            HwmButton { text: "刷新"; small: true; onClicked: root.refreshAlerts() }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            color: theme.surface
                            border.color: theme.line
                            border.width: 1

                            ColumnLayout {
                                anchors.fill: parent
                                spacing: 0
                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 26
                                    color: theme.surfaceAlt
                                    Row {
                                        anchors.fill: parent
                                        anchors.leftMargin: 10
                                        spacing: 0
                                        Text { width: 56; text: "级别"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 120; text: "节点"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: Math.max(120, parent.width - 396); text: "内容"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 86; text: "触发时间"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 64; text: "状态"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 70; text: "操作"; color: theme.textDim; font.pixelSize: 11; anchors.verticalCenter: parent.verticalCenter }
                                    }
                                    Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.line }
                                }
                                ListView {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    clip: true
                                    model: root.alerts
                                    delegate: Rectangle {
                                        width: ListView.view.width
                                        height: 34
                                        color: index % 2 === 0 ? theme.surface : "#fafbfc"
                                        Row {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            spacing: 0
                                            Text {
                                                width: 56
                                                text: modelData.severity === "critical" ? "严重" : "警告"
                                                color: modelData.severity === "critical" ? theme.danger : theme.warning
                                                font.pixelSize: 11
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                            Text { width: 120; text: modelData.node_name || modelData.node_id; color: theme.text; font.pixelSize: 11; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                            Text { text: modelData.title; color: theme.text; font.pixelSize: 11; elide: Text.ElideRight; width: Math.max(120, parent.width - 396); anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 86; text: root.fmtTime(modelData.created_at); color: theme.textDim; font.pixelSize: 10; font.family: theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                            Text {
                                                width: 64
                                                text: modelData.status === "firing" ? "触发中"
                                                      : (modelData.status === "acked" ? "已知悉" : "已恢复")
                                                color: modelData.status === "firing" ? theme.danger : theme.textDim
                                                font.pixelSize: 11
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                            Item {
                                                width: 70
                                                height: 30
                                                anchors.verticalCenter: parent.verticalCenter
                                                HwmButton {
                                                    text: "知悉"
                                                    small: true
                                                    visible: modelData.status === "firing"
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    onClicked: root.ackAlert(modelData.id)
                                                }
                                            }
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: theme.lineSoft }
                                    }
                                }
                                Text {
                                    visible: root.alerts.length === 0
                                    Layout.fillWidth: true
                                    Layout.topMargin: 20
                                    horizontalAlignment: Text.AlignHCenter
                                    text: "暂无告警"
                                    color: theme.textMuted
                                    font.pixelSize: 12
                                }
                            }
                        }
                    }
                }
            }
        }

        // 状态栏
        Rectangle {
            width: parent.width
            height: 24
            color: theme.surfaceAlt
            border.color: theme.line
            border.width: 1
            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 10
                spacing: 10
                Text { text: "本地演示环境"; color: theme.textMuted; font.pixelSize: 11 }
                Rectangle { width: 1; height: 12; color: theme.line }
                Text { text: "服务端 " + demoApiBase; color: theme.textDim; font.pixelSize: 11 }
                Item { Layout.fillWidth: true }
                Text {
                    text: root.showToast ? root.toastText : ("策略 v" + (root.policyVersion || 0) + " · 自动刷新 1.5s")
                    color: root.showToast ? theme.accent : theme.textMuted
                    font.pixelSize: 11
                }
            }
        }
    }
}
