import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import QtQuick.Dialogs
import "js/ConfigUtils.js" as ConfigUtils
import "."

ApplicationWindow {
    id: root
    visible: true
    width: 1320
    height: 840
    minimumWidth: 1120
    minimumHeight: 720
    title: "HWM Windows 主机管理端"
    color: Theme.bg

    property string apiToken: typeof demoApiToken !== "undefined" ? demoApiToken : ""
    property string sessionToken: ""
    property var userPermissions: ({})
    property bool authRequired: false
    property string authError: ""
    property bool loggedIn: false
    property string page: "overview"

    property list<var> enrollTokens: []
    property string newToken: ""
    property bool cfgReady: false

    // UX-03/04/06/07 状态：持久结果与时间线、草稿暂存、右侧标签页、记录确认
    // 请求去重与失败退避 (INT-02/03)
    property var _pendingGets: ({})
    property int apiFailStreak: 0
    property int pollBackoffMs: 0

    property list<var> nodes: []
    property string selectedNodeId: ""
    property bool nodeSelected: false
    property string snName: ""
    property string snStatus: ""
    property string snMac: ""
    property bool snWolEnabled: false
    property list<var> programs: []
    property bool programsAutoReconcile: true
    property int programsIntervalSec: 10
    property list<var> powerEvents: []
    property string powerConfirmAction: ""
    property string powerFeedback: ""
    property string snType: ""
    property string snGroup: ""
    property string snLabels: ""
    property int snPolicyVersion: 0
    property bool snPolicySynced: false
    property list<var> metricsHistory: []
    property bool svcEditIsNew: true
    property string svcEditError: ""
    property real detailCpu: 0
    property real detailMem: 0
    property real detailDisk: 0
    property real detailRx: 0
    property real detailTx: 0
    property bool detailHasMetrics: false
    property int detailLastTs: 0

    property list<var> alerts: []
    property list<var> auditLogs: []
    property int ovNodesTotal: 0
    property int ovNodesOnline: 0
    property int ovNodesOffline: 0
    property int ovAlertsFiring: 0
    property list<var> ovFiringAlerts: []
    property list<var> ovRecentAudit: []

    property string auditVerifyText: ""
    property bool auditVerifyOk: false
    property string toastText: ""
    property bool showToast: false
    property bool networkDown: false
    property bool firstNodesLoaded: false
    property bool refreshFailed: false
    property string lastErrorText: ""
    property string userName: ""
    property string userRole: ""
    property string confirmTitle: ""
    property string confirmMessage: ""
    property string confirmOkText: "确认"
    property bool confirmDanger: true
    property var confirmCallback: null
    // 配置文件编辑页
    property list<var> configs: []
    property string configPath: ""
    property string configBaseSha: ""
    property string configMessage: ""
    property bool configMessageOk: true
    property bool configBusy: false
    property int configTaskId: 0
    property string configTaskKind: ""
    property int configTaskTries: 0
    property list<var> configVersions: []
    // 从本机上传挂载程序
    property string uploadFilePath: ""
    property string uploadFileUrl: ""
    property string uploadError: ""
    property bool uploadBusy: false
    property bool smokeMode: typeof demoSmokeMode !== "undefined" ? demoSmokeMode : false
    property int smokeStep: 0

    Component.onCompleted: {
        if (typeof themeSettings !== "undefined")
            Theme.dark = themeSettings.dark;
        root.cfgReady = true;
        root.checkAuth();
        if (smokeMode)
            smokeTimer.start();
    }

    function can(perm) {
        return !root.authRequired || root.userPermissions[perm] === true;
    }

    function navPerm(key) {
        if (key === "enroll") return "enroll.write";
        if (key === "programs") return "program.read";
        if (key === "configs") return "config.read";
        if (key === "audit") return "audit.read";
        return "node.read";
    }

    function checkAuth() {
        api("GET", "/api/v1/auth/me", {}, function(code, data) {
            if (code === 200) {
                root.authRequired = false;
                root.loggedIn = true;
                root.userPermissions = data.permissions || ({});
                root.userName = data.user && data.user.username ? data.user.username : "";
                root.userRole = data.user && data.user.role ? data.user.role : "";
                if (!root.can(root.navPerm(root.page)))
                    root.page = "overview";
                root.refreshAll();
            } else if (code === 401) {
                root.authRequired = true;
                root.loggedIn = false;
                root.userName = "";
                root.userRole = "";
                loginPopup.open();
            } else {
                root.loggedIn = true;
                root.refreshAll();
            }
        });
    }

    function doLogin() {
        root.authError = "";
        api("POST", "/api/v1/auth/login", {
            username: loginUser.text.trim(),
            password: loginPass.text
        }, function(code, data) {
            if (code === 200 && data.token) {
                root.sessionToken = data.token;
                root.userPermissions = data.permissions || ({});
                root.userName = data.user && data.user.username ? data.user.username : "";
                root.userRole = data.user && data.user.role ? data.user.role : "";
                root.authRequired = true;
                root.loggedIn = true;
                loginPopup.close();
                if (!root.can(root.navPerm(root.page)))
                    root.page = "overview";
                root.refreshAll();
            } else {
                root.authError = data.message || "登录失败";
            }
        });
    }

    function doLogout() {
        api("POST", "/api/v1/auth/logout", {}, function() {
            root.sessionToken = "";
            root.userPermissions = ({});
            root.userName = "";
            root.userRole = "";
            root.lastErrorText = "";
            root.nodes = [];
            root.firstNodesLoaded = false;
            root.refreshFailed = false;
            root.selectedNodeId = "";
            root.clearSelectedNode();
            root.loggedIn = false;
            root.authRequired = true;
            loginPopup.open();
        });
    }

    Shortcut {
        sequences: ["Ctrl+Shift+L"]
        onActivated: {
            if (root.authRequired)
                root.doLogout();
        }
    }

    function api(method, path, body, cb, idemKey, timeoutMs) {
        // GET 去重：同一路径上一请求尚未返回时跳过，避免慢网/卡顿时堆积请求 (INT-02/03)
        if (method === "GET") {
            if (root._pendingGets[path] === true)
                return;
            var pendingCopy = {};
            for (var pk in root._pendingGets)
                pendingCopy[pk] = root._pendingGets[pk];
            pendingCopy[path] = true;
            root._pendingGets = pendingCopy;
        }
        var xhr = new XMLHttpRequest();
        var settled = false;
        function releasePending() {
            if (method !== "GET")
                return;
            var copy = {};
            for (var k in root._pendingGets) {
                if (k !== path)
                    copy[k] = root._pendingGets[k];
            }
            root._pendingGets = copy;
        }
        function noteFailure(status) {
            if (status === 0 || status >= 500) {
                root.apiFailStreak = Math.min(root.apiFailStreak + 1, 6);
                root.pollBackoffMs = Math.min(30000, Math.floor(1500 * Math.pow(2, root.apiFailStreak)));
            } else {
                root.apiFailStreak = 0;
                if (root.pollBackoffMs !== 0)
                    root.pollBackoffMs = 0;
            }
        }
        function settle(status, parsed) {
            if (settled)
                return;
            settled = true;
            releasePending();
            noteFailure(status);
            if (method === "GET") {
                if (status === 200)
                    root.refreshFailed = false;
                else if (status !== 401)
                    root.refreshFailed = true;
            } else if (status >= 200 && status < 300) {
                root.lastErrorText = "";
            } else if (status >= 300 && parsed && parsed.message) {
                root.lastErrorText = String(parsed.message);
            }
            if (status === 0) {
                if (!root.networkDown) {
                    root.networkDown = true;
                    root.toast("服务端连接中断，正在自动重试…");
                }
            } else if (root.networkDown) {
                root.networkDown = false;
                root.toast("服务端连接已恢复");
            }
            if (cb)
                cb(status, parsed);
        }
        try {
            xhr.open(method, demoApiBase + path, true);
        } catch (e) {
            settle(0, { code: "BAD_REQUEST", message: "无法发起请求：" + e });
            return;
        }
        xhr.timeout = timeoutMs && timeoutMs > 0 ? timeoutMs : 15000;
        xhr.setRequestHeader("Content-Type", "application/json");
        var authToken = root.sessionToken.length > 0 ? root.sessionToken : root.apiToken;
        if (authToken.length > 0)
            xhr.setRequestHeader("Authorization", "Bearer " + authToken);
        if (idemKey && idemKey.length > 0)
            xhr.setRequestHeader("Idempotency-Key", idemKey);
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE || settled)
                return;
            var data = {};
            try {
                data = JSON.parse(xhr.responseText);
            } catch (e) {
                data = { code: "BAD_RESPONSE", message: xhr.responseText || (xhr.status === 0 ? "请求超时或网络不可达" : "响应解析失败") };
            }
            settle(xhr.status, data);
        };
        xhr.ontimeout = function() {
            settle(0, { code: "TIMEOUT", message: "请求超时，请检查网络或服务端状态" });
        };
        xhr.onerror = function() {
            settle(0, { code: "NETWORK_ERROR", message: "网络不可达" });
        };
        xhr.send(body ? JSON.stringify(body) : null);
    }

    function toast(msg) {
        root.toastText = msg;
        root.showToast = true;
        toastTimer.restart();
    }

    function roleText(role) {
        if (role === "admin") return "管理员";
        if (role === "operator") return "操作员";
        if (role === "viewer") return "观察员";
        return role || "";
    }

    function askConfirm(title, message, okText, danger, cb) {
        root.confirmTitle = title;
        root.confirmMessage = message;
        root.confirmOkText = okText || "确认";
        root.confirmDanger = danger !== false;
        root.confirmCallback = cb;
        confirmPopup.open();
    }

    function confirmNow() {
        var cb = root.confirmCallback;
        root.confirmCallback = null;
        confirmPopup.close();
        if (cb)
            cb();
    }

    function hasNum(v) {
        return v !== null && v !== undefined && v !== "" && !isNaN(Number(v));
    }

    function pctText(v) {
        return root.hasNum(v) ? Number(v).toFixed(0) + "%" : "—";
    }

    function fmtTime(ts) {
        if (!ts)
            return "-";
        var d = new Date(ts * 1000);
        function p(n) { return n < 10 ? "0" + n : "" + n; }
        return p(d.getHours()) + ":" + p(d.getMinutes()) + ":" + p(d.getSeconds());
    }

    function fmtAgo(ts) {
        if (!ts)
            return "-";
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
        return s || "-";
    }

    function resultLabel(r) {
        if (r === "ok" || r === "succeeded") return "成功";
        if (r === "failed") return "失败";
        if (r === "denied") return "拒绝";
        return r || "-";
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
        return s || "-";
    }

    function nodeStateColor(s) {
        if (s === "online") return Theme.success;
        if (s === "offline") return Theme.textDim;
        if (s === "pending") return Theme.warning;
        return Theme.danger;
    }

    function pageTitle(key) {
        var titles = {
            overview: "运行总览", nodes: "Windows 主机与电源", programs: "挂载程序",
            configs: "配置文件", enroll: "节点纳管", audit: "审计日志", alerts: "告警中心"
        };
        return titles[key] || "运行总览";
    }

    function configStatusText(c) {
        if (!c) return "-";
        var s = c.status || "";
        if (c.drift) return "配置漂移";
        if (s === "observed") return "仅读取";
        if (s === "applied") return "已应用";
        if (s === "pending") return "待下发";
        if (s === "failed") return "失败";
        if (s === "missing") return "文件缺失";
        if (s === "rolled_back") return "已回滚";
        return s || "-";
    }

    function configStatusColor(c) {
        if (!c) return Theme.textDim;
        if (c.drift) return Theme.warning;
        var s = c.status || "";
        if (s === "applied") return Theme.success;
        if (s === "pending") return Theme.accent;
        if (s === "failed" || s === "missing") return Theme.danger;
        return Theme.textDim;
    }

    function programsWithConfig() {
        var out = [];
        for (var i = 0; i < root.programs.length; i++) {
            var p = root.programs[i];
            if (p && p.config_path && String(p.config_path).length > 0)
                out.push(p);
        }
        return out;
    }

    function progCpuText(t) {
        if (!t || t.status !== "running" || !root.hasNum(t.cpu_pct))
            return "—";
        return Number(t.cpu_pct).toFixed(1) + "%";
    }

    function progMemText(t) {
        if (!t || t.status !== "running" || !root.hasNum(t.mem_mb))
            return "—";
        var mb = Number(t.mem_mb);
        if (mb >= 1024)
            return (mb / 1024).toFixed(1) + " GB";
        return mb.toFixed(mb >= 100 ? 0 : 1) + " MB";
    }

    function pctColor(v) {
        if (!root.hasNum(v))
            return Theme.textMuted;
        var n = Number(v);
        if (n >= 85)
            return Theme.danger;
        if (n >= 70)
            return Theme.warning;
        return Theme.text;
    }

    function tokenState(t) {
        if (t.revoked) return "已撤销";
        if (t.used_at) return "已使用";
        if ((t.expires_at || 0) < Date.now() / 1000) return "已过期";
        return "未使用";
    }


    // 本地信任模式：无角色体系，全部按最高权限处理

    function normalizePathText(p) {
        return ConfigUtils.normalizePathText(p);
    }

    // 持久化操作结果与时间线：失败详情完整保留，不再截断在 toast 中 (UX-03)

    // 未保存草稿检测与自动暂存/恢复 (UX-04)

    // 远程命令页节点选择辅助 (UX-01)

    function toggleTheme() {
        Theme.dark = !Theme.dark;
        if (typeof themeSettings !== "undefined")
            themeSettings.dark = Theme.dark;
    }

    function clearSelectedNode() {
        root.nodeSelected = false;
        root.snName = "";
        root.snStatus = "";
        root.snType = "";
        root.snGroup = "";
        root.snLabels = "";
        root.snPolicyVersion = 0;
        root.snPolicySynced = false;
        root.snMac = "";
        root.snWolEnabled = false;
        root.programs = [];
        root.powerFeedback = "";
        root.metricsHistory = [];
        root.detailHasMetrics = false;
        root.detailLastTs = 0;
        root.detailCpu = 0;
        root.detailMem = 0;
        root.detailDisk = 0;
        root.detailRx = 0;
        root.detailTx = 0;
    }

    function refreshAll() {
        refreshOverview();
        refreshNodes();
        refreshAlerts();
        refreshEnrollTokens();
        refreshPrograms();
        refreshPowerEvents();
    }

    function refreshOverview() {
        api("GET", "/api/v1/overview", null, function(code, data) {
            if (code === 200) {
                root.ovNodesTotal = data.nodes_total || 0;
                root.ovNodesOnline = data.nodes_online || 0;
                root.ovNodesOffline = data.nodes_offline || 0;
                root.ovAlertsFiring = data.alerts_firing || 0;
                root.ovFiringAlerts = data.firing_alerts || [];
                root.ovRecentAudit = data.recent_audit || [];
            }
        });
    }

    function refreshNodes() {
        api("GET", "/api/v1/nodes", null, function(code, data) {
            if (code === 200) {
                root.firstNodesLoaded = true;
                var list = data.nodes || [];
                for (var ni = 0; ni < list.length; ni++) {
                    var nst = root.statusText(list[ni].status);
                    list[ni].display_name = String(list[ni].name || list[ni].id) +
                        (nst && nst !== "-" ? "（" + nst + "）" : "");
                }
                root.nodes = list;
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
                        root.clearSelectedNode();
                    }
                }
                if (root.selectedNodeId !== "" && (root.page === "nodes" || root.page === "programs"))
                    root.refreshSelectedNode();
            }
        });
    }

    function refreshPrograms() {
        if (root.selectedNodeId === "")
            return;
        api("GET", "/api/v1/nodes/" + encodeURIComponent(root.selectedNodeId) + "/programs", null, function(code, data) {
            if (code === 200) {
                root.programs = data.manage || [];
                root.programsAutoReconcile = data.auto_reconcile !== false;
                root.programsIntervalSec = data.interval_sec || 10;
            }
        });
    }

    function refreshPowerEvents() {
        api("GET", "/api/v1/power-events?limit=30", null, function(code, data) {
            if (code === 200)
                root.powerEvents = data.events || [];
        });
    }

    function refreshAlerts() {
        api("GET", "/api/v1/alerts", null, function(code, data) {
            if (code === 200)
                root.alerts = data.alerts || [];
        });
    }

    // 统一节点默认选择：优先当前节点（需在线），否则首个在线节点，否则首个节点 (INT-10)
    function preferredOnlineNodeIndex(preferId) {
        if (root.nodes.length === 0)
            return -1;
        if (preferId && preferId !== "") {
            for (var i = 0; i < root.nodes.length; i++) {
                if (root.nodes[i].id === preferId) {
                    if (String(root.nodes[i].status || "") === "online")
                        return i;
                    return root.preferredOnlineNodeIndex("");
                }
            }
        }
        for (var k = 0; k < root.nodes.length; k++) {
            if (String(root.nodes[k].status || "") === "online")
                return k;
        }
        return 0;
    }

    // 按页面订阅轮询：避免全局每 1.5s/3s 拉取全部接口 (INT-02)
    function refreshLightForPage() {
        if (!root.loggedIn)
            return;
        root.refreshNodes();
        if (root.page === "overview") {
            root.refreshOverview();
            root.refreshAlerts();
        } else if (root.page === "alerts") {
            root.refreshAlerts();
        } else if (root.page === "nodes" || root.page === "programs") {
            root.refreshPowerEvents();
        }
    }

    function refreshHeavyForPage() {
        if (!root.loggedIn)
            return;
        if (root.page === "audit")
            root.refreshAudit();
        else if (root.page === "enroll")
            root.refreshEnrollTokens();
        else if (root.page === "programs")
            root.refreshPrograms();
        else if (root.page === "configs")
            root.refreshConfigs();
    }

    function onPageEntered() {
        if (!root.loggedIn)
            return;
        if (root.page === "overview") {
            root.refreshOverview();
            root.refreshNodes();
            root.refreshAlerts();
        } else if (root.page === "nodes") {
            root.refreshNodes();
            root.refreshPowerEvents();
        } else if (root.page === "programs") {
            root.refreshPrograms();
        } else if (root.page === "configs") {
            root.refreshConfigs();
            root.refreshPrograms();
        } else if (root.page === "audit") {
            root.refreshAudit();
        } else if (root.page === "alerts") {
            root.refreshAlerts();
        } else if (root.page === "enroll") {
            root.refreshEnrollTokens();
        }
    }

    function validateTextSyntax(text, fmt) {
        return ConfigUtils.validateTextSyntax(text, fmt);
    }

    function refreshEnrollTokens() {
        api("GET", "/api/v1/enrollment-tokens", null, function(code, data) {
            if (code === 200)
                root.enrollTokens = data.tokens || [];
        });
    }

    function nodeAction(id, action) {
        if (action === "delete") {
            var nodeName = id;
            for (var i = 0; i < root.nodes.length; i++) {
                if (root.nodes[i].id === id) {
                    nodeName = root.nodes[i].name || id;
                    break;
                }
            }
            root.askConfirm("删除节点",
                            "将永久删除节点「" + nodeName + "」及其监控记录与配置，此操作不可撤销，并写入审计日志。",
                            "确认删除", true,
                            function() { root.executeNodeAction(id, "delete"); });
            return;
        }
        root.executeNodeAction(id, action);
    }

    function executeNodeAction(id, action) {
        if (action === "delete") {
            api("DELETE", "/api/v1/nodes/" + encodeURIComponent(id), null, function(code, data) {
                if (code === 200) {
                    root.toast("节点已删除");
                    if (root.selectedNodeId === id) {
                        root.selectedNodeId = "";
                        root.clearSelectedNode();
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
        root.askConfirm("撤销注册令牌",
                        "撤销后该令牌立即失效，无法再用于主机注册。操作写入审计日志。",
                        "确认撤销", true,
                        function() { root.executeRevokeToken(id); });
    }

    function executeRevokeToken(id) {
        api("DELETE", "/api/v1/enrollment-tokens/" + encodeURIComponent(id), null, function(code, data) {
            if (code === 200) {
                root.toast("令牌已撤销");
                root.refreshEnrollTokens();
            } else {
                root.toast(data.message || "撤销失败");
            }
        });
    }

    function computeDiff(origText, curText) {
        return ConfigUtils.computeDiff(origText, curText);
    }

    function refreshAudit() {
        api("GET", "/api/v1/audit-logs?limit=100", null, function(code, data) {
            if (code === 200)
                root.auditLogs = data.logs || [];
        });
    }

    function selectNode(id) {
        var changed = root.selectedNodeId !== id;
        root.selectedNodeId = id;
        root.refreshSelectedNode();
        if (root.page === "configs" && changed) {
            root.resetConfigEditor();
            root.refreshConfigs();
        }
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
            root.nodeSelected = true;
            root.snName = node.name || "";
            root.snStatus = node.status || "";
            root.snType = node.type || "";
            root.snGroup = node.group_name || "";
            root.snLabels = node.labels || "";
            root.snPolicyVersion = node.policy_version || 0;
            root.snPolicySynced = node.policy_synced === true;
            root.snMac = node.mac || "";
            root.snWolEnabled = node.wol_enabled === true || node.wol_enabled === 1;
            root.metricsHistory = ms;
            root.programs = node.programs || [];
            root.programsAutoReconcile = node.programs_auto_reconcile !== false;
            root.programsIntervalSec = node.programs_interval_sec || 10;
            root.detailHasMetrics = last !== null;
            root.detailLastTs = last ? Number(last.ts || 0) : 0;
            root.detailCpu = root.detailHasMetrics && root.hasNum(last.cpu_pct) ? Number(last.cpu_pct) : 0;
            root.detailMem = root.detailHasMetrics && root.hasNum(last.mem_pct) ? Number(last.mem_pct) : 0;
            root.detailDisk = root.detailHasMetrics && root.hasNum(last.disk_pct) ? Number(last.disk_pct) : 0;
            root.detailRx = root.detailHasMetrics && root.hasNum(last.net_rx_bps) ? Number(last.net_rx_bps) : 0;
            root.detailTx = root.detailHasMetrics && root.hasNum(last.net_tx_bps) ? Number(last.net_tx_bps) : 0;
            if (macField)
                macField.text = root.snMac;
            if (wolCheck)
                wolCheck.checked = root.snWolEnabled;
        });
    }

    function programAction(name, action) {
        if (root.selectedNodeId === "" || !root.can("program.write"))
            return;
        api("POST", "/api/v1/nodes/" + encodeURIComponent(root.selectedNodeId) +
            "/programs/" + encodeURIComponent(name) + "/action", { action: action },
            function(code, data) {
                if (code === 202) {
                    root.toast("已下发：" + action + " " + name + " · " + (data.trace_id || ""));
                    root.refreshSelectedNode();
                } else {
                    root.toast(data.message || "挂载程序操作失败");
                }
            });
    }

    function programStateColor(t) {
        if (!t || t.status === "unknown")
            return Theme.textDim;
        return t.status === t.desired ? Theme.success : Theme.danger;
    }

    function programStateText(t) {
        if (!t || t.status === "unknown")
            return "未知";
        if (t.status === "running")
            return "运行中";
        if (t.status === "stopped")
            return "已停止";
        if (t.status === "failed")
            return "异常";
        return t.status;
    }

    function programDesiredText(d) {
        return d === "stopped" ? "期望停止" : "期望运行";
    }

    function reconcilePrograms() {
        if (root.selectedNodeId === "" || !root.can("program.write"))
            return;
        api("POST", "/api/v1/nodes/" + encodeURIComponent(root.selectedNodeId) + "/programs/reconcile", {},
            function(code, data) {
                if (code === 202) {
                    root.toast("已下发挂载程序巡检任务 #" + data.task_id);
                    root.refreshSelectedNode();
                } else {
                    root.toast(data.message || "巡检任务下发失败");
                }
            });
    }

    function openAddManagedProgram() {
        if (root.selectedNodeId === "" || !root.can("program.write"))
            return;
        root.svcEditIsNew = true;
        root.svcEditError = "";
        svcNameField.text = "";
        svcNameField.readOnly = false;
        svcLabelField.text = "";
        progExeField.text = "";
        progArgsField.text = "";
        progWorkDirField.text = "";
        progConfigField.text = "";
        svcDesiredCombo.currentIndex = 0;
        svcPolicyCombo.currentIndex = 0;
        svcAutoCombo.currentIndex = root.programsAutoReconcile ? 0 : 1;
        svcEditPopup.open();
        svcNameField.forceActiveFocus();
    }

    function openEditManagedProgram(t) {
        if (!root.can("program.write"))
            return;
        root.svcEditIsNew = false;
        root.svcEditError = "";
        svcNameField.text = t.name || "";
        svcNameField.readOnly = true;
        svcLabelField.text = t.label || "";
        progExeField.text = t.exe || "";
        progArgsField.text = t.args || "";
        progWorkDirField.text = t.work_dir || "";
        progConfigField.text = t.config_path || "";
        svcDesiredCombo.currentIndex = t.desired === "stopped" ? 1 : 0;
        svcPolicyCombo.currentIndex = t.restart_policy === "on-failure" ? 1 : (t.restart_policy === "never" ? 2 : 0);
        svcAutoCombo.currentIndex = root.programsAutoReconcile ? 0 : 1;
        svcEditPopup.open();
    }

    function managedProgramList(skipName) {
        var list = [];
        for (var i = 0; i < root.programs.length; i++) {
            var t = root.programs[i];
            if (skipName && t.name === skipName)
                continue;
            list.push({
                name: t.name,
                label: t.label || t.name,
                exe: t.exe || "",
                args: t.args || "",
                work_dir: t.work_dir || "",
                config_path: t.config_path || "",
                desired: t.desired,
                restart_policy: t.restart_policy
            });
        }
        return list;
    }

    function submitManagedPrograms(list, auto) {
        if (root.selectedNodeId === "")
            return;
        api("PUT", "/api/v1/nodes/" + encodeURIComponent(root.selectedNodeId) + "/programs", {
            auto_reconcile: auto,
            interval_sec: root.programsIntervalSec || 10,
            manage: list
        }, function(code, data) {
            if (code === 200) {
                svcEditPopup.close();
                root.toast("已更新当前主机的挂载程序清单");
                root.refreshSelectedNode();
            } else {
                root.svcEditError = data.message || "保存失败";
                root.toast(root.svcEditError);
            }
        });
    }

    function saveManagedProgram() {
        var name = String(svcNameField.text || "").trim();
        var exe = String(progExeField.text || "").trim();
        var workDir = String(progWorkDirField.text || "").trim();
        if (root.svcEditIsNew) {
            if (!/^[A-Za-z0-9_.@-]{1,64}$/.test(name)) {
                root.svcEditError = "程序标识只能包含字母、数字、点、下划线、@ 与连字符（最长 64）";
                return;
            }
            if (name === "hwm-agent" || name === "hwm-agent.exe") {
                root.svcEditError = "保护名单内的标识不可托管";
                return;
            }
            for (var i = 0; i < root.programs.length; i++) {
                if (root.programs[i].name === name) {
                    root.svcEditError = "该程序已在挂载清单中";
                    return;
                }
            }
        }
        if (!/^[A-Za-z]:\\.+\.exe$/i.test(exe)) {
            root.svcEditError = "程序路径必须是 Windows .exe 绝对路径，例如 C:\\HWM\\apps\\vision.exe";
            return;
        }
        if (workDir !== "" && !/^[A-Za-z]:\\/i.test(workDir)) {
            root.svcEditError = "工作目录必须是 Windows 绝对路径";
            return;
        }
        var configPath = String(progConfigField.text || "").trim();
        if (configPath !== "" && !/^[A-Za-z]:\\/i.test(configPath)) {
            root.svcEditError = "配置文件路径必须是 Windows 绝对路径";
            return;
        }
        var label = String(svcLabelField.text || "").trim();
        var item = {
            name: name,
            label: label.length > 0 ? label : name,
            exe: exe,
            args: String(progArgsField.text || "").trim(),
            work_dir: workDir,
            config_path: configPath,
            desired: svcDesiredCombo.currentIndex === 1 ? "stopped" : "running",
            restart_policy: svcPolicyCombo.currentIndex === 1 ? "on-failure"
                          : (svcPolicyCombo.currentIndex === 2 ? "never" : "always")
        };
        var list = root.managedProgramList(root.svcEditIsNew ? "" : name);
        list.push(item);
        root.submitManagedPrograms(list, svcAutoCombo.currentIndex === 0);
    }

    function removeManagedProgram(name) {
        if (root.selectedNodeId === "")
            return;
        root.submitManagedPrograms(root.managedProgramList(name), root.programsAutoReconcile);
    }

    // ---------- 配置文件读取 / 编辑 / 下发 / 回滚 ----------
    function resetConfigEditor() {
        root.configPath = "";
        root.configBaseSha = "";
        root.configMessage = "";
        root.configMessageOk = true;
        root.configBusy = false;
        root.configTaskId = 0;
        root.configTaskKind = "";
        root.configTaskTries = 0;
        if (typeof cfgEditor !== "undefined" && cfgEditor)
            cfgEditor.text = "";
        if (typeof cfgPathField !== "undefined" && cfgPathField)
            cfgPathField.text = "";
    }

    function refreshConfigs() {
        if (root.selectedNodeId === "") {
            root.configs = [];
            return;
        }
        api("GET", "/api/v1/configs?node_id=" + encodeURIComponent(root.selectedNodeId), null, function(code, data) {
            if (code === 200)
                root.configs = data.configs || [];
        });
    }

    function selectConfigFile(path) {
        var p = String(path || "").trim();
        if (p === "" || root.selectedNodeId === "")
            return;
        root.configPath = p;
        root.configBaseSha = "";
        root.configMessage = "正在加载配置版本…";
        root.configMessageOk = true;
        if (typeof cfgPathField !== "undefined" && cfgPathField)
            cfgPathField.text = p;
        api("GET", "/api/v1/configs/versions?node_id=" + encodeURIComponent(root.selectedNodeId) +
            "&path=" + encodeURIComponent(p), null, function(code, data) {
            if (p !== root.configPath)
                return;
            if (code !== 200) {
                root.configMessage = data.message || "读取版本列表失败";
                root.configMessageOk = false;
                return;
            }
            var vers = data.versions || [];
            root.configVersions = vers;
            if (vers.length > 0) {
                var v = vers[0].version;
                api("GET", "/api/v1/configs/versions/content?node_id=" + encodeURIComponent(root.selectedNodeId) +
                    "&path=" + encodeURIComponent(p) + "&version=" + v, null, function(c2, d2) {
                    if (p !== root.configPath)
                        return;
                    if (c2 === 200) {
                        if (typeof cfgEditor !== "undefined" && cfgEditor)
                            cfgEditor.text = d2.content || "";
                        root.configBaseSha = d2.sha256 || "";
                        root.configMessage = "已载入最新下发版本 v" + v + "（编辑后点击「保存并下发」写入节点）";
                        root.configMessageOk = true;
                    } else {
                        root.configMessage = d2.message || "加载版本内容失败";
                        root.configMessageOk = false;
                    }
                });
            } else {
                // 没有下发历史时，尝试载入节点最近一次读取的现状作为基线
                api("GET", "/api/v1/configs/observed?node_id=" + encodeURIComponent(root.selectedNodeId) +
                    "&path=" + encodeURIComponent(p), null, function(c3, d3) {
                    if (p !== root.configPath)
                        return;
                    if (c3 === 200 && d3.observed) {
                        if (typeof cfgEditor !== "undefined" && cfgEditor)
                            cfgEditor.text = d3.observed.content || "";
                        root.configBaseSha = d3.observed.sha256 || "";
                        root.configMessage = "已载入节点读取的现状（未下发过），编辑保存后将下发该文件";
                        root.configMessageOk = true;
                    } else {
                        if (typeof cfgEditor !== "undefined" && cfgEditor)
                            cfgEditor.text = "";
                        root.configMessage = "该路径尚无下发记录，可点击「读取节点现状」从节点拉取当前文件";
                        root.configMessageOk = true;
                    }
                });
            }
        });
    }

    function openConfigByPath() {
        var p = String(cfgPathField.text || "").trim();
        if (p.length === 0) {
            root.configMessage = "请输入节点上的配置文件绝对路径";
            root.configMessageOk = false;
            return;
        }
        root.selectConfigFile(p);
    }

    function newConfigFile() {
        root.resetConfigEditor();
        root.configMessage = "输入配置文件路径与内容，保存并下发后将在节点上创建或覆盖该文件";
        root.configMessageOk = true;
    }

    function readConfigFromNode() {
        var p = String(cfgPathField.text || root.configPath || "").trim();
        if (root.selectedNodeId === "" || p.length === 0) {
            root.configMessage = "请先选择节点并填写配置文件路径";
            root.configMessageOk = false;
            return;
        }
        root.configPath = p;
        root.configBusy = true;
        api("POST", "/api/v1/nodes/" + encodeURIComponent(root.selectedNodeId) + "/configs/read", { path: p },
            function(code, data) {
                if (code !== 202) {
                    root.configBusy = false;
                    root.configMessage = data.message || "读取请求失败";
                    root.configMessageOk = false;
                    return;
                }
                root.configMessage = "已请求 Agent 读取节点现状（任务 #" + data.task_id + "）…";
                root.configMessageOk = true;
                root.pollConfigTask(data.task_id, "read");
            });
    }

    function pollConfigTask(taskId, kind) {
        root.configTaskId = taskId;
        root.configTaskKind = kind;
        root.configTaskTries = 0;
        configTaskTimer.restart();
    }

    function checkConfigTask() {
        if (root.configTaskId <= 0) {
            configTaskTimer.stop();
            return;
        }
        root.configTaskTries += 1;
        if (root.configTaskTries > 25) {
            configTaskTimer.stop();
            root.configBusy = false;
            root.configMessage = "任务仍在处理中，请稍后点击「刷新」查看结果";
            root.configMessageOk = true;
            return;
        }
        var tid = root.configTaskId;
        api("GET", "/api/v1/tasks/" + tid, null, function(code, data) {
            if (tid !== root.configTaskId || code !== 200 || !data.task)
                return;
            var st = data.task.status;
            if (st === "pending" || st === "dispatched")
                return;
            configTaskTimer.stop();
            root.configBusy = false;
            root.configTaskId = 0;
            if (st === "succeeded") {
                if (root.configTaskKind === "read") {
                    var res = data.task.result;
                    var obj = res;
                    if (typeof res === "string") {
                        try { obj = JSON.parse(res); } catch (e) { obj = {}; }
                    }
                    if (obj && typeof obj.content === "string") {
                        if (typeof cfgEditor !== "undefined" && cfgEditor)
                            cfgEditor.text = obj.content;
                        root.configBaseSha = obj.sha256 || "";
                        root.configMessage = "已读取节点现状，可编辑后保存并下发";
                        root.configMessageOk = true;
                    } else {
                        root.configMessage = "读取成功但未返回文件内容";
                        root.configMessageOk = false;
                    }
                } else {
                    root.configMessage = "配置已下发并应用（" + (data.task.detail || "") + "）";
                    root.configMessageOk = true;
                    root.refreshConfigs();
                }
                root.toast(root.configMessage);
            } else {
                root.configMessage = "任务失败：" + (data.task.result || st);
                root.configMessageOk = false;
                root.toast("配置任务失败");
                root.refreshConfigs();
            }
        });
    }

    function saveConfigFile() {
        var p = String(cfgPathField.text || root.configPath || "").trim();
        if (root.selectedNodeId === "" || p.length === 0) {
            root.configMessage = "请先选择节点并填写配置文件路径";
            root.configMessageOk = false;
            return;
        }
        var restartName = "";
        if (cfgRestartCombo.currentIndex > 0)
            restartName = String(cfgRestartCombo.currentText || "");
        root.configPath = p;
        root.configBusy = true;
        root.configMessage = "正在下发配置…";
        root.configMessageOk = true;
        api("POST", "/api/v1/nodes/" + encodeURIComponent(root.selectedNodeId) + "/configs", {
            path: p,
            content: cfgEditor.text,
            base_sha256: root.configBaseSha,
            restart_service: restartName
        }, function(code, data) {
            if (code !== 202) {
                root.configBusy = false;
                root.configMessage = data.message || "配置下发失败";
                root.configMessageOk = false;
                root.toast(root.configMessage);
                return;
            }
            root.configMessage = "已创建下发任务 #" + data.task_id + "（v" + data.version + "），等待 Agent 应用…";
            root.configMessageOk = true;
            root.pollConfigTask(data.task_id, "apply");
        });
    }

    function showConfigVersions() {
        var p = String(cfgPathField.text || root.configPath || "").trim();
        if (p === "" || root.selectedNodeId === "") {
            root.toast("请先选择配置文件");
            return;
        }
        root.configPath = p;
        api("GET", "/api/v1/configs/versions?node_id=" + encodeURIComponent(root.selectedNodeId) +
            "&path=" + encodeURIComponent(p), null, function(code, data) {
            if (code === 200) {
                root.configVersions = data.versions || [];
                configHistoryPopup.open();
            } else {
                root.toast(data.message || "读取版本历史失败");
            }
        });
    }

    function loadConfigVersion(v) {
        var p = root.configPath;
        api("GET", "/api/v1/configs/versions/content?node_id=" + encodeURIComponent(root.selectedNodeId) +
            "&path=" + encodeURIComponent(p) + "&version=" + v, null, function(code, data) {
            if (code === 200) {
                if (typeof cfgEditor !== "undefined" && cfgEditor)
                    cfgEditor.text = data.content || "";
                root.configBaseSha = data.sha256 || "";
                root.configMessage = "已载入历史版本 v" + v + "（尚未下发，点击「保存并下发」生效）";
                root.configMessageOk = true;
                configHistoryPopup.close();
            } else {
                root.toast(data.message || "载入版本失败");
            }
        });
    }

    function rollbackConfigVersion(v, path) {
        configHistoryPopup.close();
        root.askConfirm("回滚配置文件",
                        "将把「" + path + "」回滚到 v" + v + " 并重新下发；Agent 保存前会备份节点现有文件。",
                        "确认回滚", true,
                        function() {
                            root.configBusy = true;
                            api("POST", "/api/v1/configs/rollback", {
                                node_id: root.selectedNodeId, path: path, version: v, restart_service: ""
                            }, function(code, data) {
                                if (code === 200 || code === 202) {
                                    root.configMessage = "已提交回滚：将重新下发 v" + v + "（任务 #" + data.task_id + "）";
                                    root.configMessageOk = true;
                                    root.toast("已提交回滚");
                                    if (data.task_id)
                                        root.pollConfigTask(data.task_id, "apply");
                                    root.refreshConfigs();
                                } else {
                                    root.configBusy = false;
                                    root.configMessage = data.message || "回滚失败";
                                    root.configMessageOk = false;
                                    root.toast(root.configMessage);
                                }
                            });
                        });
    }

    // ---------- 从本机上传 exe 并挂载到节点 ----------
    function uploadFileName() {
        if (root.uploadFileUrl.length === 0)
            return "尚未选择 .exe 文件";
        var s = root.uploadFileUrl;
        try { s = decodeURIComponent(s); } catch (e) {}
        var idx = Math.max(s.lastIndexOf("/"), s.lastIndexOf("\\"));
        return idx >= 0 ? s.substring(idx + 1) : s;
    }

    function openUploadProgram() {
        if (root.selectedNodeId === "") {
            root.toast("请先选择目标节点");
            return;
        }
        if (!root.can("program.write")) {
            root.toast("当前账号无挂载程序权限");
            return;
        }
        root.uploadError = "";
        root.uploadBusy = false;
        root.uploadFilePath = "";
        root.uploadFileUrl = "";
        uploadNameField.text = "";
        uploadLabelField.text = "";
        uploadArgsField.text = "";
        uploadWorkDirField.text = "";
        uploadConfigPathField.text = "";
        uploadDesiredCombo.currentIndex = 0;
        uploadPolicyCombo.currentIndex = 0;
        uploadPopup.open();
    }

    function submitUploadProgram() {
        var name = String(uploadNameField.text || "").trim();
        root.uploadError = "";
        if (!/^[A-Za-z0-9_.@-]{1,64}$/.test(name)) {
            root.uploadError = "程序标识只能包含字母、数字、点、下划线、@ 与连字符（最长 64）";
            return;
        }
        if (root.uploadFileUrl.length === 0) {
            root.uploadError = "请选择本机要挂载的 .exe 文件";
            return;
        }
        for (var i = 0; i < root.programs.length; i++) {
            if (root.programs[i].name === name) {
                root.uploadError = "该节点已存在同名挂载程序";
                return;
            }
        }
        root.uploadBusy = true;
        if (typeof uploadBridge === "undefined" || !uploadBridge) {
            root.uploadBusy = false;
            root.uploadError = "上传组件不可用";
            return;
        }
        var token = root.sessionToken.length > 0 ? root.sessionToken : root.apiToken;
        uploadBridge.uploadProgram(demoApiBase, token, root.selectedNodeId, root.uploadFileUrl,
            JSON.stringify({
                name: name,
                label: String(uploadLabelField.text || "").trim(),
                args: String(uploadArgsField.text || "").trim(),
                work_dir: String(uploadWorkDirField.text || "").trim(),
                config_path: String(uploadConfigPathField.text || "").trim(),
                desired: uploadDesiredCombo.currentIndex === 1 ? "stopped" : "running",
                restart_policy: uploadPolicyCombo.currentIndex === 1 ? "on-failure"
                              : (uploadPolicyCombo.currentIndex === 2 ? "never" : "always")
            }));
    }

    function onProgramUploadFinished(ok, message) {
        root.uploadBusy = false;
        if (ok) {
            root.uploadError = "";
            uploadPopup.close();
            root.toast(message.length > 0 ? message : "已提交上传并挂载");
            root.refreshSelectedNode();
            if (root.page === "programs")
                root.refreshPrograms();
        } else {
            root.uploadError = message || "上传失败";
            root.toast(root.uploadError);
        }
    }

    // ---------- Windows 主机电源控制（关机 / 重启 / WoL 唤醒） ----------
    function powerActionText(a) {
        if (a === "shutdown") return "关机";
        if (a === "reboot") return "重启";
        if (a === "wol") return "远程开机（WoL）";
        return a || "";
    }

    function powerEventState(s) {
        if (s === "succeeded") return "已执行";
        if (s === "dispatched") return "已下发";
        if (s === "pending") return "等待执行";
        if (s === "failed") return "失败";
        return s || "";
    }

    function requestPower(action) {
        if (!root.can("power.control") || root.selectedNodeId === "")
            return;
        root.powerConfirmAction = action;
        root.powerFeedback = "";
        powerConfirmPopup.open();
    }

    function confirmPower() {
        var action = root.powerConfirmAction;
        if (action === "" || root.selectedNodeId === "")
            return;
        api("POST", "/api/v1/nodes/" + encodeURIComponent(root.selectedNodeId) + "/power", { action: action },
            function(code, data) {
                powerConfirmPopup.close();
                if (code === 202) {
                    root.powerFeedback = data.detail || ("已下发" + root.powerActionText(action) + "指令");
                    root.toast(root.powerFeedback);
                    root.refreshPowerEvents();
                } else {
                    root.powerFeedback = data.message || "电源操作失败";
                    root.toast(root.powerFeedback);
                }
            });
    }

    function savePowerConfig() {
        if (root.selectedNodeId === "" || !root.can("power.control"))
            return;
        api("PUT", "/api/v1/nodes/" + encodeURIComponent(root.selectedNodeId) + "/power-config", {
            mac: String(macField.text || "").trim(),
            wol_enabled: wolCheck.checked
        }, function(code, data) {
            if (code === 200) {
                root.toast("已保存主机 MAC 与 WoL 配置");
                root.refreshSelectedNode();
            } else {
                root.toast(data.message || "保存失败");
            }
        });
    }

    function deepMergePolicy(base, override) {
        var out = {};
        if (base && typeof base === "object" && !Array.isArray(base)) {
            for (var k in base) {
                var v = base[k];
                if (v && typeof v === "object" && !Array.isArray(v))
                    out[k] = root.deepMergePolicy(v, {});
                else if (Array.isArray(v))
                    out[k] = v.slice();
                else
                    out[k] = v;
            }
        }
        if (override && typeof override === "object" && !Array.isArray(override)) {
            for (var k2 in override) {
                var ov = override[k2];
                if (ov && typeof ov === "object" && !Array.isArray(ov) &&
                        out[k2] && typeof out[k2] === "object" && !Array.isArray(out[k2]))
                    out[k2] = root.deepMergePolicy(out[k2], ov);
                else if (ov && typeof ov === "object" && !Array.isArray(ov))
                    out[k2] = root.deepMergePolicy({}, ov);
                else if (Array.isArray(ov))
                    out[k2] = ov.slice();
                else
                    out[k2] = ov;
            }
        }
        return out;
    }

    function policyDiff(parent, edited) {
        var out = {};
        if (!edited || typeof edited !== "object" || Array.isArray(edited))
            return out;
        for (var k in edited) {
            var ev = edited[k];
            var pv = parent ? parent[k] : undefined;
            if (ev && typeof ev === "object" && !Array.isArray(ev)) {
                var base = (pv && typeof pv === "object" && !Array.isArray(pv)) ? pv : {};
                var sub = root.policyDiff(base, ev);
                if (Object.keys(sub).length > 0)
                    out[k] = sub;
            } else if (pv === undefined || JSON.stringify(pv) !== JSON.stringify(ev)) {
                out[k] = ev;
            }
        }
        return out;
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

    // 取节点样本序列末 n 个某字段的数值切片（供 HwmPerfGraph 绘制）；缺失字段保留 null 断点，不补 0
    function seriesOf(ms, field, n) {
        var out = [];
        var start = Math.max(0, (ms ? ms.length : 0) - n);
        for (var i = start; i < (ms ? ms.length : 0); i++) {
            var v = ms[i][field];
            out.push(root.hasNum(v) ? Number(v) : null);
        }
        return out;
    }

    // 样本时间跨度说明（供曲线角标显示，如"最近 2 分钟 · 60 个采样点"）
    function metricsCaption(ms) {
        if (!ms || ms.length === 0)
            return "";
        if (ms.length === 1)
            return "1 个采样点";
        var first = Number(ms[0].ts || 0);
        var last = Number(ms[ms.length - 1].ts || 0);
        var span = Math.max(0, last - first);
        var spanText = "";
        if (span > 0) {
            if (span < 60)
                spanText = Math.round(span) + " 秒";
            else if (span < 3600)
                spanText = Math.round(span / 60) + " 分钟";
            else
                spanText = (span / 3600).toFixed(1) + " 小时";
        }
        var countText = ms.length + " 个采样点";
        return spanText.length > 0 ? ("最近 " + spanText + " · " + countText) : ("最近 " + countText);
    }

    // 网络速率（bps）转可读文本
    function fmtRate(bps) {
        var v = Number(bps) || 0;
        if (v >= 1024 * 1024)
            return (v / 1024 / 1024).toFixed(1) + " MB/s";
        if (v >= 1024)
            return (v / 1024).toFixed(1) + " KB/s";
        return v.toFixed(0) + " B/s";
    }

    onPageChanged: root.onPageEntered()

    Timer {
        id: lightTimer
        interval: 1500 + root.pollBackoffMs
        repeat: true
        running: root.loggedIn
        onTriggered: root.refreshLightForPage()
    }

    Timer {
        id: heavyTimer
        interval: 3000 + root.pollBackoffMs
        repeat: true
        running: root.loggedIn
        onTriggered: root.refreshHeavyForPage()
    }

    Timer {
        id: detailTimer
        interval: 1000
        repeat: true
        running: root.loggedIn && root.selectedNodeId !== "" && root.page === "nodes"
        onTriggered: root.refreshSelectedNode()
    }

    Timer {
        id: toastTimer
        interval: 2600
        onTriggered: root.showToast = false
    }

    Timer {
        id: configTaskTimer
        interval: 700
        repeat: true
        onTriggered: root.checkConfigTask()
    }

    Timer {
        id: smokeTimer
        interval: 1000
        repeat: true
        onTriggered: {
            root.smokeStep += 1;
            if (root.smokeStep === 1) {
                var smokeIdx = root.preferredOnlineNodeIndex(root.selectedNodeId);
                if (smokeIdx >= 0)
                    root.selectNode(root.nodes[smokeIdx].id);
                root.page = "nodes";
            } else if (root.smokeStep === 2) {
                root.page = "programs";
                root.refreshPrograms();
            } else if (root.smokeStep === 3) {
                root.page = "audit";
                root.refreshAudit();
                root.verifyAudit();
            } else if (root.smokeStep === 4) {
                root.page = "alerts";
                root.refreshAlerts();
            } else if (root.smokeStep === 5) {
                root.page = "enroll";
                root.refreshEnrollTokens();
            } else if (root.smokeStep === 6) {
                smokeTimer.stop();
                root.page = "overview";
            }
        }
    }

    // ===================== 主界面 =====================
    Column {
        anchors.fill: parent

        // 顶栏
        Rectangle {
            width: parent.width
            height: Theme.topBarHeight
            color: Theme.topBarBg

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 16
                anchors.rightMargin: 12
                spacing: 12

                Rectangle {
                    width: 24
                    height: 24
                    radius: 7
                    color: Theme.accent
                    Text {
                        anchors.centerIn: parent
                        text: "H"
                        color: Theme.accentText
                        font.pixelSize: Theme.fontBody
                        font.bold: true
                        font.family: Theme.fontMono
                    }
                }
                Text { text: "HWM Windows 主机管理端"; color: Theme.topBarText; font.pixelSize: Theme.fontSubtitle; font.bold: true }
                Rectangle { width: 1; height: 18; color: Theme.topBarLine }
                Text { text: root.pageTitle(root.page); color: Theme.topBarText; font.pixelSize: Theme.fontBody }
                Item { Layout.fillWidth: true }
                Rectangle {
                    Layout.alignment: Qt.AlignVCenter
                    width: statusRow.implicitWidth + 20
                    height: 26
                    radius: 13
                    color: Theme.topBarSurface
                    Row {
                        id: statusRow
                        anchors.centerIn: parent
                        spacing: 6
                        Rectangle {
                            width: 7
                            height: 7
                            radius: 4
                            anchors.verticalCenter: parent.verticalCenter
                            color: root.networkDown ? Theme.topBarOffline : Theme.topBarOnline
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.networkDown ? "连接中断" : "已连接"
                            color: root.networkDown ? Theme.topBarOfflineText : Theme.topBarText
                            font.pixelSize: Theme.fontSmall
                        }
                    }
                }
                Text {
                    text: "在线 " + (root.ovNodesOnline || 0) + " / " + (root.ovNodesTotal || 0)
                    color: Theme.topBarDim
                    font.pixelSize: Theme.fontSmall
                }
                Rectangle {
                    visible: root.authRequired && root.userName.length > 0
                    Layout.alignment: Qt.AlignVCenter
                    width: userLabel.implicitWidth + 20
                    height: 26
                    radius: 13
                    color: Theme.topBarSurface
                    Text {
                        id: userLabel
                        anchors.centerIn: parent
                        text: root.userName + (root.userRole.length > 0 ? " · " + root.roleText(root.userRole) : "")
                        color: Theme.topBarText
                        font.pixelSize: Theme.fontSmall
                    }
                }
                HwmButton {
                    visible: root.authRequired
                    text: "退出"
                    small: true
                    ghost: true
                    onDark: true
                    onClicked: root.doLogout()
                }
                HwmButton {
                    text: Theme.dark ? "浅色模式" : "深色模式"
                    small: true
                    ghost: true
                    onDark: true
                    onClicked: root.toggleTheme()
                }
            }
        }

        // 主体：左侧导航 + 内容区
        Item {
            width: parent.width
            height: parent.height - Theme.topBarHeight - Theme.statusBarHeight

            Rectangle {
                width: Theme.sideBarWidth
                height: parent.height
                color: Theme.surfaceAlt

                Rectangle {
                    width: 1
                    height: parent.height
                    anchors.right: parent.right
                    color: Theme.lineSoft
                }

                Column {
                    anchors.fill: parent
                    spacing: 0

                    Item { width: parent.width; height: 16 }
                    Text {
                        x: 18
                        text: "工作区"
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSmall
                        font.letterSpacing: 1
                    }
                    Item { width: 1; height: 8 }

                    Repeater {
                        model: [
                            { key: "overview", label: "运行总览" },
                            { key: "nodes", label: "Windows 主机与电源" },
                            { key: "programs", label: "挂载程序" },
                            { key: "configs", label: "配置文件" },
                            { key: "enroll", label: "节点纳管" },
                            { key: "alerts", label: "告警中心" },
                            { key: "audit", label: "审计日志" }
                        ]
                        delegate: Item {
                            id: navItem
                            width: parent.width
                            height: 40
                            visible: root.can(root.navPerm(modelData.key))
                            activeFocusOnTab: true
                            Accessible.role: Accessible.Button
                            Accessible.name: modelData.label

                            function activate() {
                                root.page = modelData.key;
                                if (modelData.key === "nodes" && root.selectedNodeId === "" && root.nodes.length > 0)
                                    if (root.preferredOnlineNodeIndex(root.selectedNodeId) >= 0)
                                        root.selectNode(root.nodes[root.preferredOnlineNodeIndex(root.selectedNodeId)].id);
                                if (modelData.key === "audit")
                                    root.refreshAudit();
                                if (modelData.key === "alerts")
                                    root.refreshAlerts();
                                if (modelData.key === "enroll")
                                    root.refreshEnrollTokens();
                                if (modelData.key === "programs")
                                    root.refreshPrograms();
                                if (modelData.key === "configs") {
                                    root.refreshConfigs();
                                    root.refreshPrograms();
                                }
                            }

                            Keys.onReturnPressed: navItem.activate()
                            Keys.onSpacePressed: navItem.activate()

                            Rectangle {
                                anchors.fill: parent
                                anchors.leftMargin: 8
                                anchors.rightMargin: 8
                                anchors.topMargin: 2
                                anchors.bottomMargin: 2
                                radius: Theme.radiusMd
                                color: root.page === modelData.key ? Theme.accentSoft
                                       : (navMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                border.color: navItem.activeFocus ? Theme.accentFocus : "transparent"
                                border.width: navItem.activeFocus ? 1 : 0

                                Behavior on color {
                                    ColorAnimation { duration: Theme.motionFast }
                                }
                            }
                            Text {
                                text: modelData.label
                                color: root.page === modelData.key ? Theme.accent : Theme.text
                                font.pixelSize: Theme.fontSubtitle
                                font.bold: root.page === modelData.key
                                anchors.left: parent.left
                                anchors.leftMargin: 16
                                anchors.verticalCenter: parent.verticalCenter
                            }
                            Rectangle {
                                visible: modelData.key === "alerts" && (root.ovAlertsFiring || 0) > 0
                                anchors.right: parent.right
                                anchors.rightMargin: 12
                                anchors.verticalCenter: parent.verticalCenter
                                width: navBadge.implicitWidth + 12
                                height: 18
                                radius: 9
                                color: Theme.dangerSoft
                                Text {
                                    id: navBadge
                                    anchors.centerIn: parent
                                    text: String(root.ovAlertsFiring || 0)
                                    color: Theme.danger
                                    font.pixelSize: Theme.fontMicro
                                    font.bold: true
                                    font.family: Theme.fontMono
                                }
                            }
                            MouseArea {
                                id: navMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: navItem.activate()
                            }
                        }
                    }

                }
                Text {
                    x: 18
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 12
                    text: "HWM Console 0.3.0"
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontMicro
                    font.family: Theme.fontMono
                }
            }

            Item {
                x: Theme.sideBarWidth
                width: parent.width - Theme.sideBarWidth
                height: parent.height
                clip: true

                // ---------------- 总览 ----------------
                Item {
                    anchors.fill: parent
                    visible: root.page === "overview"

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 16
                        spacing: 12

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Theme.pageHeaderHeight
                            spacing: Theme.space3
                            Text { text: "运行总览"; color: Theme.text; font.pixelSize: Theme.fontSection; font.bold: true }
                            Text { text: "节点状态、告警与最近操作"; color: Theme.textDim; font.pixelSize: Theme.fontBody }
                            Item { Layout.fillWidth: true }
                            Text { text: "自动刷新 1.5s"; color: Theme.textMuted; font.pixelSize: Theme.fontSmall }
                            HwmButton { text: "刷新"; small: true; onClicked: root.refreshAll() }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 76
                            color: Theme.surface
                            radius: Theme.radiusMd
                            border.color: Theme.line
                            border.width: 1

                            Row {
                                anchors.fill: parent
                                spacing: 0
                                Repeater {
                                    model: [
                                        { label: "节点总数", value: String(root.ovNodesTotal || 0), color: Theme.textDim },
                                        { label: "在线节点", value: String(root.ovNodesOnline || 0), color: (root.ovNodesOnline || 0) > 0 ? Theme.success : Theme.textMuted },
                                        { label: "离线节点", value: String(root.ovNodesOffline || 0), color: (root.ovNodesOffline || 0) > 0 ? Theme.warning : Theme.textMuted },
                                        { label: "活跃告警", value: String(root.ovAlertsFiring || 0), color: (root.ovAlertsFiring || 0) > 0 ? Theme.danger : Theme.textMuted }
                                    ]
                                    delegate: Item {
                                        width: parent.width / 4
                                        height: parent.height
                                        Row {
                                            anchors.left: parent.left
                                            anchors.leftMargin: 20
                                            anchors.verticalCenter: parent.verticalCenter
                                            spacing: 10
                                            Rectangle {
                                                width: 8
                                                height: 8
                                                radius: 4
                                                color: modelData.color
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                            Column {
                                                spacing: 3
                                                Text { text: modelData.label; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                Text {
                                                    text: modelData.value
                                                    color: modelData.color
                                                    font.pixelSize: Theme.fontMetric
                                                    font.bold: true
                                                    font.family: Theme.fontMono
                                                }
                                            }
                                        }
                                        Rectangle {
                                            visible: index < 3
                                            width: 1
                                            height: parent.height
                                            anchors.right: parent.right
                                            color: Theme.lineSoft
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
                                color: Theme.surface
                                radius: Theme.radiusMd
                                border.color: Theme.line
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.bottomMargin: 6
                                    spacing: 0

                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 36
                                        color: Theme.surface
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                        Text {
                                            anchors.left: parent.left
                                            anchors.leftMargin: 10
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "节点状态"
                                            color: Theme.text
                                            font.pixelSize: Theme.fontBody
                                            font.bold: true
                                        }
                                    }

                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 28
                                        color: Theme.surface
                                        Row {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            spacing: 0
                                            Text { width: 52; text: "状态"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 100; text: "节点"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 130; text: "类型 / 分组"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 56; text: "CPU"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 56; text: "内存"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 56; text: "磁盘"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                            Text { text: "最近心跳"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.line }
                                    }

                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        visible: root.nodes.length > 0
                                        model: root.nodes
                                        delegate: Rectangle {
                                            id: ovRow
                                            width: ListView.view.width
                                            height: 32
                                            color: root.selectedNodeId === modelData.id ? Theme.accentSoft
                                                   : (rowHover.containsMouse ? Theme.rowHover
                                                      : (index % 2 === 0 ? Theme.surface : Theme.rowAlt))
                                            border.color: ovRow.activeFocus ? Theme.accentFocus : "transparent"
                                            border.width: ovRow.activeFocus ? 1 : 0
                                            activeFocusOnTab: true
                                            Accessible.role: Accessible.ListItem
                                            Accessible.name: modelData.name + " " + root.nodeStateText(modelData.status)

                                            function openNode() {
                                                root.selectNode(modelData.id);
                                                root.page = "nodes";
                                            }

                                            Keys.onReturnPressed: ovRow.openNode()
                                            Keys.onSpacePressed: ovRow.openNode()

                                            Row {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                spacing: 0
                                                HwmStatusDot {
                                                    width: 52
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    color: root.nodeStateColor(modelData.status)
                                                    label: root.nodeStateText(modelData.status)
                                                }
                                                Text {
                                                    width: 110
                                                    text: modelData.name
                                                    color: Theme.text
                                                    font.pixelSize: Theme.fontBody
                                                    elide: Text.ElideRight
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    width: 120
                                                    text: (modelData.type === "workstation" ? "工作机" : "主机") + " · " + (modelData.group_name || "")
                                                    color: Theme.textDim
                                                    font.pixelSize: Theme.fontSmall
                                                    elide: Text.ElideRight
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    width: 56
                                                    text: root.pctText(modelData.cpu_pct)
                                                    color: root.pctColor(modelData.cpu_pct)
                                                    font.pixelSize: Theme.fontSmall
                                                    font.family: Theme.fontMono
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    width: 56
                                                    text: root.pctText(modelData.mem_pct)
                                                    color: root.pctColor(modelData.mem_pct)
                                                    font.pixelSize: Theme.fontSmall
                                                    font.family: Theme.fontMono
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    width: 56
                                                    text: root.pctText(modelData.disk_pct)
                                                    color: root.pctColor(modelData.disk_pct)
                                                    font.pixelSize: Theme.fontSmall
                                                    font.family: Theme.fontMono
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    text: modelData.status === "online" ? root.fmtAgo(modelData.last_seen) : "-"
                                                    color: Theme.textDim
                                                    font.pixelSize: Theme.fontSmall
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                            MouseArea {
                                                id: rowHover
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: ovRow.openNode()
                                            }
                                        }
                                    }
                                    Text {
                                        visible: !root.firstNodesLoaded
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        horizontalAlignment: Text.AlignHCenter
                                        verticalAlignment: Text.AlignVCenter
                                        text: root.refreshFailed ? "加载失败，自动重试中…" : "正在加载节点…"
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontBody
                                    }
                                    HwmEmptyState {
                                        visible: root.firstNodesLoaded && root.nodes.length === 0
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        title: "暂无节点"
                                        hint: "在「节点纳管」生成注册令牌并安装 Agent"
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
                                    color: Theme.surface
                                    radius: Theme.radiusMd
                                    border.color: Theme.line
                                    border.width: 1

                                    ColumnLayout {
                                        anchors.fill: parent
                                        anchors.bottomMargin: 6
                                        spacing: 0
                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 36
                                            color: Theme.surface
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                            Text {
                                                anchors.left: parent.left
                                                anchors.leftMargin: 10
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: "活跃告警"
                                                color: Theme.text
                                                font.pixelSize: Theme.fontBody
                                                font.bold: true
                                            }
                                        }
                                        Text {
                                            visible: (root.ovFiringAlerts || []).length === 0
                                            Layout.fillWidth: true
                                            Layout.topMargin: 14
                                            horizontalAlignment: Text.AlignHCenter
                                            text: "无活跃告警"
                                            color: Theme.textMuted
                                            font.pixelSize: Theme.fontBody
                                        }
                                        ListView {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            clip: true
                                            model: root.ovFiringAlerts || []
                                            delegate: Rectangle {
                                                width: ListView.view.width
                                                height: 40
                                                color: Theme.surface
                                                Column {
                                                    anchors.left: parent.left
                                                    anchors.leftMargin: 10
                                                    anchors.right: parent.right
                                                    anchors.rightMargin: 10
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    spacing: 2
                                                    Text {
                                                        text: modelData.title
                                                        color: Theme.text
                                                        font.pixelSize: Theme.fontSmall
                                                        elide: Text.ElideRight
                                                        width: parent.width
                                                    }
                                                    Text {
                                                        text: (modelData.node_name || modelData.node_id) + " · " + root.fmtTime(modelData.created_at)
                                                        color: Theme.textDim
                                                        font.pixelSize: Theme.fontMicro
                                                    }
                                                }
                                                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                            }
                                        }
                                    }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    color: Theme.surface
                                    radius: Theme.radiusMd
                                    border.color: Theme.line
                                    border.width: 1

                                    ColumnLayout {
                                        anchors.fill: parent
                                        anchors.bottomMargin: 6
                                        spacing: 0
                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 36
                                            color: Theme.surface
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                            Text {
                                                anchors.left: parent.left
                                                anchors.leftMargin: 10
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: "最近审计"
                                                color: Theme.text
                                                font.pixelSize: Theme.fontBody
                                                font.bold: true
                                            }
                                        }
                                        ListView {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            clip: true
                                            visible: (root.ovRecentAudit || []).length > 0
                                            model: root.ovRecentAudit || []
                                            delegate: Rectangle {
                                                width: ListView.view.width
                                                height: 28
                                                color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                                Row {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: 10
                                                    spacing: 6
                                                    Text { width: 54; text: root.fmtTime(modelData.ts); color: Theme.textDim; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { width: 72; text: modelData.actor; color: Theme.text; font.pixelSize: Theme.fontMicro; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { text: modelData.action; color: Theme.textDim; font.pixelSize: Theme.fontMicro; elide: Text.ElideRight; width: parent.width - 190; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { text: root.resultLabel(modelData.result); color: root.resultOk(modelData.result) ? Theme.success : Theme.danger; font.pixelSize: Theme.fontMicro; anchors.verticalCenter: parent.verticalCenter }
                                                }
                                                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                            }
                                        }
                                        HwmEmptyState {
                                            visible: (root.ovRecentAudit || []).length === 0
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            title: "暂无审计记录"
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
                        anchors.margins: 16
                        spacing: 12

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Theme.pageHeaderHeight
                            spacing: Theme.space3
                            Text { text: "Windows 主机与电源"; color: Theme.text; font.pixelSize: Theme.fontSection; font.bold: true }
                            Text { text: "节点指标、挂载程序与电源开关"; color: Theme.textDim; font.pixelSize: Theme.fontBody }
                            Item { Layout.fillWidth: true }
                            Text {
                                text: "节点 " + root.nodes.length + " · 在线 " + (root.ovNodesOnline || 0)
                                color: Theme.textDim
                                font.pixelSize: Theme.fontSmall
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            spacing: 10

                            Rectangle {
                                Layout.preferredWidth: 252
                                Layout.fillHeight: true
                                color: Theme.surface
                                radius: Theme.radiusMd
                                border.color: Theme.line
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.bottomMargin: 6
                                    spacing: 0
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 36
                                        color: Theme.surface
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                        Text {
                                            anchors.left: parent.left
                                            anchors.leftMargin: 10
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "节点列表"
                                            color: Theme.text
                                            font.pixelSize: Theme.fontBody
                                            font.bold: true
                                        }
                                    }
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 28
                                        color: Theme.surface
                                        Row {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            spacing: 0
                                            Text { width: 50; text: "状态"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 124; text: "节点"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                            Text { text: "CPU"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.line }
                                    }
                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        visible: root.nodes.length > 0
                                        model: root.nodes
                                        delegate: Rectangle {
                                            id: nodeRow
                                            width: ListView.view.width
                                            height: 34
                                            color: root.selectedNodeId === modelData.id ? Theme.accentSoft
                                                   : (nodeHover.containsMouse ? Theme.rowHover
                                                      : (index % 2 === 0 ? Theme.surface : Theme.rowAlt))
                                            border.color: nodeRow.activeFocus ? Theme.accentFocus : "transparent"
                                            border.width: nodeRow.activeFocus ? 1 : 0
                                            activeFocusOnTab: true
                                            Accessible.role: Accessible.ListItem
                                            Accessible.name: modelData.name + " " + root.nodeStateText(modelData.status)

                                            Keys.onReturnPressed: root.selectNode(modelData.id)
                                            Keys.onSpacePressed: root.selectNode(modelData.id)

                                            Row {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                spacing: 0
                                                HwmStatusDot {
                                                    width: 50
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    color: root.nodeStateColor(modelData.status)
                                                    label: root.nodeStateText(modelData.status)
                                                }
                                                Text {
                                                    width: 124
                                                    text: modelData.name
                                                    color: root.selectedNodeId === modelData.id ? Theme.accent : Theme.text
                                                    font.pixelSize: Theme.fontBody
                                                    font.bold: root.selectedNodeId === modelData.id
                                                    elide: Text.ElideRight
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    text: root.pctText(modelData.cpu_pct)
                                                    color: root.pctColor(modelData.cpu_pct)
                                                    font.pixelSize: Theme.fontSmall
                                                    font.family: Theme.fontMono
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                            MouseArea {
                                                id: nodeHover
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: root.selectNode(modelData.id)
                                            }
                                        }
                                    }
                                    Text {
                                        visible: !root.firstNodesLoaded
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        horizontalAlignment: Text.AlignHCenter
                                        verticalAlignment: Text.AlignVCenter
                                        text: root.refreshFailed ? "加载失败，自动重试中…" : "正在加载节点…"
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontBody
                                    }
                                    HwmEmptyState {
                                        visible: root.firstNodesLoaded && root.nodes.length === 0
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        title: "暂无节点"
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                color: Theme.surface
                                radius: Theme.radiusMd
                                border.color: Theme.line
                                border.width: 1

                                Item {
                                    anchors.fill: parent
                                    visible: root.nodeSelected

                                    ColumnLayout {
                                        anchors.fill: parent
                                        anchors.bottomMargin: 6
                                        spacing: 0

                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 42
                                            color: Theme.surface
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.line }
                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 12
                                                anchors.rightMargin: 12
                                                spacing: 10
                                                Text {
                                                    text: root.snName
                                                    color: Theme.text
                                                    font.pixelSize: Theme.fontCardTitle
                                                    font.bold: true
                                                }
                                                Text {
                                                    text: root.nodeSelected ? root.nodeStateText(root.snStatus) : ""
                                                    color: root.nodeSelected ? root.nodeStateColor(root.snStatus) : Theme.textDim
                                                    font.pixelSize: Theme.fontSmall
                                                }
                                                Text {
                                                    text: root.nodeSelected ? ((root.snType === "workstation" ? "工作机" : "主机") +
                                                          " · " + root.snGroup + " · " + root.snLabels) : ""
                                                    color: Theme.textDim
                                                    font.pixelSize: Theme.fontSmall
                                                    elide: Text.ElideRight
                                                    Layout.fillWidth: true
                                                }
                                                Text {
                                                    text: root.nodeSelected ? (root.snPolicySynced
                                                          ? "策略 v" + root.snPolicyVersion + " 已同步"
                                                          : "策略 v" + root.snPolicyVersion + " 待同步") : ""
                                                    color: root.nodeSelected && root.snPolicySynced ? Theme.success : Theme.warning
                                                    font.pixelSize: Theme.fontSmall
                                                }
                                                HwmButton {
                                                    text: "挂载程序"
                                                    small: true
                                                    onClicked: { root.page = "programs"; root.refreshPrograms(); }
                                                }
                                                HwmButton {
                                                    visible: root.can("power.control")
                                                    text: "关机"
                                                    small: true
                                                    danger: true
                                                    onClicked: root.requestPower("shutdown")
                                                }
                                                HwmButton {
                                                    visible: root.can("power.control")
                                                    text: "重启"
                                                    small: true
                                                    onClicked: root.requestPower("reboot")
                                                }
                                                HwmButton {
                                                    visible: root.can("power.control")
                                                    text: "远程开机"
                                                    small: true
                                                    primary: true
                                                    onClicked: root.requestPower("wol")
                                                }
                                            }
                                        }

                                        Item {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 294

                                            HwmPerfGraph {
                                                x: 0
                                                y: 0
                                                width: Math.floor((parent.width - 10) / 2)
                                                height: 148
                                                title: "CPU"
                                                values: root.seriesOf(root.metricsHistory, "cpu_pct", 60)
                                                currentText: root.detailHasMetrics ? root.detailCpu.toFixed(1) + " %" : "—"
                                                caption: root.metricsCaption(root.metricsHistory)
                                                lineColor: Theme.chartCpu
                                            }
                                            HwmPerfGraph {
                                                x: Math.ceil((parent.width + 10) / 2)
                                                y: 0
                                                width: Math.floor((parent.width - 10) / 2)
                                                height: 148
                                                title: "内存"
                                                values: root.seriesOf(root.metricsHistory, "mem_pct", 60)
                                                currentText: root.detailHasMetrics ? root.detailMem.toFixed(1) + " %" : "—"
                                                caption: root.metricsCaption(root.metricsHistory)
                                                lineColor: Theme.chartMem
                                            }
                                            HwmPerfGraph {
                                                x: 0
                                                y: 158
                                                width: parent.width - 250
                                                height: 136
                                                title: "网络"
                                                values: root.seriesOf(root.metricsHistory, "net_rx_bps", 60)
                                                values2: root.seriesOf(root.metricsHistory, "net_tx_bps", 60)
                                                legend1: "下行"
                                                legend2: "上行"
                                                autoMax: true
                                                axisSuffix: ""
                                                currentText: root.detailHasMetrics ? root.fmtRate(root.detailRx) + " ↓ / " + root.fmtRate(root.detailTx) + " ↑" : "—"
                                                caption: root.metricsCaption(root.metricsHistory)
                                                lineColor: Theme.chartNetDown
                                                lineColor2: Theme.chartNetUp
                                            }
                                            HwmPerfBar {
                                                x: parent.width - 240
                                                y: 158
                                                width: 240
                                                height: 136
                                                label: "磁盘占用"
                                                ratio: root.detailHasMetrics ? root.detailDisk / 100 : 0
                                                valueText: root.detailHasMetrics ? root.detailDisk.toFixed(1) + " %" : "—"
                                                fillColor: root.detailHasMetrics ? root.pctColor(root.detailDisk) : Theme.textMuted
                                            }
                                        }

                                        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.line }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            spacing: 0

                                            Item {
                                                id: progPanel
                                                Layout.fillWidth: true
                                                Layout.fillHeight: true
                                                ColumnLayout {
                                                    anchors.fill: parent
                                                    spacing: 0
                                                    Rectangle {
                                                        Layout.fillWidth: true
                                                        Layout.preferredHeight: 28
                                                        color: Theme.surface
                                                        RowLayout {
                                                            anchors.fill: parent
                                                            anchors.leftMargin: 10
                                                            anchors.rightMargin: 8
                                                            spacing: 6
                                                            Text {
                                                                text: "挂载程序（Agent 托管）"
                                                                color: Theme.textDim
                                                                font.pixelSize: Theme.fontSmall
                                                            }
                                                            Text {
                                                                text: root.programsAutoReconcile ? "自动纠正" : "仅观察"
                                                                color: root.programsAutoReconcile ? Theme.success : Theme.textDim
                                                                font.pixelSize: Theme.fontMicro
                                                            }
                                                            Item { Layout.fillWidth: true }
                                                            HwmButton {
                                                                visible: root.can("program.write")
                                                                text: "巡检"
                                                                small: true
                                                                onClicked: root.reconcilePrograms()
                                                            }
                                                            HwmButton {
                                                                visible: root.can("program.write")
                                                                text: "添加"
                                                                small: true
                                                                onClicked: root.openAddManagedProgram()
                                                            }
                                                        }
                                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                                    }
                                                    RowLayout {
                                                        Layout.fillWidth: true
                                                        Layout.preferredHeight: 26
                                                        Layout.leftMargin: 10
                                                        Layout.rightMargin: 8
                                                        spacing: 4
                                                        Text { Layout.fillWidth: true; text: "程序名 / 可执行文件"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; elide: Text.ElideRight }
                                                        Text { Layout.preferredWidth: 58; text: "状态"; color: Theme.textDim; font.pixelSize: Theme.fontMicro }
                                                        Text { visible: progPanel.width >= 460; Layout.preferredWidth: 44; text: "PID"; color: Theme.textDim; font.pixelSize: Theme.fontMicro }
                                                        Text { visible: progPanel.width >= 460; Layout.preferredWidth: 48; text: "CPU"; color: Theme.textDim; font.pixelSize: Theme.fontMicro }
                                                        Text { visible: progPanel.width >= 460; Layout.preferredWidth: 56; text: "内存"; color: Theme.textDim; font.pixelSize: Theme.fontMicro }
                                                        Text { Layout.preferredWidth: 124; text: "操作"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; horizontalAlignment: Text.AlignRight }
                                                    }
                                                    Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.lineSoft }
                                                    Text {
                                                        Layout.fillWidth: true
                                                        Layout.preferredHeight: Theme.pageHeaderHeight
                                                        visible: root.programs.length === 0
                                                        text: "该节点未配置挂载程序，点击「添加」单独设置"
                                                        color: Theme.textDim
                                                        font.pixelSize: Theme.fontSmall
                                                        leftPadding: 10
                                                        elide: Text.ElideRight
                                                        verticalAlignment: Text.AlignVCenter
                                                    }
                                                    ListView {
                                                        Layout.fillWidth: true
                                                        Layout.fillHeight: true
                                                        clip: true
                                                        visible: root.programs.length > 0
                                                        model: root.programs
                                                        delegate: Rectangle {
                                                            width: ListView.view.width
                                                            height: 36
                                                            color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                                            RowLayout {
                                                                anchors.fill: parent
                                                                anchors.leftMargin: 10
                                                                anchors.rightMargin: 8
                                                                spacing: 4
                                                                Item {
                                                                    Layout.fillWidth: true
                                                                    Layout.minimumWidth: 60
                                                                    Layout.fillHeight: true
                                                                    Column {
                                                                        anchors.verticalCenter: parent.verticalCenter
                                                                        width: parent.width
                                                                        spacing: 1
                                                                        Text {
                                                                            width: parent.width
                                                                            text: modelData.label || modelData.name
                                                                            color: progNameArea.containsMouse ? Theme.accent : Theme.text
                                                                            font.pixelSize: Theme.fontSmall
                                                                            elide: Text.ElideRight
                                                                        }
                                                                        Text {
                                                                            width: parent.width
                                                                            text: modelData.exe || ""
                                                                            color: Theme.textDim
                                                                            font.pixelSize: Theme.fontMicro
                                                                            font.family: Theme.fontMono
                                                                            maximumLineCount: 1
                                                                            elide: Text.ElideMiddle
                                                                        }
                                                                    }
                                                                    MouseArea {
                                                                        id: progNameArea
                                                                        anchors.fill: parent
                                                                        hoverEnabled: true
                                                                        enabled: root.can("program.write")
                                                                        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                                                                        onClicked: root.openEditManagedProgram(modelData)
                                                                    }
                                                                    ToolTip.visible: progNameArea.containsMouse && root.can("program.write")
                                                                    ToolTip.delay: 500
                                                                    ToolTip.text: "点击编辑或移除 · " + root.programDesiredText(modelData.desired) +
                                                                                  " · " + (modelData.restart_policy || "always") +
                                                                                  (modelData.config_path ? " · 配置 " + modelData.config_path : "") +
                                                                                  (modelData.last_result ? " · " + modelData.last_result : "")
                                                                }
                                                                Text {
                                                                    Layout.preferredWidth: 58
                                                                    text: root.programStateText(modelData)
                                                                    color: root.programStateColor(modelData)
                                                                    font.pixelSize: Theme.fontSmall
                                                                }
                                                                Text {
                                                                    visible: progPanel.width >= 460
                                                                    Layout.preferredWidth: 44
                                                                    text: modelData.pid > 0 ? String(modelData.pid) : "—"
                                                                    color: Theme.textDim
                                                                    font.pixelSize: Theme.fontMicro
                                                                    font.family: Theme.fontMono
                                                                }
                                                                Text {
                                                                    visible: progPanel.width >= 460
                                                                    Layout.preferredWidth: 48
                                                                    text: root.progCpuText(modelData)
                                                                    color: Theme.textDim
                                                                    font.pixelSize: Theme.fontMicro
                                                                    font.family: Theme.fontMono
                                                                }
                                                                Text {
                                                                    visible: progPanel.width >= 460
                                                                    Layout.preferredWidth: 56
                                                                    text: root.progMemText(modelData)
                                                                    color: Theme.textDim
                                                                    font.pixelSize: Theme.fontMicro
                                                                    font.family: Theme.fontMono
                                                                }
                                                                RowLayout {
                                                                    Layout.preferredWidth: 124
                                                                    spacing: 4
                                                                    HwmButton {
                                                                        visible: root.can("program.write")
                                                                        text: "重启"
                                                                        small: true
                                                                        onClicked: root.programAction(modelData.name, "restart")
                                                                    }
                                                                    HwmButton {
                                                                        visible: root.can("program.write")
                                                                        text: modelData.status === "running" ? "停止" : "启动"
                                                                        small: true
                                                                        onClicked: root.programAction(modelData.name, modelData.status === "running" ? "stop" : "start")
                                                                    }
                                                                }
                                                            }
                                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                                        }
                                                    }
                                                }
                                            }

                                            Rectangle { width: 1; height: parent.height; color: Theme.line }

                                            Item {
                                                Layout.preferredWidth: 292
                                                Layout.fillHeight: true
                                                ColumnLayout {
                                                    anchors.fill: parent
                                                    spacing: 0
                                                    Rectangle {
                                                        Layout.fillWidth: true
                                                        Layout.preferredHeight: 28
                                                        color: Theme.surface
                                                        Text {
                                                            anchors.left: parent.left
                                                            anchors.leftMargin: 10
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            text: "电源与远程唤醒（WoL）"
                                                            color: Theme.textDim
                                                            font.pixelSize: Theme.fontSmall
                                                        }
                                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                                    }
                                                    ColumnLayout {
                                                        Layout.fillWidth: true
                                                        Layout.leftMargin: 10
                                                        Layout.rightMargin: 10
                                                        Layout.topMargin: 6
                                                        spacing: 6
                                                        RowLayout {
                                                            Layout.fillWidth: true
                                                            Text { text: "MAC"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                            HwmField {
                                                                id: macField
                                                                Layout.fillWidth: true
                                                                placeholderText: "AA:BB:CC:DD:EE:FF"
                                                            }
                                                        }
                                                        HwmCheckBox {
                                                            id: wolCheck
                                                            text: "启用 WoL 远程开机（需 BIOS/网卡支持）"
                                                        }
                                                        RowLayout {
                                                            Layout.fillWidth: true
                                                            HwmButton {
                                                                text: "保存配置"
                                                                small: true
                                                                enabled: root.can("power.control")
                                                                onClicked: root.savePowerConfig()
                                                            }
                                                            Item { Layout.fillWidth: true }
                                                            Text {
                                                                text: root.snWolEnabled ? "WoL 已启用" : "WoL 未启用"
                                                                color: root.snWolEnabled ? Theme.success : Theme.textDim
                                                                font.pixelSize: Theme.fontMicro
                                                            }
                                                        }
                                                        Text {
                                                            Layout.fillWidth: true
                                                            visible: root.powerFeedback.length > 0
                                                            text: root.powerFeedback
                                                            color: Theme.textDim
                                                            font.pixelSize: Theme.fontMicro
                                                            wrapMode: Text.Wrap
                                                        }
                                                        Text {
                                                            Layout.fillWidth: true
                                                            text: "最近电源操作"
                                                            color: Theme.textDim
                                                            font.pixelSize: Theme.fontSmall
                                                        }
                                                        Text {
                                                            Layout.fillWidth: true
                                                            visible: root.powerEvents.length === 0
                                                            text: "暂无电源操作记录"
                                                            color: Theme.textMuted
                                                            font.pixelSize: Theme.fontSmall
                                                            horizontalAlignment: Text.AlignHCenter
                                                            topPadding: 6
                                                        }
                                                        ListView {
                                                            Layout.fillWidth: true
                                                            Layout.fillHeight: true
                                                            clip: true
                                                            model: root.powerEvents
                                                            delegate: Rectangle {
                                                                width: ListView.view.width
                                                                height: 24
                                                                color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                                                Row {
                                                                    anchors.fill: parent
                                                                    anchors.leftMargin: 4
                                                                    spacing: 6
                                                                    Text {
                                                                        width: 62
                                                                        text: root.powerActionText(modelData.action)
                                                                        color: Theme.text
                                                                        font.pixelSize: Theme.fontMicro
                                                                        anchors.verticalCenter: parent.verticalCenter
                                                                    }
                                                                    Text {
                                                                        width: 78
                                                                        text: modelData.node_name || ""
                                                                        color: Theme.textDim
                                                                        font.pixelSize: Theme.fontMicro
                                                                        elide: Text.ElideRight
                                                                        anchors.verticalCenter: parent.verticalCenter
                                                                    }
                                                                    Text {
                                                                        width: 54
                                                                        text: root.powerEventState(modelData.status)
                                                                        color: modelData.status === "failed" ? Theme.danger : Theme.textDim
                                                                        font.pixelSize: Theme.fontMicro
                                                                        anchors.verticalCenter: parent.verticalCenter
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                                HwmEmptyState {
                                    anchors.centerIn: parent
                                    width: parent.width
                                    visible: !root.nodeSelected
                                    title: "请从左侧选择节点"
                                    hint: "选择节点查看指标、挂载程序与电源控制"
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
                        anchors.margins: 16
                        spacing: 12

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Theme.pageHeaderHeight
                            spacing: Theme.space3
                            Text { text: "节点纳管"; color: Theme.text; font.pixelSize: Theme.fontSection; font.bold: true }
                            Text { text: "一次性注册令牌 · 待审批节点 · 禁用 / 启用 / 删除"; color: Theme.textDim; font.pixelSize: Theme.fontBody }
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
                                color: Theme.surface
                                radius: Theme.radiusMd
                                border.color: Theme.line
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.bottomMargin: 6
                                    spacing: 0
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 36
                                        color: Theme.surface
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                        Text {
                                            anchors.left: parent.left
                                            anchors.leftMargin: 10
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "节点（注册 / 审批 / 启停）"
                                            color: Theme.text
                                            font.pixelSize: Theme.fontBody
                                            font.bold: true
                                        }
                                    }
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 28
                                        color: Theme.surface
                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            anchors.rightMargin: 8
                                            spacing: 0
                                            Text { Layout.preferredWidth: 48; text: "状态"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                            Text { Layout.fillWidth: true; text: "节点"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight }
                                            Text { Layout.preferredWidth: 60; text: "分组"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                            Text { Layout.preferredWidth: 44; text: "类型"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                            Text { Layout.preferredWidth: 50; text: "版本"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                            Text { Layout.preferredWidth: 188; text: "操作"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.line }
                                    }
                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        visible: root.nodes.length > 0
                                        model: root.nodes
                                        delegate: Rectangle {
                                            width: ListView.view.width
                                            height: 34
                                            color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                anchors.rightMargin: 8
                                                spacing: 0
                                                Text {
                                                    Layout.preferredWidth: 48
                                                    text: root.nodeStateText(modelData.status)
                                                    color: root.nodeStateColor(modelData.status)
                                                    font.pixelSize: Theme.fontSmall
                                                    elide: Text.ElideRight
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: modelData.name
                                                    color: Theme.text
                                                    font.pixelSize: Theme.fontSmall
                                                    elide: Text.ElideRight
                                                }
                                                Text {
                                                    Layout.preferredWidth: 60
                                                    text: modelData.group_name || "未分组"
                                                    color: Theme.textDim
                                                    font.pixelSize: Theme.fontSmall
                                                    elide: Text.ElideRight
                                                }
                                                Text {
                                                    Layout.preferredWidth: 44
                                                    text: modelData.type === "workstation" ? "工作机" : "主机"
                                                    color: Theme.textDim
                                                    font.pixelSize: Theme.fontSmall
                                                    elide: Text.ElideRight
                                                }
                                                Text {
                                                    Layout.preferredWidth: 50
                                                    text: modelData.agent_version || "-"
                                                    color: Theme.textDim
                                                    font.pixelSize: Theme.fontMicro
                                                    font.family: Theme.fontMono
                                                    elide: Text.ElideRight
                                                }
                                                RowLayout {
                                                    Layout.preferredWidth: 188
                                                    spacing: 4
                                                    HwmButton { text: "批准"; small: true; primary: true; visible: modelData.status === "pending"; onClicked: root.nodeAction(modelData.id, "approve") }
                                                    HwmButton { text: "拒绝"; small: true; danger: true; visible: modelData.status === "pending"; onClicked: root.nodeAction(modelData.id, "reject") }
                                                    HwmButton { text: "禁用"; small: true; visible: modelData.status === "online" || modelData.status === "offline"; onClicked: root.nodeAction(modelData.id, "disable") }
                                                    HwmButton { text: "启用"; small: true; visible: modelData.status === "disabled"; onClicked: root.nodeAction(modelData.id, "enable") }
                                                    HwmButton { text: "删除"; small: true; danger: true; onClicked: root.nodeAction(modelData.id, "delete") }
                                                }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                        }
                                    }
                                    Text {
                                        visible: !root.firstNodesLoaded
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        horizontalAlignment: Text.AlignHCenter
                                        verticalAlignment: Text.AlignVCenter
                                        text: root.refreshFailed ? "加载失败，自动重试中…" : "正在加载节点…"
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontBody
                                    }
                                    Text {
                                        visible: root.firstNodesLoaded && root.nodes.length === 0
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        horizontalAlignment: Text.AlignHCenter
                                        verticalAlignment: Text.AlignVCenter
                                        text: "暂无节点：在右侧生成注册令牌，按提示安装 Agent 后在此审批"
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontBody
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
                                    Layout.preferredHeight: 258
                                    color: Theme.surface
                                    radius: Theme.radiusMd
                                    border.color: Theme.line
                                    border.width: 1

                                    ColumnLayout {
                                        anchors.fill: parent
                                        anchors.margins: 14
                                        spacing: 8
                                        Text { text: "生成注册令牌"; color: Theme.text; font.pixelSize: Theme.fontBody; font.bold: true }
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 8
                                            Text { text: "分组"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                            HwmField { id: tokenGroup; text: "未分组"; Layout.fillWidth: true }
                                            Text { text: "类型"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                            HwmCombo { id: tokenType; model: ["主机", "工作机"]; Layout.preferredWidth: 104 }
                                        }
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 8
                                            Text { text: "有效期(分)"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                            HwmField { id: tokenTtl; text: "30"; Layout.preferredWidth: 56; validator: IntValidator { bottom: 1; top: 1440 } }
                                            Text { text: "审批"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                            HwmCombo { id: tokenAuto; model: ["需要管理员审批", "注册后自动批准"]; Layout.fillWidth: true }
                                        }
                                        HwmButton { text: "生成令牌"; primary: true; onClicked: root.createEnrollToken() }
                                        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.lineSoft }
                                        Text { text: "新令牌（仅显示一次）"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                        HwmField {
                                            Layout.fillWidth: true
                                            text: root.newToken
                                            readOnly: true
                                            placeholderText: "生成后显示，复制到 Agent --token"
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.fontSmall
                                        }
                                    }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    color: Theme.surface
                                    radius: Theme.radiusMd
                                    border.color: Theme.line
                                    border.width: 1

                                    ColumnLayout {
                                        anchors.fill: parent
                                        anchors.bottomMargin: 6
                                        spacing: 0
                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 36
                                            color: Theme.surface
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                            Text {
                                                anchors.left: parent.left
                                                anchors.leftMargin: 10
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: "令牌记录"
                                                color: Theme.text
                                                font.pixelSize: Theme.fontBody
                                                font.bold: true
                                            }
                                        }
                                        ListView {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            clip: true
                                            visible: root.enrollTokens.length > 0
                                            model: root.enrollTokens
                                            delegate: Rectangle {
                                                width: ListView.view.width
                                                height: 32
                                                color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                                Row {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: 10
                                                    anchors.rightMargin: 8
                                                    spacing: 6
                                                    Text { width: 90; text: modelData.group_name || "未分组"; color: Theme.text; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { width: 48; text: modelData.node_type === "workstation" ? "工作机" : "主机"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                                    Text {
                                                        width: 52
                                                        text: root.tokenState(modelData)
                                                        color: root.tokenState(modelData) === "未使用" ? Theme.success : Theme.textDim
                                                        font.pixelSize: Theme.fontSmall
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
                                                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                            }
                                        }
                                        HwmEmptyState {
                                            visible: root.enrollTokens.length === 0
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            title: "暂无令牌记录"
                                            hint: "在右侧生成注册令牌后，这里显示使用与撤销状态"
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // ---------------- 挂载程序 ----------------
                Item {
                    anchors.fill: parent
                    visible: root.page === "programs"

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 16
                        spacing: 12

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Theme.pageHeaderHeight
                            spacing: Theme.space3
                            Text { text: "挂载程序"; color: Theme.text; font.pixelSize: Theme.fontSection; font.bold: true }
                            Text { text: "Agent 直接托管的 Windows .exe 子进程 · 启停 / 重启 / 自动看护"; color: Theme.textDim; font.pixelSize: Theme.fontBody }
                            Item { Layout.fillWidth: true }
                            HwmButton { text: "刷新"; small: true; onClicked: root.refreshPrograms() }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            spacing: 10

                            Rectangle {
                                Layout.preferredWidth: 232
                                Layout.fillHeight: true
                                color: Theme.surface
                                radius: Theme.radiusMd
                                border.color: Theme.line
                                border.width: 1
                                ColumnLayout {
                                    anchors.fill: parent
                                    spacing: 0
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 36
                                        color: Theme.surface
                                        Text {
                                            anchors.left: parent.left
                                            anchors.leftMargin: 10
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "节点列表"
                                            color: Theme.text
                                            font.pixelSize: Theme.fontBody
                                            font.bold: true
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                    }
                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        visible: root.nodes.length > 0
                                        model: root.nodes
                                        delegate: Rectangle {
                                            id: progHostRow
                                            width: ListView.view.width
                                            height: 34
                                            color: root.selectedNodeId === modelData.id ? Theme.accentSoft
                                                   : (progHostHover.containsMouse ? Theme.rowHover
                                                      : (index % 2 === 0 ? Theme.surface : Theme.rowAlt))
                                            border.color: progHostRow.activeFocus ? Theme.accentFocus : "transparent"
                                            border.width: progHostRow.activeFocus ? 1 : 0
                                            activeFocusOnTab: true
                                            Accessible.role: Accessible.ListItem
                                            Accessible.name: modelData.name + " " + root.nodeStateText(modelData.status)

                                            Keys.onReturnPressed: root.selectNode(modelData.id)
                                            Keys.onSpacePressed: root.selectNode(modelData.id)

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                anchors.rightMargin: 8
                                                spacing: 8
                                                HwmStatusDot {
                                                    color: root.nodeStateColor(modelData.status)
                                                    label: root.nodeStateText(modelData.status)
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: modelData.name
                                                    color: root.selectedNodeId === modelData.id ? Theme.accent : Theme.text
                                                    font.pixelSize: Theme.fontBody
                                                    font.bold: root.selectedNodeId === modelData.id
                                                    elide: Text.ElideRight
                                                }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                            MouseArea {
                                                id: progHostHover
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: root.selectNode(modelData.id)
                                            }
                                        }
                                    }
                                    Text {
                                        visible: !root.firstNodesLoaded
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        horizontalAlignment: Text.AlignHCenter
                                        verticalAlignment: Text.AlignVCenter
                                        text: root.refreshFailed ? "加载失败，自动重试中…" : "正在加载节点…"
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontBody
                                    }
                                    HwmEmptyState {
                                        visible: root.firstNodesLoaded && root.nodes.length === 0
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        title: "暂无节点"
                                    }
                                }
                            }

                            Rectangle {
                                id: progListPanel
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                color: Theme.surface
                                radius: Theme.radiusMd
                                border.color: Theme.line
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    spacing: 0
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 42
                                        color: Theme.surface
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.line }
                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 12
                                            anchors.rightMargin: 12
                                            Text {
                                                text: root.nodeSelected ? (root.snName + " · 挂载程序 " + root.programs.length + " 项") : "挂载程序"
                                                color: Theme.text
                                                font.pixelSize: Theme.fontCardTitle
                                                font.bold: true
                                                Layout.fillWidth: true
                                                elide: Text.ElideRight
                                            }
                                            Text {
                                                text: root.programsAutoReconcile ? "自动纠正" : "仅观察"
                                                color: root.programsAutoReconcile ? Theme.success : Theme.textDim
                                                font.pixelSize: Theme.fontSmall
                                            }
                                            HwmButton {
                                                visible: root.can("program.write")
                                                text: "巡检"
                                                small: true
                                                onClicked: root.reconcilePrograms()
                                            }
                                            HwmButton {
                                                visible: root.can("program.write")
                                                text: "手动添加"
                                                small: true
                                                onClicked: root.openAddManagedProgram()
                                            }
                                            HwmButton {
                                                visible: root.can("program.write")
                                                text: "从本机挂载"
                                                small: true
                                                primary: true
                                                onClicked: root.openUploadProgram()
                                            }
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 30
                                        Layout.leftMargin: 12
                                        Layout.rightMargin: 12
                                        spacing: 4
                                        Text { Layout.preferredWidth: 110; text: "标识 / 显示名"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight }
                                        Text { Layout.fillWidth: true; text: "可执行文件（Windows 路径）"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight }
                                        Text { Layout.preferredWidth: 84; text: "状态 / PID"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight }
                                        Text { visible: progListPanel.width >= 800; Layout.preferredWidth: 48; text: "CPU"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                        Text { visible: progListPanel.width >= 800; Layout.preferredWidth: 56; text: "内存"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                        Text { visible: progListPanel.width >= 800; Layout.preferredWidth: 70; text: "期望"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                        Text { Layout.preferredWidth: 188; text: "操作"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                    }
                                    Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.line }

                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        visible: root.programs.length > 0
                                        model: root.programs
                                        delegate: Rectangle {
                                            width: ListView.view.width
                                            height: 38
                                            color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 12
                                                anchors.rightMargin: 12
                                                spacing: 4
                                                Column {
                                                    Layout.preferredWidth: 110
                                                    spacing: 1
                                                    Text {
                                                        text: modelData.label || modelData.name
                                                        color: Theme.text
                                                        font.pixelSize: Theme.fontSmall
                                                        elide: Text.ElideRight
                                                        width: 108
                                                    }
                                                    Text {
                                                        text: modelData.name
                                                        color: Theme.textDim
                                                        font.pixelSize: Theme.fontMicro
                                                        font.family: Theme.fontMono
                                                        elide: Text.ElideRight
                                                        width: 108
                                                    }
                                                }
                                                Item {
                                                    Layout.fillWidth: true
                                                    Layout.minimumWidth: 120
                                                    Layout.fillHeight: true
                                                    Column {
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        width: parent.width
                                                        spacing: 1
                                                        Text {
                                                            width: parent.width
                                                            text: modelData.exe || ""
                                                            color: Theme.text
                                                            font.pixelSize: Theme.fontMicro
                                                            font.family: Theme.fontMono
                                                            maximumLineCount: 1
                                                            elide: Text.ElideRight
                                                        }
                                                        Text {
                                                            width: parent.width
                                                            text: (modelData.args ? ("参数 " + modelData.args + " · ") : "") +
                                                                  (modelData.last_result ? modelData.last_result : "策略 " + (modelData.restart_policy || "always"))
                                                            color: Theme.textDim
                                                            font.pixelSize: Theme.fontMicro
                                                            maximumLineCount: 1
                                                            elide: Text.ElideRight
                                                        }
                                                    }
                                                }
                                                Text {
                                                    Layout.preferredWidth: 84
                                                    text: root.programStateText(modelData) +
                                                          (modelData.pid > 0 ? (" " + modelData.pid) : "")
                                                    color: root.programStateColor(modelData)
                                                    font.pixelSize: Theme.fontSmall
                                                    font.family: Theme.fontMono
                                                    elide: Text.ElideRight
                                                }
                                                Text {
                                                    visible: progListPanel.width >= 800
                                                    Layout.preferredWidth: 48
                                                    text: root.progCpuText(modelData)
                                                    color: Theme.textDim
                                                    font.pixelSize: Theme.fontSmall
                                                    font.family: Theme.fontMono
                                                }
                                                Text {
                                                    visible: progListPanel.width >= 800
                                                    Layout.preferredWidth: 56
                                                    text: root.progMemText(modelData)
                                                    color: Theme.textDim
                                                    font.pixelSize: Theme.fontSmall
                                                    font.family: Theme.fontMono
                                                }
                                                Text {
                                                    visible: progListPanel.width >= 800
                                                    Layout.preferredWidth: 70
                                                    text: root.programDesiredText(modelData.desired)
                                                    color: Theme.textDim
                                                    font.pixelSize: Theme.fontSmall
                                                }
                                                RowLayout {
                                                    Layout.preferredWidth: 188
                                                    spacing: 4
                                                    HwmButton {
                                                        visible: root.can("program.write")
                                                        text: "重启"
                                                        small: true
                                                        onClicked: root.programAction(modelData.name, "restart")
                                                    }
                                                    HwmButton {
                                                        visible: root.can("program.write")
                                                        text: modelData.status === "running" ? "停止" : "启动"
                                                        small: true
                                                        onClicked: root.programAction(modelData.name, modelData.status === "running" ? "stop" : "start")
                                                    }
                                                    HwmButton {
                                                        visible: root.can("program.write")
                                                        text: "编辑"
                                                        small: true
                                                        onClicked: root.openEditManagedProgram(modelData)
                                                    }
                                                }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                        }
                                    }

                                    HwmEmptyState {
                                        visible: root.programs.length === 0
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        title: root.nodeSelected ? "该节点尚未配置挂载程序" : "请选择左侧节点"
                                        hint: root.nodeSelected ? "点击「从本机挂载」上传并登记 .exe，或「手动添加」填写节点上已有路径" : ""
                                    }
                                }
                            }
                        }
                    }
                }

                // ---------------- 配置文件 ----------------
                Item {
                    anchors.fill: parent
                    visible: root.page === "configs"

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 16
                        spacing: 12

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Theme.pageHeaderHeight
                            spacing: Theme.space3
                            Text { text: "配置文件"; color: Theme.text; font.pixelSize: Theme.fontSection; font.bold: true }
                            Text { text: "远程读取与编辑挂载程序配置文件 · 保存前备份 · 版本历史与回滚"; color: Theme.textDim; font.pixelSize: Theme.fontBody }
                            Item { Layout.fillWidth: true }
                            HwmButton { text: "刷新"; small: true; onClicked: { root.refreshConfigs(); root.refreshPrograms(); } }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            spacing: 10

                            Rectangle {
                                Layout.preferredWidth: 232
                                Layout.fillHeight: true
                                color: Theme.surface
                                radius: Theme.radiusMd
                                border.color: Theme.line
                                border.width: 1
                                ColumnLayout {
                                    anchors.fill: parent
                                    spacing: 0
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 36
                                        color: Theme.surface
                                        Text {
                                            anchors.left: parent.left
                                            anchors.leftMargin: 10
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "节点列表"
                                            color: Theme.text
                                            font.pixelSize: Theme.fontBody
                                            font.bold: true
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                    }
                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        visible: root.nodes.length > 0
                                        model: root.nodes
                                        delegate: Rectangle {
                                            id: cfgHostRow
                                            width: ListView.view.width
                                            height: 34
                                            color: root.selectedNodeId === modelData.id ? Theme.accentSoft
                                                   : (cfgHostHover.containsMouse ? Theme.rowHover
                                                      : (index % 2 === 0 ? Theme.surface : Theme.rowAlt))
                                            border.color: cfgHostRow.activeFocus ? Theme.accentFocus : "transparent"
                                            border.width: cfgHostRow.activeFocus ? 1 : 0
                                            activeFocusOnTab: true
                                            Accessible.role: Accessible.ListItem
                                            Accessible.name: modelData.name + " " + root.nodeStateText(modelData.status)

                                            Keys.onReturnPressed: root.selectNode(modelData.id)
                                            Keys.onSpacePressed: root.selectNode(modelData.id)

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                anchors.rightMargin: 8
                                                spacing: 8
                                                HwmStatusDot {
                                                    color: root.nodeStateColor(modelData.status)
                                                    label: root.nodeStateText(modelData.status)
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: modelData.name
                                                    color: root.selectedNodeId === modelData.id ? Theme.accent : Theme.text
                                                    font.pixelSize: Theme.fontBody
                                                    font.bold: root.selectedNodeId === modelData.id
                                                    elide: Text.ElideRight
                                                }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                            MouseArea {
                                                id: cfgHostHover
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: root.selectNode(modelData.id)
                                            }
                                        }
                                    }
                                    Text {
                                        visible: !root.firstNodesLoaded
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        horizontalAlignment: Text.AlignHCenter
                                        verticalAlignment: Text.AlignVCenter
                                        text: root.refreshFailed ? "加载失败，自动重试中…" : "正在加载节点…"
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontBody
                                    }
                                    HwmEmptyState {
                                        visible: root.firstNodesLoaded && root.nodes.length === 0
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        title: "暂无节点"
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                color: Theme.surface
                                radius: Theme.radiusMd
                                border.color: Theme.line
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.bottomMargin: 6
                                    spacing: 0

                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 36
                                        color: Theme.surface
                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            anchors.rightMargin: 8
                                            spacing: 6
                                            Text {
                                                text: "配置文件列表"
                                                color: Theme.text
                                                font.pixelSize: Theme.fontBody
                                                font.bold: true
                                            }
                                            Text {
                                                visible: root.selectedNodeId !== ""
                                                text: "（保存前会自动备份节点旧文件）"
                                                color: Theme.textMuted
                                                font.pixelSize: Theme.fontSmall
                                                Layout.maximumWidth: 280
                                                elide: Text.ElideRight
                                            }
                                            Item { Layout.fillWidth: true }
                                            HwmButton {
                                                text: "新建配置"
                                                small: true
                                                visible: root.selectedNodeId !== "" && root.can("config.write")
                                                onClicked: root.newConfigFile()
                                            }
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                    }
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 26
                                        color: Theme.surface
                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            anchors.rightMargin: 8
                                            spacing: 0
                                            Text { Layout.fillWidth: true; text: "路径"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; elide: Text.ElideRight }
                                            Text { Layout.preferredWidth: 66; text: "状态"; color: Theme.textDim; font.pixelSize: Theme.fontMicro }
                                            Text { Layout.preferredWidth: 44; text: "版本"; color: Theme.textDim; font.pixelSize: Theme.fontMicro }
                                            Text { Layout.preferredWidth: 66; text: "更新时间"; color: Theme.textDim; font.pixelSize: Theme.fontMicro }
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                    }
                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 140
                                        clip: true
                                        visible: root.configs.length > 0
                                        model: root.configs
                                        delegate: Rectangle {
                                            width: ListView.view.width
                                            height: 28
                                            color: root.configPath === modelData.path ? Theme.accentSoft
                                                   : (index % 2 === 0 ? Theme.surface : Theme.rowAlt)
                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                anchors.rightMargin: 8
                                                spacing: 0
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: modelData.path
                                                    color: root.configPath === modelData.path ? Theme.accent : Theme.text
                                                    font.pixelSize: Theme.fontMicro
                                                    font.family: Theme.fontMono
                                                    elide: Text.ElideMiddle
                                                }
                                                Text {
                                                    Layout.preferredWidth: 66
                                                    text: root.configStatusText(modelData)
                                                    color: root.configStatusColor(modelData)
                                                    font.pixelSize: Theme.fontSmall
                                                }
                                                Text {
                                                    Layout.preferredWidth: 44
                                                    text: modelData.version > 0 ? ("v" + modelData.version) : "—"
                                                    color: Theme.textDim
                                                    font.pixelSize: Theme.fontSmall
                                                    font.family: Theme.fontMono
                                                }
                                                Text {
                                                    Layout.preferredWidth: 66
                                                    text: root.fmtTime(modelData.updated_at > 0 ? modelData.updated_at : modelData.observed_at)
                                                    color: Theme.textDim
                                                    font.pixelSize: Theme.fontMicro
                                                    font.family: Theme.fontMono
                                                }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                            MouseArea {
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: root.selectConfigFile(modelData.path)
                                            }
                                        }
                                    }
                                    HwmEmptyState {
                                        visible: root.configs.length === 0
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 100
                                        title: root.selectedNodeId === "" ? "请从左侧选择节点" : "暂无配置记录"
                                        hint: root.selectedNodeId === "" ? "" : "点击「新建配置」输入节点上的配置文件路径，或点击下方「读取节点现状」拉取当前文件"
                                    }
                                    Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.line }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        Layout.leftMargin: 10
                                        Layout.rightMargin: 10
                                        Layout.topMargin: 8
                                        Layout.bottomMargin: 4
                                        spacing: 6

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 6
                                            Text { text: "路径"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                            HwmField {
                                                id: cfgPathField
                                                Layout.fillWidth: true
                                                placeholderText: "D:\\HWM\\apps\\vision\\config.ini"
                                                font.pixelSize: Theme.fontSmall
                                                font.family: Theme.fontMono
                                                onAccepted: root.openConfigByPath()
                                            }
                                            HwmButton {
                                                text: "打开"
                                                small: true
                                                enabled: root.selectedNodeId !== ""
                                                onClicked: root.openConfigByPath()
                                            }
                                        }
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 8
                                            Text { text: "保存后重启程序"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                            HwmCombo {
                                                id: cfgRestartCombo
                                                Layout.preferredWidth: 150
                                                model: {
                                                    var arr = ["不重启"];
                                                    for (var i = 0; i < root.programs.length; i++)
                                                        arr.push(root.programs[i].name);
                                                    return arr;
                                                }
                                            }
                                            Text { text: "快速打开程序配置"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                            HwmCombo {
                                                id: cfgOpenProgramCombo
                                                Layout.fillWidth: true
                                                Layout.maximumWidth: 300
                                                model: {
                                                    var list = ["选择已绑定配置的程序…"];
                                                    var arr = root.programsWithConfig();
                                                    for (var i = 0; i < arr.length; i++)
                                                        list.push((arr[i].label || arr[i].name) + " → " + arr[i].config_path);
                                                    return list;
                                                }
                                                onActivated: function(index) {
                                                    if (index <= 0)
                                                        return;
                                                    var arr = root.programsWithConfig();
                                                    if (index - 1 < arr.length) {
                                                        cfgPathField.text = arr[index - 1].config_path || "";
                                                        root.selectConfigFile(cfgPathField.text);
                                                    }
                                                }
                                            }
                                        }
                                        HwmTextArea {
                                            id: cfgEditor
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            placeholderText: "在此编辑配置文件内容；可先点击「读取节点现状」载入节点上的实际内容"
                                        }
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 8
                                            Text {
                                                Layout.fillWidth: true
                                                text: root.configMessage.length > 0 ? root.configMessage : " " + (root.configBusy ? "处理中…" : "")
                                                color: root.configMessageOk ? Theme.textDim : Theme.danger
                                                font.pixelSize: Theme.fontSmall
                                                elide: Text.ElideRight
                                            }
                                            HwmButton {
                                                text: "读取节点现状"
                                                small: true
                                                enabled: root.selectedNodeId !== "" && !root.configBusy
                                                onClicked: root.readConfigFromNode()
                                            }
                                            HwmButton {
                                                text: "版本历史"
                                                small: true
                                                enabled: root.configPath.length > 0
                                                onClicked: root.showConfigVersions()
                                            }
                                            HwmButton {
                                                text: "保存并下发"
                                                small: true
                                                primary: true
                                                enabled: root.selectedNodeId !== "" && !root.configBusy && root.can("config.write")
                                                onClicked: root.saveConfigFile()
                                            }
                                        }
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
                        anchors.margins: 16
                        spacing: 12

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Theme.pageHeaderHeight
                            spacing: Theme.space3
                            Text { text: "审计日志"; color: Theme.text; font.pixelSize: Theme.fontSection; font.bold: true }
                            Text { text: "记录关键操作与结果，支持哈希链完整性校验"; color: Theme.textDim; font.pixelSize: Theme.fontBody }
                            Item { Layout.fillWidth: true }
                            Text {
                                text: root.auditVerifyText
                                color: root.auditVerifyOk ? Theme.success : Theme.danger
                                font.pixelSize: Theme.fontSmall
                            }
                            HwmButton { text: "校验审计链"; small: true; primary: true; onClicked: root.verifyAudit() }
                            HwmButton { text: "刷新"; small: true; onClicked: root.refreshAudit() }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            color: Theme.surface
                            radius: Theme.radiusMd
                            border.color: Theme.line
                            border.width: 1

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.bottomMargin: 6
                                spacing: 0
                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 28
                                    color: Theme.surface
                                    Row {
                                        anchors.fill: parent
                                        anchors.leftMargin: 10
                                        spacing: 0
                                        Text { width: 66; text: "时间"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 100; text: "操作者"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 138; text: "动作"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 170; text: "目标"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 56; text: "结果"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 180; text: "详情"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                        Text { text: "记录哈希"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                    }
                                    Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.line }
                                }
                                ListView {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    clip: true
                                    visible: root.auditLogs.length > 0
                                    model: root.auditLogs
                                    delegate: Rectangle {
                                        width: ListView.view.width
                                        height: 28
                                        color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                        Row {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            spacing: 0
                                            Text { width: 66; text: root.fmtTime(modelData.ts); color: Theme.textDim; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 100; text: modelData.actor; color: Theme.text; font.pixelSize: Theme.fontMicro; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 138; text: modelData.action; color: Theme.textDim; font.pixelSize: Theme.fontMicro; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 170; text: modelData.target; color: Theme.text; font.pixelSize: Theme.fontMicro; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 56; text: root.resultLabel(modelData.result); color: root.resultOk(modelData.result) ? Theme.success : Theme.danger; font.pixelSize: Theme.fontMicro; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 180; text: modelData.detail; color: Theme.textDim; font.pixelSize: Theme.fontMicro; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                            Text { text: (modelData.record_hash || "").substring(0, 12); color: Theme.textMuted; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                    }
                                }
                                HwmEmptyState {
                                    visible: root.auditLogs.length === 0
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    title: "暂无审计记录"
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
                        anchors.margins: 16
                        spacing: 12

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Theme.pageHeaderHeight
                            spacing: Theme.space3
                            Text { text: "告警中心"; color: Theme.text; font.pixelSize: Theme.fontSection; font.bold: true }
                            Text { text: "告警恢复后保留历史记录"; color: Theme.textDim; font.pixelSize: Theme.fontBody }
                            Item { Layout.fillWidth: true }
                            Text { text: "活跃 " + (root.ovAlertsFiring || 0); color: (root.ovAlertsFiring || 0) > 0 ? Theme.danger : Theme.textDim; font.pixelSize: Theme.fontSmall }
                            HwmButton { text: "刷新"; small: true; onClicked: root.refreshAlerts() }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            color: Theme.surface
                            radius: Theme.radiusMd
                            border.color: Theme.line
                            border.width: 1

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.bottomMargin: 6
                                spacing: 0
                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 28
                                    color: Theme.surface
                                    Row {
                                        anchors.fill: parent
                                        anchors.leftMargin: 10
                                        spacing: 0
                                        Text { width: 56; text: "级别"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 120; text: "节点"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: Math.max(120, parent.width - 406); text: "内容"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 86; text: "触发时间"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 64; text: "状态"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                        Text { width: 70; text: "操作"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                    }
                                    Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.line }
                                }
                                ListView {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    clip: true
                                    visible: root.alerts.length > 0
                                    model: root.alerts
                                    delegate: Rectangle {
                                        width: ListView.view.width
                                        height: 34
                                        color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                        Row {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            spacing: 0
                                            Text {
                                                width: 56
                                                text: modelData.severity === "critical" ? "严重" : "警告"
                                                color: modelData.severity === "critical" ? Theme.danger : Theme.warning
                                                font.pixelSize: Theme.fontSmall
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                            Text { width: 120; text: modelData.node_name || modelData.node_id; color: Theme.text; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                            Text { text: modelData.title; color: Theme.text; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight; width: Math.max(120, parent.width - 406); anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 86; text: root.fmtTime(modelData.created_at); color: Theme.textDim; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                            Text {
                                                width: 64
                                                text: modelData.status === "firing" ? "触发中"
                                                      : (modelData.status === "acked" ? "已知悉" : "已恢复")
                                                color: modelData.status === "firing" ? Theme.danger : Theme.textDim
                                                font.pixelSize: Theme.fontSmall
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
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                    }
                                }
                                HwmEmptyState {
                                    visible: root.alerts.length === 0
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    title: "暂无告警"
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
            height: Theme.statusBarHeight
            color: Theme.surfaceAlt
            Rectangle { width: parent.width; height: 1; anchors.top: parent.top; color: Theme.lineSoft }
            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 14
                anchors.rightMargin: 14
                spacing: 10
                RowLayout {
                    spacing: 6
                    Rectangle {
                        width: 6
                        height: 6
                        radius: 3
                        Layout.alignment: Qt.AlignVCenter
                        color: root.networkDown ? Theme.danger : Theme.success
                    }
                    Text {
                        text: root.networkDown ? "服务端连接中断，自动重试中" : "服务端已连接"
                        color: root.networkDown ? Theme.danger : Theme.textDim
                        font.pixelSize: Theme.fontSmall
                    }
                }
                Rectangle { width: 1; height: 12; color: Theme.line }
                Text {
                    text: demoApiBase
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSmall
                    elide: Text.ElideMiddle
                    Layout.maximumWidth: 320
                }
                Text {
                    visible: root.refreshFailed && !root.networkDown
                    Layout.maximumWidth: 200
                    text: "刷新失败，显示上次数据"
                    color: Theme.danger
                    font.pixelSize: Theme.fontSmall
                    elide: Text.ElideRight
                }
                Text {
                    visible: root.lastErrorText.length > 0
                    Layout.maximumWidth: 320
                    text: "最近失败：" + root.lastErrorText
                    color: Theme.danger
                    font.pixelSize: Theme.fontSmall
                    elide: Text.ElideRight
                    MouseArea {
                        id: lastErrorArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.lastErrorText = ""
                    }
                    ToolTip.visible: lastErrorArea.containsMouse
                    ToolTip.delay: 400
                    ToolTip.text: root.lastErrorText + "（点击清除）"
                }
                Item { Layout.fillWidth: true }
                Rectangle {
                    visible: root.showToast
                    Layout.alignment: Qt.AlignVCenter
                    width: Math.min(toastLabel.implicitWidth, 420) + 20
                    height: 20
                    radius: 10
                    color: Theme.accentSoft
                    Text {
                        id: toastLabel
                        anchors.centerIn: parent
                        width: Math.min(implicitWidth, 420)
                        text: root.toastText
                        color: Theme.accent
                        font.pixelSize: Theme.fontSmall
                        font.bold: true
                        elide: Text.ElideRight
                    }
                    HoverHandler { id: toastHover }
                    ToolTip.visible: toastHover.hovered
                    ToolTip.delay: 400
                    ToolTip.text: root.toastText
                }
            }
        }
    }

    Popup {
        id: svcEditPopup
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: 460
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape
        padding: 0

        background: Rectangle {
            color: Theme.surface
            radius: Theme.radiusLg
            border.color: Theme.line
            border.width: 1
        }

        contentItem: ColumnLayout {
            spacing: 0

            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 46
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.svcEditIsNew ? "添加挂载程序" : "编辑挂载程序"
                    color: Theme.text
                    font.pixelSize: Theme.fontSection
                    font.bold: true
                }
                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 16
                Layout.rightMargin: 16
                Layout.topMargin: 14
                spacing: 6

                Text { text: "程序标识"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                HwmField {
                    id: svcNameField
                    Layout.fillWidth: true
                    placeholderText: "如 vision（字母/数字/._@-，最长 64）"
                }
                Item { Layout.preferredHeight: 4 }
                Text { text: "显示名（可选）"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                HwmField {
                    id: svcLabelField
                    Layout.fillWidth: true
                    placeholderText: "留空则显示程序标识"
                }
                Item { Layout.preferredHeight: 4 }
                Text { text: "可执行文件路径（.exe，须在 Agent HWM_ALLOWED_ROOTS 白名单内）"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; wrapMode: Text.Wrap }
                HwmField {
                    id: progExeField
                    Layout.fillWidth: true
                    placeholderText: "C:\\HWM\\apps\\vision.exe"
                }
                Item { Layout.preferredHeight: 4 }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Text { text: "启动参数（可选）"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                        HwmField {
                            id: progArgsField
                            Layout.fillWidth: true
                            placeholderText: "--cam 0"
                        }
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Text { text: "工作目录（可选）"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                        HwmField {
                            id: progWorkDirField
                            Layout.fillWidth: true
                            placeholderText: "C:\\HWM\\apps"
                        }
                    }
                }
                Item { Layout.preferredHeight: 4 }
                Text { text: "配置文件路径（可选，用于「配置文件」页快速打开与保存后重启）"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; wrapMode: Text.Wrap }
                HwmField {
                    id: progConfigField
                    Layout.fillWidth: true
                    placeholderText: "D:\\HWM\\apps\\vision\\config.ini"
                    font.family: Theme.fontMono
                    font.pixelSize: Theme.fontSmall
                }
                Item { Layout.preferredHeight: 4 }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Text { text: "期望状态"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                        HwmCombo {
                            id: svcDesiredCombo
                            Layout.fillWidth: true
                            model: ["运行中", "已停止"]
                        }
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Text { text: "重启策略"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                        HwmCombo {
                            id: svcPolicyCombo
                            Layout.fillWidth: true
                            model: [
                                { label: "always 偏离即纠正", value: "always" },
                                { label: "on-failure 异常时拉起", value: "on-failure" },
                                { label: "never 仅观察", value: "never" }
                            ]
                            textRole: "label"
                        }
                    }
                }
                Item { Layout.preferredHeight: 4 }
                Text { text: "自动纠正"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                HwmCombo {
                    id: svcAutoCombo
                    Layout.fillWidth: true
                    model: ["开启：偏离期望态时自动启停", "关闭：仅采集状态，不自动操作"]
                }
                Item { Layout.preferredHeight: 2 }
                Text {
                    Layout.fillWidth: true
                    visible: root.svcEditError.length > 0
                    text: root.svcEditError
                    color: Theme.danger
                    font.pixelSize: Theme.fontSmall
                    wrapMode: Text.Wrap
                }
            }

            Item { Layout.fillWidth: true; Layout.preferredHeight: 12 }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.lineSoft }

            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 16
                Layout.rightMargin: 16
                Layout.topMargin: 12
                Layout.bottomMargin: 14
                spacing: 8
                HwmButton {
                    visible: !root.svcEditIsNew
                    text: "移除"
                    danger: true
                    onClicked: {
                        var name = svcNameField.text;
                        svcEditPopup.close();
                        root.askConfirm("移除挂载程序",
                                        "将从当前主机移出挂载程序「" + name + "」，Agent 随即停止托管该程序。操作写入审计日志。",
                                        "确认移除", true,
                                        function() { root.removeManagedProgram(name); });
                    }
                }
                Item { Layout.fillWidth: true }
                HwmButton {
                    text: "取消"
                    onClicked: svcEditPopup.close()
                }
                HwmButton {
                    text: "保存"
                    primary: true
                    onClicked: root.saveManagedProgram()
                }
            }
        }
    }

    Popup {
        id: powerConfirmPopup
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: 420
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape
        padding: 0

        background: Rectangle {
            color: Theme.surface
            radius: Theme.radiusLg
            border.color: Theme.line
            border.width: 1
        }

        contentItem: ColumnLayout {
            spacing: 0
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 46
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    text: "确认" + root.powerActionText(root.powerConfirmAction)
                    color: Theme.text
                    font.pixelSize: Theme.fontSection
                    font.bold: true
                }
                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.margins: 16
                spacing: 8
                Text {
                    Layout.fillWidth: true
                    text: root.selectedNodeId !== "" ? ("目标主机：" + root.snName) : "未选择主机"
                    color: Theme.text
                    font.pixelSize: Theme.fontBody
                    font.bold: true
                }
                Text {
                    Layout.fillWidth: true
                    text: root.powerConfirmAction === "wol"
                          ? "将向已配置 MAC 发送 Wake-on-LAN 广播包。是否成功开机以主机重新上线（心跳）为准。"
                          : "指令下发后主机将在 10 秒后执行" + root.powerActionText(root.powerConfirmAction) +
                            "，Agent 会随主机关机而离线；操作将写入审计日志。"
                    color: Theme.textDim
                    font.pixelSize: Theme.fontSmall
                    wrapMode: Text.Wrap
                }
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 16
                Layout.rightMargin: 16
                Layout.topMargin: 8
                Layout.bottomMargin: 14
                Item { Layout.fillWidth: true }
                HwmButton {
                    text: "取消"
                    onClicked: powerConfirmPopup.close()
                }
                HwmButton {
                    text: "确认执行"
                    danger: root.powerConfirmAction !== "wol"
                    primary: root.powerConfirmAction === "wol"
                    onClicked: root.confirmPower()
                }
            }
        }
    }

    Popup {
        id: loginPopup
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: 380
        modal: true
        focus: true
        closePolicy: Popup.NoAutoClose
        padding: 0

        background: Rectangle {
            color: Theme.surface
            radius: Theme.radiusLg
            border.color: Theme.line
            border.width: 1
        }

        contentItem: ColumnLayout {
            spacing: 0
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 48
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    text: "登录 HWM 主机管理端"
                    color: Theme.text
                    font.pixelSize: Theme.fontSection
                    font.bold: true
                }
                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
            }
            Text {
                Layout.fillWidth: true
                Layout.leftMargin: 16
                Layout.rightMargin: 16
                Layout.topMargin: 14
                text: "服务端已启用账号与权限控制"
                color: Theme.textDim
                font.pixelSize: Theme.fontSmall
                wrapMode: Text.Wrap
            }
            HwmField {
                id: loginUser
                Layout.fillWidth: true
                Layout.leftMargin: 16
                Layout.rightMargin: 16
                Layout.topMargin: 14
                placeholderText: "用户名"
                onAccepted: loginPass.forceActiveFocus()
            }
            HwmField {
                id: loginPass
                Layout.fillWidth: true
                Layout.leftMargin: 16
                Layout.rightMargin: 16
                Layout.topMargin: 8
                placeholderText: "口令"
                echoMode: TextInput.Password
                onAccepted: root.doLogin()
            }
            Text {
                Layout.fillWidth: true
                Layout.leftMargin: 16
                Layout.rightMargin: 16
                Layout.topMargin: 8
                visible: root.authError.length > 0
                text: root.authError
                color: Theme.danger
                font.pixelSize: Theme.fontSmall
                wrapMode: Text.Wrap
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 16
                Layout.rightMargin: 16
                Layout.topMargin: 18
                Layout.bottomMargin: 16
                spacing: 8
                Item { Layout.fillWidth: true }
                HwmButton {
                    text: "登录"
                    primary: true
                    enabled: loginUser.text.trim().length > 0 && loginPass.text.length > 0
                    onClicked: root.doLogin()
                }
            }
        }
    }

    Popup {
        id: confirmPopup
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: 420
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape
        padding: 0
        onClosed: root.confirmCallback = null

        background: Rectangle {
            color: Theme.surface
            radius: Theme.radiusLg
            border.color: Theme.line
            border.width: 1
        }

        contentItem: ColumnLayout {
            spacing: 0
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 46
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.confirmTitle
                    color: Theme.text
                    font.pixelSize: Theme.fontSection
                    font.bold: true
                }
                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.margins: 16
                spacing: 8
                Text {
                    Layout.fillWidth: true
                    text: root.confirmMessage
                    color: Theme.textDim
                    font.pixelSize: Theme.fontSmall
                    wrapMode: Text.Wrap
                    lineHeight: 1.3
                }
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 16
                Layout.rightMargin: 16
                Layout.topMargin: 8
                Layout.bottomMargin: 14
                spacing: 8
                Item { Layout.fillWidth: true }
                HwmButton {
                    text: "取消"
                    onClicked: confirmPopup.close()
                }
                HwmButton {
                    text: root.confirmOkText
                    danger: root.confirmDanger
                    primary: !root.confirmDanger
                    onClicked: root.confirmNow()
                }
            }
        }
    }

    FileDialog {
        id: uploadFileDialog
        title: "选择要挂载的 .exe 程序"
        nameFilters: ["可执行文件 (*.exe)", "所有文件 (*)"]
        fileMode: FileDialog.OpenFile
        onAccepted: {
            var u = String(selectedFile || "");
            root.uploadFileUrl = u;
            root.uploadFilePath = u;
        }
    }

    Connections {
        target: typeof uploadBridge !== "undefined" ? uploadBridge : null
        function onUploadFinished(ok, message) {
            root.onProgramUploadFinished(ok, message);
        }
    }

    Popup {
        id: uploadPopup
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: 500
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape
        padding: 0

        background: Rectangle {
            color: Theme.surface
            radius: Theme.radiusLg
            border.color: Theme.line
            border.width: 1
        }

        contentItem: ColumnLayout {
            spacing: 0

            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 46
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    text: "从本机上传并挂载程序"
                    color: Theme.text
                    font.pixelSize: Theme.fontSection
                    font.bold: true
                }
                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 16
                Layout.rightMargin: 16
                Layout.topMargin: 12
                spacing: 6

                Text {
                    Layout.fillWidth: true
                    text: "目标主机：" + (root.snName.length > 0 ? root.snName : "未选择")
                    color: Theme.textDim
                    font.pixelSize: Theme.fontSmall
                    elide: Text.ElideRight
                }
                Text { text: "程序标识"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                HwmField {
                    id: uploadNameField
                    Layout.fillWidth: true
                    placeholderText: "如 vision（字母/数字/._@-，最长 64）"
                }
                Text { text: "显示名（可选）"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                HwmField {
                    id: uploadLabelField
                    Layout.fillWidth: true
                    placeholderText: "留空则显示程序标识"
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Text { text: "启动参数（可选）"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                        HwmField {
                            id: uploadArgsField
                            Layout.fillWidth: true
                            placeholderText: "--cam 0"
                        }
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Text { text: "工作目录（可选）"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                        HwmField {
                            id: uploadWorkDirField
                            Layout.fillWidth: true
                            placeholderText: "D:\\HWM\\apps"
                        }
                    }
                }
                Text { text: "配置文件路径（可选）"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                HwmField {
                    id: uploadConfigPathField
                    Layout.fillWidth: true
                    placeholderText: "D:\\HWM\\apps\\vision\\config.ini"
                    font.family: Theme.fontMono
                    font.pixelSize: Theme.fontSmall
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Text { text: "期望状态"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                        HwmCombo {
                            id: uploadDesiredCombo
                            Layout.fillWidth: true
                            model: ["运行中", "已停止"]
                        }
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Text { text: "重启策略"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                        HwmCombo {
                            id: uploadPolicyCombo
                            Layout.fillWidth: true
                            model: [
                                { label: "always 偏离即纠正", value: "always" },
                                { label: "on-failure 异常时拉起", value: "on-failure" },
                                { label: "never 仅观察", value: "never" }
                            ]
                            textRole: "label"
                        }
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    Text {
                        Layout.fillWidth: true
                        text: root.uploadFileName()
                        color: root.uploadFileUrl.length > 0 ? Theme.text : Theme.textMuted
                        font.pixelSize: Theme.fontSmall
                        elide: Text.ElideMiddle
                    }
                    HwmButton {
                        text: "选择 .exe 文件"
                        small: true
                        enabled: !root.uploadBusy
                        onClicked: uploadFileDialog.open()
                    }
                }
                Text {
                    Layout.fillWidth: true
                    visible: root.uploadError.length > 0
                    text: root.uploadError
                    color: Theme.danger
                    font.pixelSize: Theme.fontSmall
                    wrapMode: Text.Wrap
                }
            }

            Item { Layout.fillWidth: true; Layout.preferredHeight: 10 }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.lineSoft }

            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 16
                Layout.rightMargin: 16
                Layout.topMargin: 12
                Layout.bottomMargin: 14
                spacing: 8
                Item { Layout.fillWidth: true }
                HwmButton {
                    text: "取消"
                    enabled: !root.uploadBusy
                    onClicked: uploadPopup.close()
                }
                HwmButton {
                    text: root.uploadBusy ? "正在上传…" : "上传并挂载"
                    primary: true
                    enabled: !root.uploadBusy
                    onClicked: root.submitUploadProgram()
                }
            }
        }
    }

    Popup {
        id: configHistoryPopup
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: 680
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape
        padding: 0

        background: Rectangle {
            color: Theme.surface
            radius: Theme.radiusLg
            border.color: Theme.line
            border.width: 1
        }

        contentItem: ColumnLayout {
            spacing: 0

            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 46
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 16
                    anchors.right: parent.right
                    anchors.rightMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    text: "版本历史 · " + (root.configPath.length > 0 ? root.configPath : "")
                    color: Theme.text
                    font.pixelSize: Theme.fontSection
                    font.bold: true
                    elide: Text.ElideMiddle
                }
                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 16
                Layout.rightMargin: 16
                Layout.topMargin: 8
                spacing: 8
                Text { Layout.preferredWidth: 44; text: "版本"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                Text { Layout.preferredWidth: 140; text: "摘要"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                Text { Layout.preferredWidth: 64; text: "大小"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                Text { Layout.preferredWidth: 80; text: "创建人"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight }
                Text { Layout.preferredWidth: 66; text: "时间"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                Text { Layout.fillWidth: true; text: "操作"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.line }

            ListView {
                Layout.fillWidth: true
                Layout.preferredHeight: 260
                Layout.leftMargin: 16
                Layout.rightMargin: 16
                Layout.topMargin: 4
                clip: true
                model: root.configVersions
                delegate: Rectangle {
                    width: ListView.view.width
                    height: 34
                    color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                    RowLayout {
                        anchors.fill: parent
                        spacing: 8
                        Text {
                            Layout.preferredWidth: 44
                            text: "v" + modelData.version
                            color: Theme.text
                            font.pixelSize: Theme.fontSmall
                            font.family: Theme.fontMono
                        }
                        Text {
                            Layout.preferredWidth: 140
                            text: String(modelData.sha256 || "").substring(0, 12)
                            color: Theme.textDim
                            font.pixelSize: Theme.fontMicro
                            font.family: Theme.fontMono
                        }
                        Text {
                            Layout.preferredWidth: 64
                            text: String(modelData.size || 0) + " B"
                            color: Theme.textDim
                            font.pixelSize: Theme.fontMicro
                        }
                        Text {
                            Layout.preferredWidth: 80
                            text: modelData.created_by || "-"
                            color: Theme.textDim
                            font.pixelSize: Theme.fontMicro
                            elide: Text.ElideRight
                        }
                        Text {
                            Layout.preferredWidth: 66
                            text: root.fmtTime(modelData.created_at)
                            color: Theme.textDim
                            font.pixelSize: Theme.fontMicro
                            font.family: Theme.fontMono
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 4
                            HwmButton {
                                text: "载入编辑"
                                small: true
                                onClicked: root.loadConfigVersion(modelData.version)
                            }
                            HwmButton {
                                text: "回滚"
                                small: true
                                danger: true
                                enabled: root.can("config.write")
                                onClicked: root.rollbackConfigVersion(modelData.version, root.configPath)
                            }
                        }
                    }
                    Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                }
            }
            Text {
                visible: root.configVersions.length === 0
                Layout.fillWidth: true
                Layout.preferredHeight: 60
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                text: "该配置文件尚无历史版本"
                color: Theme.textMuted
                font.pixelSize: Theme.fontSmall
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 16
                Layout.rightMargin: 16
                Layout.topMargin: 10
                Layout.bottomMargin: 14
                spacing: 8
                Text {
                    Layout.fillWidth: true
                    text: "载入历史版本仅填入编辑器，需点击「保存并下发」生效；回滚会重新下发该版本。"
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontMicro
                    elide: Text.ElideRight
                }
                HwmButton {
                    text: "关闭"
                    small: true
                    onClicked: configHistoryPopup.close()
                }
            }
        }
    }
}
