import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import "js/ConfigUtils.js" as ConfigUtils
import "."

ApplicationWindow {
    id: root
    visible: true
    width: 1320
    height: 840
    minimumWidth: 1120
    minimumHeight: 720
    title: "HWM 主机与工作机管理端"
    color: Theme.bg

    property string apiToken: typeof demoApiToken !== "undefined" ? demoApiToken : ""
    property string sessionToken: ""
    property var userPermissions: ({})
    property bool authRequired: false
    property string authError: ""
    property bool loggedIn: false
    property string confirmDangerCmd: ""
    property string page: "overview"

    property list<var> enrollTokens: []
    property list<var> configs: []
    property string newToken: ""
    property int confirmKillPid: -1

    property string cfgNodeId: ""
    property string cfgOriginal: ""
    property string cfgLoadedPath: ""
    property string cfgReadTaskId: ""
    property int cfgReadTries: 0
    property string cfgApplyTaskId: ""
    property int cfgApplyTries: 0
    property bool cfgBusy: false
    property string cfgStatusText: ""
    property string cfgDiffSummary: "无变更"
    property list<var> cfgDiffLines: []
    property list<var> cfgServices: []
    property var cfgServiceOptions: [{ name: "", label: "不重启服务" }]
    property bool cfgFormMode: false
    property string cfgFormatLabel: "未解析"
    property string cfgLineEnding: "\n"
    property list<var> cfgFields: []
    property list<var> cfgFormRows: []
    property list<var> serviceProfiles: []
    property list<var> cfgProfileOptions: [{ id: "", label: "自定义路径" }]
    property string cfgProfileId: ""
    property list<var> cfgProfileFields: []
    property string cfgValidationError: ""
    property list<var> cfgVersions: []
    property int cfgVersionConfirm: -1
    property bool cfgRollbackPending: false
    property bool svcEditHasProfile: false

    property string cfgLoadedSha: ""
    property string cfgReadNodeId: ""
    property string cfgReadPath: ""
    property string cfgApplyNodeId: ""
    property string cfgApplyPath: ""
    property string cfgApplyExpectSha: ""
    property string cfgVerifyExpectSha: ""
    property list<var> cfgWarnings: []
    property string cfgProfileNote: ""
    property string cfgProfileService: ""
    property bool cfgProfileReadOnly: false
    property string cfgProfileReadOnlyReason: ""
    property bool cfgProfileAdminOnly: false
    property list<var> cfgAllowedRoots: []
    property list<var> cfgNodeRecords: []
    property bool cfgRecordsAllNodes: false
    property list<var> cfgRecentPaths: []
    property string cfgPathError: ""
    property bool cfgRecordDrift: false
    property string cfgObservedInfo: ""
    property bool cfgConfirmOpen: false
    property string cfgConfirmMode: ""
    property string cfgConfirmTitle: ""
    property string cfgConfirmPath: ""
    property string cfgConfirmService: ""
    property int cfgConfirmVersion: 0
    property string cfgConfirmContent: ""
    property string cfgConfirmSummary: ""
    property list<var> cfgConfirmDiffLines: []
    property list<var> cfgConfirmWarnings: []
    property string cfgConfirmNote: ""
    property bool cfgConfirmCanRestart: false
    property list<var> svcPickOptions: []
    property string svcPickQuery: ""
    property bool cfgReady: false

    // UX-03/04/06/07 状态：持久结果与时间线、草稿暂存、右侧标签页、记录确认
    property string cfgLastResultTitle: ""
    property string cfgLastResultDetail: ""
    property bool cfgLastResultOk: true
    property string cfgLastResultTime: ""
    property list<var> cfgTimeline: []
    property string cfgRightTab: "records"
    property var cfgDraftStash: ({})
    property bool cfgDraftRestored: false
    property string cfgDraftRestoreTime: ""
    property string cfgPathPrev: ""
    property var cfgPendingRecord: null
    property bool cfgDiffWrap: true
    // 请求去重与失败退避 (INT-02/03)
    property var _pendingGets: ({})
    property int apiFailStreak: 0
    property int pollBackoffMs: 0
    property var cfgRetryAction: null

    property list<var> nodes: []
    property string selectedNodeId: ""
    property bool nodeSelected: false
    property string snName: ""
    property string snStatus: ""
    property string snType: ""
    property string snGroup: ""
    property string snLabels: ""
    property int snPolicyVersion: 0
    property bool snPolicySynced: false
    property list<var> metricsHistory: []
    property list<var> processes: []
    property list<var> services: []
    property list<var> serviceTargets: []
    property bool serviceAutoReconcile: true
    property int serviceIntervalSec: 15
    property bool svcEditIsNew: true
    property string svcEditError: ""
    property real detailCpu: 0
    property real detailMem: 0
    property real detailDisk: 0
    property real detailLoad: 0
    property real detailRx: 0
    property real detailTx: 0

    property list<var> alerts: []
    property list<var> auditLogs: []
    property int ovNodesTotal: 0
    property int ovNodesOnline: 0
    property int ovNodesOffline: 0
    property int ovAlertsFiring: 0
    property list<var> ovFiringAlerts: []
    property list<var> ovRecentAudit: []
    property list<var> policyVersions: []
    property string policyText: ""
    property int policyVersion: 0
    property int policyBaseVersion: 0
    property string policyStatus: ""
    property bool policyDirty: false
    property string policyScope: "global"
    property string policyScopeId: "global"
    property var policyData: null
    property bool policyHasOverride: false
    property bool policyRemoveConfirm: false
    property list<var> policyGroupOptions: []
    property list<var> policyNodeOptions: []
    property list<var> policyTargetOptions: [{ id: "global", label: "全局" }]
    property list<var> commands: []
    property string cmdNodeId: ""
    property string dlVideoStart: ""
    property string dlVideoStop: ""
    property string dlVideoStatus: ""
    property string dlDataStart: ""
    property string dlDataStop: ""
    property string dlDataStatus: ""
    property bool dlVideoLoaded: false
    property bool dlVideoEnabled: true
    property string dlVideoSummary: ""
    property bool dlDataLoaded: false
    property bool dlDataEnabled: true
    property string dlDataSummary: ""

    property string activeCommandId: ""
    property string cmdOutput: ""
    property string cmdStatus: ""
    property int cmdExitCode: -999
    property string cmdError: ""

    property string auditVerifyText: ""
    property bool auditVerifyOk: false
    property string toastText: ""
    property bool showToast: false
    property bool networkDown: false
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
        if (key === "policies") return "policy.read";
        if (key === "audit") return "audit.read";
        return "node.read";
    }

    function checkAuth() {
        api("GET", "/api/v1/auth/me", {}, function(code, data) {
            if (code === 200) {
                root.authRequired = false;
                root.loggedIn = true;
                root.userPermissions = data.permissions || ({});
                if (!root.can(root.navPerm(root.page)))
                    root.page = "overview";
                root.refreshAll();
            } else if (code === 401) {
                root.authRequired = true;
                root.loggedIn = false;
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
            overview: "运行总览", nodes: "节点管理", enroll: "节点纳管",
            commands: "远程命令", configs: "配置下发", policies: "下行策略",
            audit: "审计日志", alerts: "告警中心"
        };
        return titles[key] || "运行总览";
    }

    function pctColor(v) {
        var n = Number(v) || 0;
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

    function configStateText(s) {
        if (s === "pending") return "待应用";
        if (s === "applied") return "已应用";
        if (s === "drift") return "已漂移";
        if (s === "missing") return "缺失";
        if (s === "failed") return "失败";
        if (s === "observed") return "已读取";
        if (s === "rolled_back") return "已回滚";
        return s || "-";
    }

    function configStateColor(s) {
        if (s === "applied") return Theme.success;
        if (s === "observed") return Theme.accent;
        if (s === "drift") return Theme.warning;
        if (s === "pending" || s === "rolled_back") return Theme.textDim;
        return Theme.danger;
    }

    function configTone(s) {
        if (s === "applied" || s === "succeeded") return "success";
        if (s === "observed" || s === "stopped") return "accent";
        if (s === "drift" || s === "pending" || s === "dispatched") return "warning";
        if (s === "failed" || s === "missing" || s === "timeout") return "danger";
        return "muted";
    }

    function nodeStatusTone(s) {
        if (s === "online" || s === "running") return "success";
        if (s === "pending") return "warning";
        if (s === "offline" || s === "stopped") return "muted";
        return "danger";
    }

    function cfgCurrentNodeStatus() {
        if (cfgNodeCombo.currentIndex >= 0 && cfgNodeCombo.currentIndex < root.nodes.length)
            return String(root.nodes[cfgNodeCombo.currentIndex].status || "");
        return "";
    }

    function cfgCurrentNodeTone() {
        return root.nodeStatusTone(root.cfgCurrentNodeStatus());
    }

    // ---------------- 配置模块辅助函数 ----------------

    // 本地信任模式：无角色体系，全部按最高权限处理
    function canWriteConfig() {
        return true;
    }

    function isAdminRole() {
        return true;
    }

    function normalizeServiceName(name) {
        var s = String(name || "").trim();
        if (s.length > 8 && s.substring(s.length - 8) === ".service")
            s = s.substring(0, s.length - 8);
        return s;
    }

    function normalizePathText(p) {
        return ConfigUtils.normalizePathText(p);
    }

    function validateConfigPath() {
        return ConfigUtils.validateConfigPath(cfgPath ? cfgPath.text : "", root.cfgAllowedRoots);
    }

    function onCfgPathEdited() {
        if (!root.cfgReady)
            return;
        var p = cfgPath ? cfgPath.text.trim() : "";
        if (p !== root.cfgPathPrev) {
            if (root.cfgIsDirty()) {
                var oldPath = root.cfgPathPrev !== "" ? root.cfgPathPrev : root.cfgLoadedPath;
                root.stashConfigDraft(root.cfgNodeId, oldPath);
                root.resetLoadedConfig();
            } else if (root.cfgLoadedPath !== "" && p !== root.cfgLoadedPath) {
                root.resetLoadedConfig();
            }
            root.cfgPathPrev = p;
            root.maybeRestoreConfigDraft();
        }
        root.cfgPathError = root.validateConfigPath();
        root.updateCfgBaselineInfo();
    }

    function resetLoadedConfig() {
        cfgReadTimer.stop();
        cfgApplyTimer.stop();
        root.cfgReadTaskId = "";
        root.cfgApplyTaskId = "";
        root.cfgBusy = false;
        root.cfgStatusText = "";
        root.cfgOriginal = "";
        root.cfgLoadedSha = "";
        root.cfgLoadedPath = "";
        root.cfgFields = [];
        root.cfgFormRows = [];
        root.cfgFormMode = false;
        root.cfgFormatLabel = "未解析";
        root.cfgLineEnding = "\n";
        root.cfgVersions = [];
        root.cfgVersionConfirm = -1;
        root.cfgValidationError = "";
        root.cfgWarnings = [];
        root.cfgDiffLines = [];
        root.cfgDiffSummary = "无变更";
        root.cfgRollbackPending = false;
        root.cfgVerifyExpectSha = "";
        root.cfgObservedInfo = "";
        root.cfgRecordDrift = false;
        root.cfgDraftRestored = false;
        root.cfgDraftRestoreTime = "";
        if (cfgContent && cfgContent.text !== "")
            cfgContent.text = "";
        root.updateCfgBaselineInfo();
    }

    function updateCfgNodeRecords() {
        var list = [];
        if (root.cfgNodeId !== "") {
            for (var i = 0; i < root.configs.length; i++) {
                if (root.configs[i].node_id === root.cfgNodeId)
                    list.push(root.configs[i]);
            }
        }
        root.cfgNodeRecords = list;
    }

    function cfgDriftCount() {
        var list = root.cfgRecordsAllNodes ? root.configs : root.cfgNodeRecords;
        var n = 0;
        for (var i = 0; i < list.length; i++) {
            if (list[i] && list[i].drift)
                n++;
        }
        return n;
    }

    function findConfigRecord(nodeId, path) {
        for (var i = 0; i < root.configs.length; i++) {
            if (root.configs[i].node_id === nodeId && root.configs[i].path === path)
                return root.configs[i];
        }
        return null;
    }

    function updateCfgBaselineInfo() {
        var path = cfgPath ? cfgPath.text.trim() : "";
        var rec = root.findConfigRecord(root.cfgNodeId, path);
        root.cfgRecordDrift = !!(rec && rec.drift);
        if (rec && (rec.has_observed || rec.has_applied)) {
            var parts = [];
            if (rec.has_applied)
                parts.push("上次下发 v" + (rec.version || 0) + " sha=" + String(rec.sha256 || "").substring(0, 8));
            if (rec.has_observed)
                parts.push("节点现状 sha=" + String(rec.observed_sha256 || "").substring(0, 8) + "（" + root.fmtTime(rec.observed_at) + " 读取）");
            if (rec.drift)
                parts.push("已漂移");
            root.cfgObservedInfo = parts.join(" · ");
        } else {
            root.cfgObservedInfo = "";
        }
    }

    function addRecentPath(p) {
        p = String(p || "").trim();
        if (p === "")
            return;
        var list = [p];
        for (var i = 0; i < root.cfgRecentPaths.length && list.length < 20; i++) {
            if (root.cfgRecentPaths[i] !== p)
                list.push(root.cfgRecentPaths[i]);
        }
        root.cfgRecentPaths = list;
    }

    function updateRecentPaths() {
        var list = root.cfgRecentPaths.slice(0);
        var seen = {};
        for (var i = 0; i < list.length; i++)
            seen[list[i]] = true;
        for (var j = 0; j < root.configs.length && list.length < 20; j++) {
            var p = root.configs[j].path;
            if (p && !seen[p]) {
                seen[p] = true;
                list.push(p);
            }
        }
        root.cfgRecentPaths = list;
    }

    function cfgAllowedRootsHint() {
        if (root.cfgAllowedRoots.length === 0)
            return "Agent 仅允许读写启动参数 --allowed-root 内路径；保存前自动备份旧版本。";
        var list = [];
        for (var i = 0; i < root.cfgAllowedRoots.length; i++)
            list.push(root.cfgAllowedRoots[i]);
        return "节点允许根目录：" + list.join("、") + "；保存前自动备份旧版本。";
    }

    function cfgRestartHint() {
        if (root.cfgProfileService === "")
            return "";
        var svc = cfgRestartService ? cfgRestartService.text.trim() : "";
        if (svc === "")
            return "该配置模板修改后需重启 " + root.cfgProfileService + " 才生效；当前留空，保存后不会自动重启";
        if (root.normalizeServiceName(svc) !== root.normalizeServiceName(root.cfgProfileService))
            return "提示：该档案推荐重启 " + root.cfgProfileService + "，当前填写为 " + svc;
        return "保存后将重启 " + root.cfgProfileService + " 并校验运行状态，失败自动回滚";
    }

    function cfgRestartBannerText() {
        var svc = cfgRestartService ? cfgRestartService.text.trim() : "";
        if (svc !== "") {
            var extra = "";
            if (root.cfgProfileService !== "" &&
                    root.normalizeServiceName(svc) !== root.normalizeServiceName(root.cfgProfileService))
                extra = "（与模板推荐服务 " + root.cfgProfileService + " 不同）";
            return "保存后将重启服务：" + svc + extra + "；重启失败将自动回滚到旧配置并恢复服务";
        }
        if (root.cfgProfileService !== "")
            return "未填写重启服务：保存后仅写入文件，不会重启 " + root.cfgProfileService + "，新配置不会立即生效";
        return "";
    }

    function cfgConfigUnchanged() {
        if (root.cfgOriginal === "" || root.cfgLoadedPath === "")
            return false;
        return cfgPath.text.trim() === root.cfgLoadedPath && cfgContent.text === root.cfgOriginal;
    }

    function nowTimeText() {
        var d = new Date();
        function p(n) { return n < 10 ? "0" + n : "" + n; }
        return p(d.getHours()) + ":" + p(d.getMinutes()) + ":" + p(d.getSeconds());
    }

    // 持久化操作结果与时间线：失败详情完整保留，不再截断在 toast 中 (UX-03)
    function cfgLogResult(ok, title, detail) {
        var t = root.nowTimeText();
        var entry = { time: t, ok: !!ok, title: String(title || ""), detail: String(detail || "") };
        var list = [entry];
        for (var i = 0; i < root.cfgTimeline.length && i < 19; i++)
            list.push(root.cfgTimeline[i]);
        root.cfgTimeline = list;
        root.cfgLastResultOk = !!ok;
        root.cfgLastResultTitle = entry.title;
        root.cfgLastResultDetail = entry.detail;
        root.cfgLastResultTime = t;
    }

    // 未保存草稿检测与自动暂存/恢复 (UX-04)
    function cfgIsDirty() {
        if (!cfgContent || cfgContent.text.length === 0)
            return false;
        if (root.cfgOriginal !== "" && cfgContent.text === root.cfgOriginal &&
                cfgPath.text.trim() === root.cfgLoadedPath)
            return false;
        return true;
    }

    function cfgDraftKeyFor(nodeId, p) {
        return String(nodeId || "") + "|" + String(p || "").trim();
    }

    function stashConfigDraft(nodeId, p) {
        if (!root.cfgIsDirty())
            return;
        var targetPath = String(p || "").trim();
        if (targetPath === "")
            targetPath = cfgPath.text.trim();
        var key = root.cfgDraftKeyFor(nodeId, targetPath);
        if (key === "|")
            return;
        var copy = {};
        for (var k in root.cfgDraftStash) {
            if (k !== key)
                copy[k] = root.cfgDraftStash[k];
        }
        copy[key] = {
            content: cfgContent.text,
            original: root.cfgOriginal,
            loadedPath: root.cfgLoadedPath,
            loadedSha: root.cfgLoadedSha,
            profileId: root.cfgProfileId,
            service: cfgRestartService.text,
            nodeId: nodeId,
            path: targetPath,
            time: root.nowTimeText()
        };
        root.cfgDraftStash = copy;
        root.cfgDraftRestored = false;
        root.toast("已自动暂存未保存的草稿");
    }

    function dropConfigDraft(nodeId, p) {
        var key = root.cfgDraftKeyFor(nodeId, p);
        var copy = {};
        var changed = false;
        for (var k in root.cfgDraftStash) {
            if (k !== key)
                copy[k] = root.cfgDraftStash[k];
            else
                changed = true;
        }
        if (changed) {
            root.cfgDraftStash = copy;
            root.cfgDraftRestored = false;
        }
    }

    function maybeRestoreConfigDraft() {
        if (!cfgContent || cfgContent.text.length > 0)
            return;
        var key = root.cfgDraftKeyFor(root.cfgNodeId, cfgPath.text.trim());
        var d = root.cfgDraftStash[key];
        if (!d || !d.content || d.content.length === 0)
            return;
        root.cfgOriginal = d.original || "";
        root.cfgLoadedPath = d.loadedPath || "";
        root.cfgLoadedSha = d.loadedSha || "";
        cfgContent.text = d.content;
        root.parseConfigStructure();
        root.cfgFormMode = root.cfgFields.length > 0;
        root.updateConfigDiff();
        root.cfgDraftRestored = true;
        root.cfgDraftRestoreTime = d.time || "";
        root.cfgWarnings = [];
        root.cfgStatusText = "已恢复未保存草稿（" + (d.time || "") + " 暂存）";
    }

    function discardConfigDraft() {
        root.dropConfigDraft(root.cfgNodeId, cfgPath.text.trim());
        root.cfgDraftRestored = false;
        root.resetLoadedConfig();
        root.updateCfgBaselineInfo();
    }

    // 远程命令页节点选择辅助 (UX-01)
    function cmdSelectedNode() {
        if (root.nodes.length === 0 || cmdNodeCombo.currentIndex < 0 || cmdNodeCombo.currentIndex >= root.nodes.length)
            return null;
        return root.nodes[cmdNodeCombo.currentIndex];
    }

    function cmdSelectedNodeOnline() {
        var n = root.cmdSelectedNode();
        return !!(n && String(n.status || "") === "online");
    }

    function ensureCommandNodeSelection() {
        if (root.nodes.length === 0) {
            root.cmdNodeId = "";
            return;
        }
        var idx = root.preferredOnlineNodeIndex(root.cmdNodeId);
        if (idx < 0)
            return;
        if (cmdNodeCombo.currentIndex !== idx)
            cmdNodeCombo.currentIndex = idx;
        if (root.cmdNodeId !== root.nodes[idx].id) {
            root.cmdNodeId = root.nodes[idx].id;
            root.loadNodePolicy(root.cmdNodeId);
        }
        var n = root.nodes[idx];
        var osName = String(n.os || "").toLowerCase();
        var isWin = osName.indexOf("windows") >= 0 || (osName === "" && n.type === "workstation");
        cmdShell.currentIndex = isWin ? 1 : 0;
    }

    function refreshServicePick() {
        var q = String(root.svcPickQuery || "").trim().toLowerCase();
        var out = [];
        for (var i = 0; i < root.cfgServiceOptions.length; i++) {
            var opt = root.cfgServiceOptions[i];
            var label = String(opt.label || opt.name || "");
            var name = String(opt.name || "");
            if (q === "" || label.toLowerCase().indexOf(q) >= 0 || name.toLowerCase().indexOf(q) >= 0)
                out.push(opt);
        }
        root.svcPickOptions = out;
    }

    function openServicePicker() {
        if (!root.canWriteConfig())
            return;
        root.svcPickQuery = "";
        root.refreshServicePick();
        svcPickPopup.open();
    }

    function collectConfigWarnings() {
        var list = [];
        if (root.cfgProfileId === "vision") {
            var vals = {};
            for (var i = 0; i < root.cfgFields.length; i++)
                vals[root.cfgFields[i].path] = String(root.cfgFields[i].value || "").trim();
            if (vals["UAV_REQUIRE_AUTH"] === "1" && vals["UAV_CTRL_ALLOW"] === "" && vals["UAV_CTRL_TOKEN"] === "")
                list.push("UAV_REQUIRE_AUTH=1 但 UAV_CTRL_ALLOW 与 UAV_CTRL_TOKEN 均为空，控制通道 8765 可能不监听");
        }
        if (cfgRestartService.text.trim() === "" && root.cfgProfileService !== "")
            list.push("未指定重启服务：该配置模板修改后需重启 " + root.cfgProfileService + " 才生效");
        if (root.cfgRecordDrift)
            list.push("节点现状与上次下发不一致（已漂移），保存将覆盖节点上的当前文件");
        return list;
    }

    function toggleTheme() {
        Theme.dark = !Theme.dark;
        if (typeof themeSettings !== "undefined")
            themeSettings.dark = Theme.dark;
        if (chart)
            chart.requestPaint();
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
        root.serviceTargets = [];
        root.services = [];
    }

    function resetOverview() {
        root.ovNodesTotal = 0;
        root.ovNodesOnline = 0;
        root.ovNodesOffline = 0;
        root.ovAlertsFiring = 0;
        root.ovFiringAlerts = [];
        root.ovRecentAudit = [];
    }

    function refreshAll() {
        refreshOverview();
        refreshNodes();
        refreshAlerts();
        refreshCommands();
        refreshConfigs();
        refreshEnrollTokens();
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
                if (root.cmdNodeId !== "") {
                    var cmdFound = false;
                    for (var k = 0; k < root.nodes.length; k++) {
                        if (root.nodes[k].id === root.cmdNodeId) {
                            cmdFound = true;
                            if (cmdNodeCombo.currentIndex !== k)
                                cmdNodeCombo.currentIndex = k;
                            break;
                        }
                    }
                    if (!cmdFound) {
                        root.cmdNodeId = "";
                        if (root.page === "commands")
                            root.refreshCommandNodePolicy();
                    }
                }
                if (root.page === "commands" && root.loggedIn)
                    root.ensureCommandNodeSelection();
                if (root.page === "policies" && root.policyData && !root.policyDirty)
                    root.loadPolicies();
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
            if (code === 200) {
                root.configs = data.configs || [];
                root.updateCfgNodeRecords();
                root.updateRecentPaths();
                root.updateCfgBaselineInfo();
            }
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
        }
    }

    function refreshHeavyForPage() {
        if (!root.loggedIn)
            return;
        if (root.page === "policies")
            root.loadPolicies();
        else if (root.page === "audit")
            root.refreshAudit();
        else if (root.page === "commands")
            root.refreshCommands();
        else if (root.page === "enroll")
            root.refreshEnrollTokens();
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
        } else if (root.page === "commands") {
            root.refreshCommands();
        } else if (root.page === "policies") {
            root.loadPolicies();
        } else if (root.page === "audit") {
            root.refreshAudit();
        } else if (root.page === "alerts") {
            root.refreshAlerts();
        } else if (root.page === "enroll") {
            root.refreshEnrollTokens();
        } else if (root.page === "configs") {
            root.refreshConfigs();
        }
    }

    function loadServiceProfiles() {
        api("GET", "/api/v1/service-profiles", null, function(code, data) {
            if (code !== 200)
                return;
            root.serviceProfiles = data.profiles || [];
            var opts = [{ id: "", label: "自定义路径" }];
            for (var i = 0; i < root.serviceProfiles.length; i++) {
                var p = root.serviceProfiles[i];
                var suffix = p.service ? (" · " + p.service) : "";
                if (p.read_only)
                    suffix += "（只读）";
                else if (p.admin_only)
                    suffix += "（仅管理员）";
                opts.push({ id: p.id, label: p.name + suffix });
            }
            root.cfgProfileOptions = opts;
            if (root.cfgProfileId !== "")
                root.applyProfileSelection(root.cfgProfileId);
        });
    }

    function serviceProfileFor(serviceName) {
        var target = root.normalizeServiceName(serviceName);
        if (target === "")
            return null;
        for (var i = 0; i < root.serviceProfiles.length; i++) {
            if (root.normalizeServiceName(root.serviceProfiles[i].service) === target)
                return root.serviceProfiles[i];
        }
        return null;
    }

    function applyProfileSelection(profileId) {
        var id = profileId || "";
        var oldId = root.cfgProfileId;
        root.cfgProfileId = id;
        root.cfgProfileFields = [];
        root.cfgProfileNote = "";
        root.cfgProfileService = "";
        root.cfgProfileReadOnly = false;
        root.cfgProfileReadOnlyReason = "";
        root.cfgProfileAdminOnly = false;
        root.cfgValidationError = "";
        root.cfgWarnings = [];
        root.cfgVersions = [];
        root.cfgVersionConfirm = -1;
        for (var i = 0; i < root.cfgProfileOptions.length; i++) {
            if (root.cfgProfileOptions[i].id === id) {
                if (cfgProfileCombo.currentIndex !== i)
                    cfgProfileCombo.currentIndex = i;
                break;
            }
        }
        if (id === "") {
            if (oldId !== "")
                root.resetLoadedConfig();
            if (root.cfgFields.length > 0)
                root.rebuildFormRows();
            return;
        }
        for (var j = 0; j < root.serviceProfiles.length; j++) {
            var p = root.serviceProfiles[j];
            if (p.id === id) {
                root.cfgProfileFields = p.fields || [];
                root.cfgProfileNote = p.note || "";
                root.cfgProfileService = p.service || "";
                root.cfgProfileReadOnly = !!p.read_only;
                root.cfgProfileReadOnlyReason = p.read_only_reason || "";
                root.cfgProfileAdminOnly = !!p.admin_only;
                var newPath = p.path || "";
                // 切换档案时必须清空上一目标已读取的内容，避免旧内容覆盖新文件 (CFG-01)
                if (oldId !== id || newPath !== cfgPath.text.trim()) {
                    root.stashConfigDraft(root.cfgNodeId, cfgPath.text.trim());
                    root.resetLoadedConfig();
                }
                if (cfgPath.text !== newPath)
                    cfgPath.text = newPath;
                var svcText = p.service || "";
                if (cfgRestartService.text !== svcText)
                    cfgRestartService.text = svcText;
                root.cfgPathError = root.validateConfigPath();
                root.updateCfgBaselineInfo();
                root.maybeRestoreConfigDraft();
                break;
            }
        }
        if (root.cfgFields.length > 0)
            root.rebuildFormRows();
    }

    function profileFieldFor(f) {
        if (root.cfgProfileFields.length === 0)
            return null;
        var key = f.path && f.path.length > 0
                ? f.path
                : ((f.group && f.group !== "基础") ? f.group + "." + f.label : f.label);
        for (var i = 0; i < root.cfgProfileFields.length; i++) {
            if (root.cfgProfileFields[i].key === key)
                return root.cfgProfileFields[i];
        }
        return null;
    }

    function profileFieldHelp(pf) {
        if (!pf)
            return "";
        var parts = [];
        if (pf.help)
            parts.push(String(pf.help));
        if (pf.link_tip)
            parts.push("关联：" + String(pf.link_tip));
        return parts.join("；");
    }

    function validateProfileValue(pf, value) {
        var v = String(value === undefined || value === null ? "" : value).trim();
        if (pf.required && v.length === 0)
            return pf.label + " 不能为空";
        if (pf.type === "int") {
            if (!/^-?\d+$/.test(v))
                return pf.label + " 必须是整数";
            var n = parseInt(v, 10);
            if (pf.min !== undefined && pf.min !== null && n < pf.min)
                return pf.label + " 不能小于 " + pf.min;
            if (pf.max !== undefined && pf.max !== null && n > pf.max)
                return pf.label + " 不能大于 " + pf.max;
        } else if (pf.type === "enum") {
            var opts = pf.options || [];
            var found = false;
            for (var i = 0; i < opts.length; i++) {
                if (String(opts[i]) === v) {
                    found = true;
                    break;
                }
            }
            if (!found)
                return pf.label + " 必须是可选值之一";
        }
        return "";
    }

    function validateConfigContent() {
        var text = cfgContent.text;
        if (text.length > 1048576)
            return "配置内容超过 1 MB 上限（当前 " + text.length + " 字节）";
        var trimmed = text.trim();
        if (trimmed.length === 0)
            return "配置内容为空";
        if (trimmed.charAt(0) === "{" || trimmed.charAt(0) === "[") {
            try {
                JSON.parse(text);
            } catch (e) {
                return "JSON 格式不合法，请修正后再保存";
            }
        }
        var fmt = "";
        for (var pi = 0; pi < root.serviceProfiles.length; pi++) {
            if (root.serviceProfiles[pi].id === root.cfgProfileId) {
                fmt = root.serviceProfiles[pi].format || "";
                break;
            }
        }
        var syntaxErr = root.validateTextSyntax(text, fmt);
        if (syntaxErr !== "")
            return syntaxErr;
        if (root.cfgProfileFields.length === 0)
            return "";
        if (!root.cfgFormMode)
            root.parseConfigStructure();
        for (var i = 0; i < root.cfgFields.length; i++) {
            var pf = root.profileFieldFor(root.cfgFields[i]);
            if (!pf)
                continue;
            var err = root.validateProfileValue(pf, root.cfgFields[i].value);
            if (err !== "")
                return err;
        }
        return "";
    }

    function validateTextSyntax(text, fmt) {
        return ConfigUtils.validateTextSyntax(text, fmt);
    }

    function loadConfigVersions() {
        var nodeId = root.cfgNodeId;
        var path = root.cfgLoadedPath || cfgPath.text.trim();
        if (nodeId === "" || path === "") {
            root.cfgVersions = [];
            return;
        }
        api("GET", "/api/v1/configs/versions?node_id=" + encodeURIComponent(nodeId) +
            "&path=" + encodeURIComponent(path), null, function(code, data) {
            if (code === 200 && root.cfgNodeId === nodeId && (root.cfgLoadedPath || cfgPath.text.trim()) === path)
                root.cfgVersions = data.versions || [];
        });
    }

    function rollbackConfig(version) {
        if (root.cfgBusy)
            return;
        if (!root.canWriteConfig()) {
            root.cfgLogResult(false, "无权限回滚", "当前角色为只读，不能执行配置回滚");
            root.toast("只读角色不能回滚配置");
            return;
        }
        var nodeId = root.cfgNodeId;
        var path = root.cfgLoadedPath || cfgPath.text.trim();
        if (nodeId === "" || path === "") {
            root.toast("请先读取配置文件");
            return;
        }
        root.cfgStatusText = "正在加载历史版本 v" + version + "…";
        api("GET", "/api/v1/configs/versions/content?node_id=" + encodeURIComponent(nodeId) +
            "&path=" + encodeURIComponent(path) + "&version=" + encodeURIComponent(String(version)),
            null, function(code, data) {
                root.cfgStatusText = "";
                if (code !== 200 || typeof data.content !== "string") {
                    root.cfgLogResult(false, "加载历史版本失败", (data.message || "加载历史版本失败") + " · v" + version + " · " + path);
                    root.toast(data.message || "加载历史版本失败");
                    return;
                }
                var cur = cfgContent.text || "";
                var diff = root.computeDiff(cur, data.content);
                root.cfgConfirmMode = "rollback";
                root.cfgConfirmTitle = "确认回滚到 v" + version + "？";
                root.cfgConfirmPath = path;
                root.cfgConfirmService = cfgRestartService.text.trim();
                root.cfgConfirmVersion = version;
                root.cfgConfirmContent = data.content;
                root.cfgConfirmDiffLines = diff.lines;
                root.cfgConfirmSummary = diff.summary;
                root.cfgConfirmWarnings = [];
                root.cfgConfirmNote = "回滚会用 v" + version + " 的完整内容覆盖写入目标文件（当前编辑内容将被替换）；" +
                    "服务重启失败时 Agent 会自动回滚到回滚前内容。";
                root.cfgConfirmCanRestart = true;
                root.cfgConfirmOpen = true;
                root.cfgRightTab = "result";
            });
    }

    function doRollback() {
        var version = root.cfgConfirmVersion;
        var nodeId = root.cfgNodeId;
        var path = root.cfgConfirmPath;
        var svc = String(root.cfgConfirmService || "").trim();
        if (svc.length > 0 && !/^[A-Za-z0-9_.@-]{1,128}$/.test(svc)) {
            root.toast("服务名不合法");
            return;
        }
        root.cfgConfirmOpen = false;
        root.cfgBusy = true;
        root.cfgRollbackPending = true;
        root.cfgRetryAction = { kind: "rollback", nodeId: nodeId, path: path, version: version, service: svc };
        root.cfgStatusText = "正在回滚到 v" + version + "…";
        api("POST", "/api/v1/configs/rollback", {
            node_id: nodeId, path: path, version: version, restart_service: svc
        }, function(code, data) {
            if (root.cfgNodeId !== nodeId || cfgPath.text.trim() !== path) {
                root.cfgBusy = false;
                root.cfgRollbackPending = false;
                root.cfgStatusText = "";
                root.refreshConfigs();
                root.toast(data.message || (code === 200 ? "回滚已下发（目标已切换）" : "回滚失败"));
                return;
            }
            if (code === 200) {
                root.cfgWarnings = data.warnings || [];
                root.cfgLogResult(true, "已下发回滚任务",
                    "路径 " + path + " · 回滚到 v" + version + " · 新版本 v" + (data.version || "") +
                    (svc !== "" ? " · 重启服务 " + svc : " · 不重启服务") +
                    (root.cfgWarnings.length > 0 ? "\n告警：" + root.cfgWarnings.join("；") : ""));
                root.toast("已下发回滚任务，等待节点应用");
                root.refreshConfigs();
                if (data.task_id) {
                    root.cfgApplyTaskId = String(data.task_id);
                    root.cfgApplyNodeId = nodeId;
                    root.cfgApplyPath = path;
                    root.cfgApplyExpectSha = String(data.sha256 || "");
                    root.cfgApplyTries = 0;
                    cfgApplyTimer.restart();
                } else {
                    root.cfgBusy = false;
                    root.cfgStatusText = "";
                    root.cfgRollbackPending = false;
                }
            } else {
                root.cfgBusy = false;
                root.cfgRollbackPending = false;
                root.cfgStatusText = "";
                root.cfgLogResult(false, "回滚下发失败", "路径 " + path + " · v" + version + "\n" + (data.message || "回滚失败"));
                root.toast(data.message || "回滚失败");
            }
        });
    }

    function openServiceConfig(serviceName) {
        var profile = root.serviceProfileFor(serviceName);
        if (!profile) {
            root.toast("该服务暂无配置档案");
            return;
        }
        root.page = "configs";
        var idx = -1;
        for (var i = 0; i < root.nodes.length; i++) {
            if (root.nodes[i].id === root.selectedNodeId) {
                idx = i;
                break;
            }
        }
        if (idx >= 0) {
            cfgNodeCombo.currentIndex = idx;
            root.onCfgNodeChanged(idx);
        }
        root.applyProfileSelection(profile.id);
        root.readConfig();
    }

    function refreshEnrollTokens() {
        api("GET", "/api/v1/enrollment-tokens", null, function(code, data) {
            if (code === 200)
                root.enrollTokens = data.tokens || [];
        });
    }

    function nodeAction(id, action) {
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
        api("DELETE", "/api/v1/enrollment-tokens/" + encodeURIComponent(id), null, function(code, data) {
            if (code === 200) {
                root.toast("令牌已撤销");
                root.refreshEnrollTokens();
            } else {
                root.toast(data.message || "撤销失败");
            }
        });
    }

    function onCfgNodeChanged(index) {
        if (index < 0 || index >= root.nodes.length) {
            root.cfgNodeId = "";
            root.cfgServices = [];
            root.cfgServiceOptions = [{ name: "", label: "不重启服务" }];
            root.cfgAllowedRoots = [];
            root.cfgNodeRecords = [];
            root.resetLoadedConfig();
            return;
        }
        var id = root.nodes[index].id;
        if (root.cfgNodeId !== id) {
            // 切换节点前先暂存未保存草稿，再清空上一节点已读取的内容与在途任务 (CFG-01/CFG-12/UX-04)
            root.stashConfigDraft(root.cfgNodeId, cfgPath.text.trim());
            root.resetLoadedConfig();
            root.cfgNodeId = id;
            root.cfgAllowedRoots = [];
            root.cfgNodeRecords = [];
            root.updateCfgNodeRecords();
            root.updateCfgBaselineInfo();
            root.maybeRestoreConfigDraft();
        }
        root.cfgNodeId = id;
        api("GET", "/api/v1/nodes/" + encodeURIComponent(id), null, function(code, data) {
            if (code === 200 && data.node && root.cfgNodeId === id) {
                var svcs = data.node.services || [];
                root.cfgServices = svcs;
                var opts = [{ name: "", label: "不重启服务" }];
                for (var i = 0; i < svcs.length; i++) {
                    if (svcs[i] && svcs[i].name) {
                        var st = root.statusText(svcs[i].status);
                        opts.push({ name: svcs[i].name, label: svcs[i].name + (st && st !== "-" ? "（" + st + "）" : "") });
                    }
                }
                root.cfgServiceOptions = opts;
                root.cfgAllowedRoots = data.node.allowed_roots || [];
                root.cfgPathError = root.validateConfigPath();
            }
        });
    }

    function readConfig(verify, expectSha) {
        if (root.cfgBusy)
            return;
        if (cfgNodeCombo.currentIndex < 0 || cfgNodeCombo.currentIndex >= root.nodes.length) {
            root.toast("请先选择节点");
            return;
        }
        var path = cfgPath.text.trim();
        var perr = root.validateConfigPath();
        root.cfgPathError = perr;
        if (perr !== "") {
            root.toast(perr);
            return;
        }
        var node = root.nodes[cfgNodeCombo.currentIndex];
        if (node && String(node.status || "") !== "online") {
            root.toast("目标节点 " + (node.name || "") + " 不在线，可在文件清单中加载最近快照");
            return;
        }
        var nodeId = node.id;
        var checkSha = (verify === true) ? String(expectSha || "") : "";
        if (checkSha === "")
            root.stashConfigDraft(nodeId, path);
        root.resetLoadedConfig();
        root.cfgNodeId = nodeId;
        root.cfgReadNodeId = nodeId;
        root.cfgReadPath = path;
        root.cfgVerifyExpectSha = checkSha;
        root.updateCfgNodeRecords();
        root.cfgBusy = true;
        root.cfgRetryAction = { kind: "read", nodeId: nodeId, path: path };
        root.cfgStatusText = checkSha !== "" ? "正在回读校验配置…" : "正在读取现有配置…";
        api("POST", "/api/v1/nodes/" + encodeURIComponent(nodeId) + "/configs/read", { path: path }, function(code, data) {
            // 上下文已切换则丢弃响应 (CFG-12)
            if (root.cfgNodeId !== nodeId || cfgPath.text.trim() !== path)
                return;
            if (code === 202 && data.task_id) {
                root.cfgReadTaskId = String(data.task_id);
                root.cfgReadTries = 0;
                root.cfgStatusText = "等待节点读取配置…";
                cfgReadTimer.restart();
            } else {
                root.cfgBusy = false;
                root.cfgStatusText = "";
                root.cfgLogResult(false, "读取配置失败", (data.message || "读取配置失败") + " · 路径 " + path);
                root.maybeRestoreConfigDraft();
                root.toast(data.message || "读取配置失败");
            }
        });
    }

    function pollConfigRead() {
        if (root.cfgReadTaskId === "")
            return;
        root.cfgReadTries += 1;
        if (root.cfgReadTries > 40) {
            cfgReadTimer.stop();
            root.cfgReadTaskId = "";
            root.cfgBusy = false;
            root.cfgStatusText = "";
            root.cfgLogResult(false, "读取配置超时", "等待节点返回超时（路径 " + root.cfgReadPath + "），请确认节点在线与网络状态");
            root.toast("读取配置超时，请确认节点在线");
            return;
        }
        var taskId = root.cfgReadTaskId;
        var reqNodeId = root.cfgReadNodeId;
        var reqPath = root.cfgReadPath;
        api("GET", "/api/v1/tasks/" + encodeURIComponent(taskId), null, function(code, data) {
            if (root.cfgReadTaskId !== taskId)
                return;
            // 发起任务后切换了节点/路径：丢弃旧任务结果 (CFG-12)
            if (root.cfgNodeId !== reqNodeId || cfgPath.text.trim() !== reqPath) {
                cfgReadTimer.stop();
                root.cfgReadTaskId = "";
                root.cfgBusy = false;
                root.cfgStatusText = "";
                return;
            }
            if (code === 0) {
                root.cfgStatusText = "查询读取任务超时，正在重试（第 " + root.cfgReadTries + " 次）…";
                return;
            }
            if (code !== 200 || !data.task)
                return;
            var t = data.task;
            var st = String(t.status || "");
            if (st === "pending" || st === "dispatched")
                return;
            cfgReadTimer.stop();
            root.cfgReadTaskId = "";
            root.cfgBusy = false;
            if (st === "succeeded") {
                var parsed = null;
                try {
                    parsed = JSON.parse(t.result || "{}");
                } catch (e) {
                    parsed = null;
                }
                if (parsed && typeof parsed.content === "string") {
                    root.cfgOriginal = parsed.content;
                    root.cfgLoadedPath = parsed.path || reqPath;
                    root.cfgLoadedSha = String(parsed.sha256 || "");
                    cfgContent.text = parsed.content;
                    root.parseConfigStructure();
                    root.cfgFormMode = root.cfgFields.length > 0;
                    root.updateConfigDiff();
                    root.addRecentPath(root.cfgLoadedPath);
                    root.cfgStatusText = "已读取现有配置（" + (parsed.size || parsed.content.length) + " 字节）";
                    root.cfgRetryAction = null;
                    root.loadConfigVersions();
                    root.dropConfigDraft(reqNodeId, root.cfgLoadedPath);
                    root.cfgDraftRestored = false;
                    if (root.cfgVerifyExpectSha !== "") {
                        var expect = root.cfgVerifyExpectSha;
                        root.cfgVerifyExpectSha = "";
                        if (root.cfgLoadedSha === expect) {
                            root.cfgStatusText = "已回读校验：节点实际内容与本次下发一致";
                            root.cfgLogResult(true, "回读校验一致", "节点 " + reqNodeId + " · 路径 " + root.cfgLoadedPath + " · sha256=" + root.cfgLoadedSha);
                            root.toast("配置已生效，回读校验一致");
                        } else {
                            root.cfgStatusText = "回读校验不一致：节点实际内容与本次下发不一致，请检查";
                            root.cfgLogResult(false, "回读校验不一致",
                                "路径 " + root.cfgLoadedPath + "\n期望 sha256=" + expect + "\n实际 sha256=" + root.cfgLoadedSha);
                            root.toast("回读校验不一致，请检查节点状态");
                        }
                    } else {
                        root.cfgLogResult(true, "读取配置成功",
                            "节点 " + reqNodeId + " · 路径 " + root.cfgLoadedPath + "\n大小 " + (parsed.size || parsed.content.length) + " 字节 · sha256=" + root.cfgLoadedSha);
                        root.toast("已读取现有配置");
                    }
                    root.refreshConfigs();
                } else {
                    root.cfgStatusText = "";
                    root.cfgLogResult(false, "读取结果解析失败", "节点返回内容无法解析为配置详情（任务 " + taskId + "）");
                    root.toast("读取结果解析失败");
                }
            } else {
                root.cfgStatusText = "";
                var readErr = String(t.result || "未知错误");
                root.cfgLogResult(false, "读取配置失败", "路径 " + reqPath + "\n" + readErr);
                root.toast("读取失败：" + readErr);
            }
        });
    }

    function loadObservedSnapshot(nodeId, path) {
        if (nodeId === "" || path === "")
            return;
        api("GET", "/api/v1/configs/observed?node_id=" + encodeURIComponent(nodeId) +
            "&path=" + encodeURIComponent(path), null, function(code, data) {
                if (code !== 200 || !data.observed) {
                    root.toast("节点不在线，且暂无该文件的读取快照");
                    return;
                }
                var obs = data.observed;
                for (var i = 0; i < root.nodes.length; i++) {
                    if (root.nodes[i].id === nodeId) {
                        cfgNodeCombo.currentIndex = i;
                        root.onCfgNodeChanged(i);
                        break;
                    }
                }
                root.resetLoadedConfig();
                if (cfgPath.text !== path)
                    cfgPath.text = path;
                root.dropConfigDraft(nodeId, path);
                root.cfgOriginal = obs.content || "";
                root.cfgLoadedPath = path;
                root.cfgLoadedSha = String(obs.sha256 || "");
                cfgContent.text = obs.content || "";
                root.parseConfigStructure();
                root.cfgFormMode = root.cfgFields.length > 0;
                root.updateConfigDiff();
                root.cfgStatusText = "已加载最近读取快照（" + root.fmtTime(obs.observed_at) + "，" +
                    (obs.size || 0) + " 字节，节点离线）";
                root.loadConfigVersions();
                root.updateCfgBaselineInfo();
                root.cfgLogResult(true, "加载读取快照", "节点 " + nodeId + " · 路径 " + path + "\n读取时间 " +
                    root.fmtTime(obs.observed_at) + " · sha256=" + root.cfgLoadedSha);
                root.toast("已加载最近一次读取的快照");
            });
    }

    function computeDiff(origText, curText) {
        return ConfigUtils.computeDiff(origText, curText);
    }

    function updateConfigDiff() {
        var orig = root.cfgOriginal || "";
        var cur = cfgContent ? cfgContent.text : "";
        if (orig === cur) {
            root.cfgDiffLines = [];
            root.cfgDiffSummary = "无变更";
            return;
        }
        var diff = root.computeDiff(orig, cur);
        root.cfgDiffLines = diff.lines;
        root.cfgDiffSummary = diff.summary;
    }

    function parseConfigStructure() {
        var text = cfgContent ? cfgContent.text : "";
        var parsed = ConfigUtils.parseConfigStructure(text);
        root.cfgFields = parsed.fields || [];
        root.cfgFormatLabel = parsed.formatLabel || "未解析";
        root.cfgLineEnding = parsed.lineEnding || "\n";
        root.cfgFormRows = [];
        if (parsed.rebuild)
            root.rebuildFormRows();
    }

    function rebuildFormRows() {
        var rows = [];
        var lastGroup = "";
        for (var i = 0; i < root.cfgFields.length; i++) {
            var f = root.cfgFields[i];
            var pf = root.profileFieldFor(f);
            var group = (pf && pf.group) ? pf.group : f.group;
            if (group !== lastGroup) {
                rows.push({ type: "group", title: group });
                lastGroup = group;
            }
            var enumModel = [];
            var enumIndex = 0;
            if (pf && pf.type === "enum") {
                var opts = pf.options || [];
                var labels = pf.option_labels || [];
                for (var k = 0; k < opts.length; k++) {
                    enumModel.push({ value: String(opts[k]), label: k < labels.length ? String(labels[k]) : String(opts[k]) });
                    if (String(opts[k]) === String(f.value))
                        enumIndex = k;
                }
            }
            rows.push({
                type: "field", fieldIndex: i,
                label: pf ? pf.label : f.label,
                value: f.value, kind: f.kind,
                profileType: pf ? pf.type : "",
                enumModel: enumModel, enumIndex: enumIndex,
                help: root.profileFieldHelp(pf),
                required: pf ? !!pf.required : false
            });
        }
        root.cfgFormRows = rows;
    }

    function jsonIndentOf(text) {
        var lines = text.split(/\r?\n/);
        for (var i = 1; i < lines.length; i++) {
            var m = /^([ \t]+)\S/.exec(lines[i]);
            if (m)
                return m[1];
        }
        return "  ";
    }

    function updateJsonField(path, value, kind) {
        var obj = null;
        try {
            obj = JSON.parse(cfgContent.text);
        } catch (e) {
            root.toast("当前内容不是合法 JSON");
            return false;
        }
        var indent = root.jsonIndentOf(cfgContent.text);
        var hadNewline = cfgContent.text.length > 0 && cfgContent.text.charAt(cfgContent.text.length - 1) === "\n";
        var val;
        if (kind === "number")
            val = Number(value);
        else if (kind === "boolean")
            val = value === "true";
        else if (kind === "json") {
            try {
                val = JSON.parse(value);
            } catch (e) {
                return false;
            }
        } else
            val = value;
        if (path === "") {
            obj = val;
        } else {
            var parts = path.split(".");
            var cur = obj;
            for (var i = 0; i < parts.length - 1; i++) {
                if (cur === null || typeof cur !== "object")
                    return false;
                cur = cur[parts[i]];
            }
            if (cur === null || typeof cur !== "object")
                return false;
            cur[parts[parts.length - 1]] = val;
        }
        cfgContent.text = JSON.stringify(obj, null, indent) + (hadNewline ? "\n" : "");
        return true;
    }

    function updateLineField(f, value) {
        var lines = cfgContent.text.split(/\r?\n/);
        if (f.line < 0 || f.line >= lines.length)
            return false;
        var raw = f.quote !== "" ? (f.quote + value + f.quote) : value;
        lines[f.line] = f.prefix + raw + f.suffix;
        cfgContent.text = lines.join(root.cfgLineEnding || "\n");
        return true;
    }

    function updateConfigField(index, value) {
        if (index < 0 || index >= root.cfgFields.length)
            return;
        var f = root.cfgFields[index];
        var v = value;
        if (f.kind === "number") {
            v = value.trim();
            if (!/^-?\d+(\.\d+)?([eE][+-]?\d+)?$/.test(v)) {
                root.toast("请输入合法数字");
                root.parseConfigStructure();
                return;
            }
        } else if (f.kind === "json") {
            try {
                JSON.parse(value);
            } catch (e) {
                root.toast("JSON 值不合法");
                root.parseConfigStructure();
                return;
            }
        }
        var pf = root.profileFieldFor(f);
        if (pf) {
            var perr = root.validateProfileValue(pf, v);
            if (perr !== "") {
                root.cfgValidationError = perr;
                root.toast(perr);
                root.parseConfigStructure();
                return;
            }
        }
        root.cfgValidationError = "";
        var ok = root.cfgFormatLabel === "JSON" ? root.updateJsonField(f.path, v, f.kind) : root.updateLineField(f, v);
        if (!ok) {
            root.toast("字段更新失败");
            return;
        }
        root.updateConfigDiff();
    }

    function switchConfigMode(formMode) {
        if (formMode) {
            root.parseConfigStructure();
            if (root.cfgFields.length === 0) {
                root.cfgFormMode = false;
                root.toast(root.cfgFormatLabel === "JSON 解析失败" ? "内容不是合法 JSON，请切换到「文本编辑」检查" : "该文件暂不支持表单编辑，请切换到「文本编辑」直接修改");
                return;
            }
        }
        root.cfgFormMode = formMode;
    }

    function applyConfig() {
        if (root.cfgBusy)
            return;
        if (!root.canWriteConfig()) {
            root.toast("只读角色不能保存配置");
            return;
        }
        if (root.cfgProfileReadOnly) {
            root.toast(root.cfgProfileReadOnlyReason || "该配置模板为只读");
            return;
        }
        if (root.cfgProfileAdminOnly && !root.isAdminRole()) {
            root.toast("该配置模板属于系统敏感路径，仅管理员可保存");
            return;
        }
        if (root.nodes.length === 0 || cfgNodeCombo.currentIndex < 0) {
            root.toast("请先选择节点");
            return;
        }
        var node = root.nodes[cfgNodeCombo.currentIndex];
        var path = cfgPath.text.trim();
        var perr = root.validateConfigPath();
        root.cfgPathError = perr;
        if (perr !== "") {
            root.toast(perr);
            return;
        }
        var svc = cfgRestartService.text.trim();
        if (svc.length > 0 && !/^[A-Za-z0-9_.@-]{1,128}$/.test(svc)) {
            root.toast("服务名不合法");
            return;
        }
        if (root.cfgConfigUnchanged()) {
            root.toast("配置内容未修改，无需保存");
            return;
        }
        var verr = root.validateConfigContent();
        if (verr !== "") {
            root.cfgValidationError = verr;
            root.toast(verr);
            return;
        }
        root.cfgValidationError = "";
        var warnings = root.collectConfigWarnings();
        root.cfgWarnings = warnings;
        var hasBaseline = root.cfgLoadedPath === path && root.cfgOriginal !== "";
        var curText = hasBaseline ? root.cfgOriginal : "";
        var diff = root.computeDiff(curText, cfgContent.text);
        root.cfgConfirmMode = "apply";
        root.cfgConfirmTitle = "确认下发配置？";
        root.cfgConfirmPath = path;
        root.cfgConfirmService = svc;
        root.cfgConfirmVersion = 0;
        root.cfgConfirmContent = cfgContent.text;
        root.cfgConfirmDiffLines = hasBaseline ? diff.lines : [];
        root.cfgConfirmSummary = hasBaseline ? diff.summary : "新建/覆盖写入（未读取原文件）";
        root.cfgConfirmWarnings = warnings;
        var note = "目标节点：" + (node.name || node.id) + " · 路径：" + path +
            " · 内容 " + cfgContent.text.length + " 字节";
        if (svc.length > 0)
            note += "\n保存后重启服务：" + svc + "（重启失败 Agent 会自动回滚并恢复旧服务）";
        else
            note += "\n未指定重启服务：仅写入文件，不重启任何服务";
        if (!hasBaseline)
            note += "\n注意：当前未读取过目标文件，保存将直接覆盖/创建，无法做差异对比。";
        if (root.cfgRecordDrift)
            note += "\n警告：节点现状与上次下发不一致（已漂移），本次保存将覆盖节点当前文件。";
        root.cfgConfirmNote = note;
        root.cfgConfirmCanRestart = false;
        root.cfgConfirmOpen = true;
        root.cfgRightTab = "result";
    }

    function doApplyConfig() {
        if (root.nodes.length === 0 || cfgNodeCombo.currentIndex < 0)
            return;
        var node = root.nodes[cfgNodeCombo.currentIndex];
        var nodeId = node.id;
        var path = cfgPath.text.trim();
        var svc = cfgRestartService.text.trim();
        var baseSha = (root.cfgLoadedPath === path) ? root.cfgLoadedSha : "";
        root.cfgConfirmOpen = false;
        root.cfgBusy = true;
        root.cfgRetryAction = { kind: "apply", nodeId: nodeId, path: path, service: svc, content: cfgContent.text };
        root.cfgStatusText = svc.length > 0 ? "正在下发配置并重启服务…" : "正在下发配置…";
        api("POST", "/api/v1/nodes/" + encodeURIComponent(nodeId) + "/configs", {
            path: path, content: cfgContent.text, restart_service: svc, base_sha256: baseSha
        }, function(code, data) {
            // 等待响应期间已切换节点/路径：不再把旧任务写入新界面 (CFG-12)
            if (root.cfgNodeId !== nodeId || cfgPath.text.trim() !== path) {
                if (code === 202) {
                    root.refreshConfigs();
                    root.toast("配置已下发（目标已切换）");
                } else {
                    root.toast(data.message || "下发失败");
                }
                return;
            }
            if (code === 202) {
                root.cfgWarnings = data.warnings || [];
                root.dropConfigDraft(nodeId, path);
                root.cfgDraftRestored = false;
                root.cfgLogResult(true, "已下发配置",
                    "节点 " + nodeId + " · 路径 " + path + " · v" + (data.version || "") +
                    (svc !== "" ? " · 重启服务 " + svc : " · 不重启服务") +
                    (root.cfgWarnings.length > 0 ? "\n告警：" + root.cfgWarnings.join("；") : ""));
                root.toast(svc.length > 0 ? "配置已下发，等待应用并重启服务" : "配置已下发，等待节点应用");
                root.refreshConfigs();
                if (data.task_id) {
                    root.cfgApplyTaskId = String(data.task_id);
                    root.cfgApplyNodeId = nodeId;
                    root.cfgApplyPath = path;
                    root.cfgApplyExpectSha = String(data.sha256 || "");
                    root.cfgApplyTries = 0;
                    root.cfgRollbackPending = false;
                    cfgApplyTimer.restart();
                } else {
                    root.cfgBusy = false;
                    root.cfgStatusText = "";
                }
            } else {
                root.cfgBusy = false;
                root.cfgStatusText = "";
                if (code === 409) {
                    root.cfgStatusText = "配置已被他人更新，请重新读取后再保存";
                    root.cfgRetryAction = null;
                    root.cfgLogResult(false, "下发冲突", "路径 " + path + "\n" + (data.message || "配置已被其他操作更新，请重新读取后再保存"));
                    root.toast(data.message || "配置冲突，请重新读取");
                    root.refreshConfigs();
                } else {
                    root.cfgLogResult(false, "下发失败", "路径 " + path + "\n" + (data.message || "下发失败"));
                    root.toast(data.message || "下发失败");
                }
            }
        });
    }

    function pollConfigApply() {
        if (root.cfgApplyTaskId === "")
            return;
        root.cfgApplyTries += 1;
        if (root.cfgApplyTries > 70) {
            cfgApplyTimer.stop();
            root.cfgApplyTaskId = "";
            root.cfgBusy = false;
            root.cfgStatusText = "";
            root.refreshConfigs();
            root.cfgLogResult(false, "应用任务超时", "路径 " + root.cfgApplyPath + " · 任务 " + root.cfgApplyTaskId + "\n请查看配置文件清单中的最新状态");
            root.toast("应用任务超时，请查看配置文件状态");
            return;
        }
        var taskId = root.cfgApplyTaskId;
        var reqNodeId = root.cfgApplyNodeId;
        var reqPath = root.cfgApplyPath;
        api("GET", "/api/v1/tasks/" + encodeURIComponent(taskId), null, function(code, data) {
            if (root.cfgApplyTaskId !== taskId)
                return;
            if (code === 0) {
                root.cfgStatusText = "查询应用任务超时，正在重试（第 " + root.cfgApplyTries + " 次）…";
                return;
            }
            if (code !== 200 || !data.task)
                return;
            var t = data.task;
            var st = String(t.status || "");
            if (st === "pending" || st === "dispatched")
                return;
            cfgApplyTimer.stop();
            root.cfgApplyTaskId = "";
            root.cfgBusy = false;
            root.cfgStatusText = "";
            root.refreshConfigs();
            var detail = String(t.result || "");
            var sameContext = root.cfgNodeId === reqNodeId && cfgPath.text.trim() === reqPath;
            if (st === "succeeded") {
                var expectSha = root.cfgApplyExpectSha;
                root.cfgRetryAction = null;
                var okTitle = root.cfgRollbackPending ? "回滚应用成功" : "配置应用成功";
                root.cfgLogResult(true, okTitle,
                    "路径 " + reqPath + "\n" + (detail || "sha=" + expectSha) +
                    "\n新 sha256=" + expectSha);
                if (root.cfgRollbackPending) {
                    root.cfgRollbackPending = false;
                    var rmsg = detail.indexOf("服务已重启") >= 0 ? "回滚已应用，服务已重启" : "回滚已应用";
                    root.toast(rmsg);
                    if (sameContext) {
                        var rw = root.cfgWarnings;
                        root.readConfig(true, expectSha);
                        root.cfgWarnings = rw;
                    }
                } else if (sameContext) {
                    root.cfgOriginal = cfgContent.text;
                    root.cfgLoadedSha = expectSha;
                    root.cfgLoadedPath = reqPath;
                    root.updateConfigDiff();
                    root.loadConfigVersions();
                    root.toast(detail.indexOf("服务已重启") >= 0 ? "配置已应用，服务已重启，正在回读校验" : "配置已应用，正在回读校验");
                    var w = root.cfgWarnings;
                    root.readConfig(true, expectSha);
                    root.cfgWarnings = w;
                } else {
                    root.toast(detail.indexOf("服务已重启") >= 0 ? "配置已应用，服务已重启" : "配置已应用");
                }
            } else {
                root.cfgRollbackPending = false;
                var failTitle = detail.indexOf("已回滚") >= 0 ? "应用失败（Agent 已自动回滚）" : "配置应用失败";
                // 完整失败原因写入持久结果区，不再截断 (UX-03)
                root.cfgLogResult(false, failTitle,
                    "路径 " + reqPath + "\n" + (detail || "未知错误"));
                root.cfgRightTab = "result";
                if (detail.indexOf("已回滚") >= 0) {
                    root.toast("应用失败，Agent 已自动回滚，详情见右侧「操作结果」");
                } else {
                    root.toast("应用失败，详情见右侧「操作结果」");
                }
            }
        });
    }

    function retryLastAction() {
        var a = root.cfgRetryAction;
        if (!a) {
            root.toast("没有可重试的操作");
            return;
        }
        if (a.kind === "read" || a.kind === "rollback") {
            var idx = -1;
            for (var i = 0; i < root.nodes.length; i++) {
                if (root.nodes[i].id === a.nodeId) {
                    idx = i;
                    break;
                }
            }
            if (idx < 0) {
                root.toast("目标节点已不存在，无法重试");
                return;
            }
            cfgNodeCombo.currentIndex = idx;
            root.onCfgNodeChanged(idx);
            if (cfgPath.text !== a.path) {
                root.cfgPathPrev = a.path;
                cfgPath.text = a.path;
            }
            if (a.kind === "read")
                root.readConfig();
            else
                root.rollbackConfig(a.version);
            return;
        }
        if (a.kind === "apply") {
            if (root.cfgNodeId !== a.nodeId || cfgPath.text.trim() !== a.path || cfgContent.text.length === 0) {
                root.toast("当前编辑上下文已变化，请重新读取并确认后再保存");
                return;
            }
            root.applyConfig();
        }
    }

    function requestLoadConfigRecord(c) {
        if (!c)
            return;
        root.cfgPendingRecord = c;
        root.cfgConfirmMode = "record";
        root.cfgConfirmTitle = "读取这条文件记录？";
        root.cfgConfirmPath = c.path || "";
        root.cfgConfirmService = "";
        root.cfgConfirmVersion = 0;
        root.cfgConfirmContent = "";
        root.cfgConfirmDiffLines = [];
        root.cfgConfirmSummary = "";
        root.cfgConfirmWarnings = [];
        root.cfgConfirmNote = "节点：" + (c.node_name || c.node_id) + "\n路径：" + (c.path || "") +
            "\n状态：" + root.configStateText(c.status) +
            "\n确认后将切换目标节点/路径并发起读取；若节点离线则改为加载最近一次读取快照；当前未保存草稿会自动暂存。";
        root.cfgConfirmCanRestart = false;
        root.cfgConfirmOpen = true;
    }

    function doLoadConfigRecord() {
        var c = root.cfgPendingRecord;
        root.cfgPendingRecord = null;
        root.cfgConfirmOpen = false;
        if (!c)
            return;
        var idx = -1;
        for (var i = 0; i < root.nodes.length; i++) {
            if (root.nodes[i].id === c.node_id) {
                idx = i;
                break;
            }
        }
        if (idx < 0) {
            root.cfgLogResult(false, "打开配置记录失败", "记录对应的节点已不存在：" + (c.node_name || c.node_id) + " · " + c.path);
            root.toast("记录对应的节点已不存在");
            return;
        }
        var node = root.nodes[idx];
        if (String(node.status || "") !== "online") {
            root.cfgRightTab = "records";
            root.loadObservedSnapshot(c.node_id, c.path);
            return;
        }
        cfgNodeCombo.currentIndex = idx;
        root.onCfgNodeChanged(idx);
        if (cfgPath.text !== (c.path || ""))
            cfgPath.text = c.path || "";
        root.cfgRightTab = "records";
        root.readConfig();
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
            root.nodeSelected = true;
            root.snName = node.name || "";
            root.snStatus = node.status || "";
            root.snType = node.type || "";
            root.snGroup = node.group_name || "";
            root.snLabels = node.labels || "";
            root.snPolicyVersion = node.policy_version || 0;
            root.snPolicySynced = node.policy_synced === true;
            root.metricsHistory = ms;
            root.processes = node.processes || [];
            root.services = node.services || [];
            root.serviceTargets = node.service_targets || [];
            root.serviceAutoReconcile = node.services_auto_reconcile !== false;
            root.serviceIntervalSec = node.services_interval_sec || 15;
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

    function serviceTargetColor(t) {
        if (!t || t.status === "unknown")
            return Theme.textDim;
        return t.status === t.desired ? Theme.success : Theme.danger;
    }

    function serviceTargetText(t) {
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

    function serviceDesiredText(d) {
        return d === "stopped" ? "期望停止" : "期望运行";
    }

    function reconcileServices() {
        if (root.selectedNodeId === "")
            return;
        api("POST", "/api/v1/nodes/" + encodeURIComponent(root.selectedNodeId) + "/services/reconcile", {},
            function(code, data) {
                if (code === 202) {
                    root.toast("已下发受管服务巡检任务 #" + data.task_id);
                    root.refreshSelectedNode();
                } else {
                    root.toast(data.message || "巡检任务下发失败");
                }
            });
    }

    function openAddManagedService() {
        if (root.selectedNodeId === "")
            return;
        root.svcEditIsNew = true;
        root.svcEditError = "";
        root.svcEditHasProfile = false;
        svcNameField.text = "";
        svcNameField.readOnly = false;
        svcLabelField.text = "";
        svcDesiredCombo.currentIndex = 0;
        svcPolicyCombo.currentIndex = 0;
        svcAutoCombo.currentIndex = root.serviceAutoReconcile ? 0 : 1;
        svcEditPopup.open();
        svcNameField.forceActiveFocus();
    }

    function openEditManagedService(t) {
        root.svcEditIsNew = false;
        root.svcEditError = "";
        root.svcEditHasProfile = root.serviceProfileFor(t.name || "") !== null;
        svcNameField.text = t.name || "";
        svcNameField.readOnly = true;
        svcLabelField.text = t.label || "";
        svcDesiredCombo.currentIndex = t.desired === "stopped" ? 1 : 0;
        svcPolicyCombo.currentIndex = t.restart_policy === "on-failure" ? 1 : (t.restart_policy === "never" ? 2 : 0);
        svcAutoCombo.currentIndex = root.serviceAutoReconcile ? 0 : 1;
        svcEditPopup.open();
    }

    function managedListFromTargets(skipName) {
        var list = [];
        for (var i = 0; i < root.serviceTargets.length; i++) {
            var t = root.serviceTargets[i];
            if (skipName && t.name === skipName)
                continue;
            list.push({
                name: t.name,
                label: t.label || t.name,
                desired: t.desired,
                restart_policy: t.restart_policy
            });
        }
        return list;
    }

    function submitManagedServices(list, auto) {
        if (root.selectedNodeId === "")
            return;
        api("PUT", "/api/v1/nodes/" + encodeURIComponent(root.selectedNodeId) + "/managed-services", {
            auto_reconcile: auto,
            interval_sec: root.serviceIntervalSec || 15,
            manage: list
        }, function(code, data) {
            if (code === 200) {
                svcEditPopup.close();
                root.toast("已更新当前节点的受管服务");
                root.refreshSelectedNode();
            } else {
                root.svcEditError = data.message || "保存失败";
                root.toast(root.svcEditError);
            }
        });
    }

    function saveManagedService() {
        var name = String(svcNameField.text || "").trim();
        if (root.svcEditIsNew) {
            if (!/^[A-Za-z0-9_.@-]{1,128}$/.test(name)) {
                root.svcEditError = "服务名只能包含字母、数字、点、下划线、@ 与连字符";
                return;
            }
            if (name === "hwm-agent" || name === "HWM Agent" || name === "hwm-agent.exe") {
                root.svcEditError = "保护名单内的服务不可托管";
                return;
            }
            for (var i = 0; i < root.serviceTargets.length; i++) {
                if (root.serviceTargets[i].name === name) {
                    root.svcEditError = "该服务已在受管清单中";
                    return;
                }
            }
        }
        var label = String(svcLabelField.text || "").trim();
        var item = {
            name: name,
            label: label.length > 0 ? label : name,
            desired: svcDesiredCombo.currentIndex === 1 ? "stopped" : "running",
            restart_policy: svcPolicyCombo.currentIndex === 1 ? "on-failure"
                          : (svcPolicyCombo.currentIndex === 2 ? "never" : "always")
        };
        var list = root.managedListFromTargets(root.svcEditIsNew ? "" : name);
        list.push(item);
        root.submitManagedServices(list, svcAutoCombo.currentIndex === 0);
    }

    function removeManagedService(name) {
        if (root.selectedNodeId === "")
            return;
        root.submitManagedServices(root.managedListFromTargets(name), root.serviceAutoReconcile);
    }

    function openCommandForNode(id) {
        root.selectNode(id);
        root.cmdNodeId = id;
        for (var i = 0; i < root.nodes.length; i++) {
            if (root.nodes[i].id === id) {
                cmdNodeCombo.currentIndex = i;
                cmdShell.currentIndex = root.nodes[i].type === "workstation" ? 1 : 0;
                break;
            }
        }
        root.page = "commands";
        root.refreshCommandNodePolicy();
    }

    function loadNodePolicy(nodeId) {
        root.cmdNodeId = nodeId || "";
        if (!nodeId) {
            root.dlVideoStart = "";
            root.dlVideoStop = "";
            root.dlVideoStatus = "";
            root.dlDataStart = "";
            root.dlDataStop = "";
            root.dlDataStatus = "";
            root.dlVideoLoaded = false;
            root.dlVideoSummary = "";
            root.dlDataLoaded = false;
            root.dlDataSummary = "";
            return;
        }
        api("GET", "/api/v1/nodes/" + encodeURIComponent(nodeId) + "/policy", null, function(code, data) {
            if (code !== 200 || !data.commands || data.node_id !== nodeId)
                return;
            var cmds = data.commands || {};
            var vcmd = cmds.video || {};
            var dcmd = cmds.data || {};
            root.dlVideoStart = vcmd.start || "";
            root.dlVideoStop = vcmd.stop || "";
            root.dlVideoStatus = vcmd.status || "";
            root.dlDataStart = dcmd.start || "";
            root.dlDataStop = dcmd.stop || "";
            root.dlDataStatus = dcmd.status || "";
            var v = cmds.video || null;
            var d = cmds.data || null;
            if (v && v.config) {
                root.dlVideoLoaded = true;
                root.dlVideoEnabled = v.enabled !== false;
                root.dlVideoSummary = v.config.protocol + " " + v.config.host + ":" + v.config.port +
                    " · " + v.config.codec + " · " + v.config.bitrate_kbps + " kbps · " + v.config.fps + " fps";
            } else {
                root.dlVideoLoaded = false;
                root.dlVideoSummary = "";
            }
            if (d && d.config) {
                root.dlDataLoaded = true;
                root.dlDataEnabled = d.enabled !== false;
                root.dlDataSummary = d.config.protocol + " " + d.config.host + ":" + d.config.port +
                    " · " + (d.config.path || "/") + " · " + d.config.interval_ms + " ms";
            } else {
                root.dlDataLoaded = false;
                root.dlDataSummary = "";
            }
        });
    }

    function refreshCommandNodePolicy() {
        if (root.nodes.length === 0 || cmdNodeCombo.currentIndex < 0 || cmdNodeCombo.currentIndex >= root.nodes.length) {
            root.loadNodePolicy("");
            return;
        }
        root.loadNodePolicy(root.nodes[cmdNodeCombo.currentIndex].id);
    }

    function fillDownlinkCommand(kind, action) {
        var cmd = "";
        if (kind === "video") {
            if (!root.dlVideoLoaded) {
                root.toast("请先选择节点并等待下行配置加载");
                return;
            }
            if (action === "start")
                cmd = root.dlVideoStart;
            else if (action === "stop")
                cmd = root.dlVideoStop;
            else if (action === "status")
                cmd = root.dlVideoStatus;
        } else {
            if (!root.dlDataLoaded) {
                root.toast("请先选择节点并等待下行配置加载");
                return;
            }
            if (action === "start")
                cmd = root.dlDataStart;
            else if (action === "stop")
                cmd = root.dlDataStop;
            else if (action === "status")
                cmd = root.dlDataStatus;
        }
        if (!cmd) {
            root.toast("未生成对应指令");
            return;
        }
        cmdInput.text = cmd;
        var node = null;
        if (root.cmdNodeId !== "") {
            for (var n = 0; n < root.nodes.length; n++) {
                if (root.nodes[n].id === root.cmdNodeId) {
                    node = root.nodes[n];
                    break;
                }
            }
        }
        if (!node && cmdNodeCombo.currentIndex >= 0 && cmdNodeCombo.currentIndex < root.nodes.length)
            node = root.nodes[cmdNodeCombo.currentIndex];
        if (node) {
            var osName = String(node.os || "").toLowerCase();
            var isWin = osName.indexOf("windows") >= 0 || (osName === "" && node.type === "workstation");
            cmdShell.currentIndex = isWin ? 1 : 0;
        }
        root.toast("已填入" + (kind === "video" ? "下行视频" : "下行数据") + "指令，请确认后执行");
    }

    function runCommand() {
        if (root.nodes.length === 0 || cmdNodeCombo.currentIndex < 0) {
            root.toast("请先选择目标节点");
            return;
        }
        var selNode = root.nodes[cmdNodeCombo.currentIndex];
        if (String(selNode.status || "") !== "online") {
            root.cmdError = "目标节点 " + (selNode.name || selNode.id) + " 当前离线，请切换在线节点";
            root.toast(root.cmdError);
            return;
        }
        var nodeId = selNode.id;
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
        var dangerPatterns = ["\\brm\\s+-[a-z]*r[a-z]*f\\s+(--no-preserve-root\\s+)?/",
                              "\\bmkfs(\\.[a-z0-9]+)?\\s+", "\\bdd\\s+if=.*of=/dev/",
                              "\\b(shutdown|reboot|poweroff|halt)\\b", "\\bchmod\\s+(-R\\s+)?777\\s+/"];
        var isDanger = false;
        for (var di = 0; di < dangerPatterns.length; di++) {
            if (new RegExp(dangerPatterns[di], "i").test(content)) { isDanger = true; break; }
        }
        var dangerConfirmed = isDanger && root.confirmDangerCmd === content;
        if (isDanger && !dangerConfirmed) {
            root.confirmDangerCmd = content;
            root.toast("高危命令，请再次点击执行以确认");
            return;
        }
        root.confirmDangerCmd = "";
        var idemKey = "ui-" + Date.now() + "-" + Math.floor(Math.random() * 100000);
        var shellValues = ["bash", "cmd", "powershell"];
        api("POST", "/api/v1/commands", {
            node_ids: [nodeId],
            shell: shellValues[cmdShell.currentIndex] || "bash",
            content: content,
            timeout_sec: parseInt(cmdTimeout.text) || 60,
            confirm_danger: dangerConfirmed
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

    function loadPolicies(force) {
        if (root.policyDirty && !force)
            return;
        api("GET", "/api/v1/policies", null, function(code, data) {
            if (code !== 200)
                return;
            if (root.policyDirty && !force)
                return;
            root.policyData = data;
            root.rebuildPolicyScopeOptions(data);
            root.applyPolicyScopeData(data);
        });
    }

    function reloadPolicies() {
        if (root.policyDirty)
            root.toast("已放弃未保存的策略修改");
        root.policyDirty = false;
        root.loadPolicies(true);
    }

    function policyScopeKey(scope, id) {
        return scope + "/" + (scope === "global" ? "global" : id);
    }

    function policyScopeLabel() {
        if (root.policyScope === "group")
            return "分组 " + root.policyScopeId;
        if (root.policyScope === "node") {
            for (var i = 0; i < root.nodes.length; i++) {
                if (root.nodes[i].id === root.policyScopeId)
                    return "节点 " + root.nodes[i].name;
            }
            return "节点 " + root.policyScopeId;
        }
        return "全局";
    }

    function findPolicyScope(list, id) {
        if (!list)
            return null;
        for (var i = 0; i < list.length; i++) {
            if (list[i].scope_id === id)
                return list[i];
        }
        return null;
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

    function policyGroupOfNode(nodeId) {
        for (var i = 0; i < root.nodes.length; i++) {
            if (root.nodes[i].id === nodeId)
                return root.nodes[i].group_name || "";
        }
        return "";
    }

    function computePolicyParent(data, scope, id) {
        if (!data || scope === "global")
            return {};
        var cfg = data.global ? (data.global.config || {}) : {};
        if (scope === "group")
            return cfg;
        var group = root.policyGroupOfNode(id);
        if (group !== "") {
            var g = root.findPolicyScope(data.groups, group);
            if (g)
                cfg = root.deepMergePolicy(cfg, g.config || {});
        }
        return cfg;
    }

    function computePolicyEffective(data, scope, id) {
        if (!data)
            return {};
        if (scope === "global")
            return data.global ? (data.global.config || {}) : {};
        var cfg = root.computePolicyParent(data, scope, id);
        if (scope === "group") {
            var g = root.findPolicyScope(data.groups, id);
            if (g)
                cfg = root.deepMergePolicy(cfg, g.config || {});
            return cfg;
        }
        var n = root.findPolicyScope(data.nodes, id);
        if (n)
            cfg = root.deepMergePolicy(cfg, n.config || {});
        return cfg;
    }

    function rebuildPolicyScopeOptions(data) {
        var groups = [];
        var seen = {};
        for (var i = 0; i < root.nodes.length; i++) {
            var g = root.nodes[i].group_name || "";
            if (g !== "" && !seen[g]) {
                seen[g] = true;
                groups.push({ id: g, label: g });
            }
        }
        if (data && data.groups) {
            for (var j = 0; j < data.groups.length; j++) {
                var gid = data.groups[j].scope_id;
                if (gid && !seen[gid]) {
                    seen[gid] = true;
                    groups.push({ id: gid, label: gid });
                }
            }
        }
        groups.sort(function(a, b) { return a.label.localeCompare(b.label); });
        root.policyGroupOptions = groups;

        var nodes = [];
        for (var k = 0; k < root.nodes.length; k++)
            nodes.push({ id: root.nodes[k].id, label: root.nodes[k].display_name || root.nodes[k].name });
        root.policyNodeOptions = nodes;

        var scopeIdx = ["global", "group", "node"].indexOf(root.policyScope);
        if (scopeIdx < 0)
            scopeIdx = 0;
        if (policyScopeCombo.currentIndex !== scopeIdx)
            policyScopeCombo.currentIndex = scopeIdx;

        if (root.policyScope === "global")
            root.policyTargetOptions = [{ id: "global", label: "全局" }];
        else if (root.policyScope === "group")
            root.policyTargetOptions = groups;
        else
            root.policyTargetOptions = nodes;

        var exists = root.policyScope === "global";
        for (var m = 0; m < root.policyTargetOptions.length; m++) {
            if (root.policyTargetOptions[m].id === root.policyScopeId) {
                exists = true;
                if (policyTargetCombo.currentIndex !== m)
                    policyTargetCombo.currentIndex = m;
                break;
            }
        }
        if (!exists) {
            root.policyScope = "global";
            root.policyScopeId = "global";
            policyScopeCombo.currentIndex = 0;
            root.policyTargetOptions = [{ id: "global", label: "全局" }];
            policyTargetCombo.currentIndex = 0;
        }
    }

    function applyPolicyScopeData(data) {
        if (!data)
            return;
        var item = null;
        if (root.policyScope === "global")
            item = data.global;
        else if (root.policyScope === "group")
            item = root.findPolicyScope(data.groups, root.policyScopeId);
        else
            item = root.findPolicyScope(data.nodes, root.policyScopeId);
        root.policyHasOverride = item !== null;
        root.policyRemoveConfirm = false;
        root.policyVersion = item ? item.version : 0;
        root.policyBaseVersion = root.policyVersion;
        var effective = root.computePolicyEffective(data, root.policyScope, root.policyScopeId);
        root.policyText = JSON.stringify(effective, null, 2);
        root.policyDirty = false;
        if (root.policyScope === "global")
            root.policyStatus = "已加载全局 v" + root.policyVersion;
        else if (item)
            root.policyStatus = "本层覆盖 v" + item.version;
        else
            root.policyStatus = "未创建覆盖，完全继承上级";
        root.syncFormFromPolicyText();
        var key = root.policyScopeKey(root.policyScope, root.policyScopeId);
        root.policyVersions = (data.versions_by_scope && data.versions_by_scope[key]) ? data.versions_by_scope[key] : [];
    }

    function changePolicyScope(scope) {
        if (root.policyScope === scope)
            return;
        if (root.policyDirty)
            root.toast("已放弃未保存的策略修改");
        root.policyDirty = false;
        root.policyScope = scope;
        if (scope === "global")
            root.policyScopeId = "global";
        else if (scope === "group")
            root.policyScopeId = root.policyGroupOptions.length > 0 ? root.policyGroupOptions[0].id : "";
        else {
            var pidx = root.preferredOnlineNodeIndex(root.selectedNodeId);
            root.policyScopeId = pidx >= 0 && pidx < root.nodes.length ? root.nodes[pidx].id
                : (root.policyNodeOptions.length > 0 ? root.policyNodeOptions[0].id : "");
        }
        root.loadPolicies(true);
    }

    function changePolicyTarget(id) {
        if (root.policyScope === "global" || id === root.policyScopeId)
            return;
        if (root.policyDirty)
            root.toast("已放弃未保存的策略修改");
        root.policyDirty = false;
        root.policyScopeId = id;
        root.loadPolicies(true);
    }

    function removePolicyOverride() {
        if (root.policyScope === "global")
            return;
        if (!root.policyHasOverride) {
            root.toast("当前作用域没有覆盖");
            return;
        }
        if (!root.policyRemoveConfirm) {
            root.policyRemoveConfirm = true;
            root.policyStatus = "再次点击确认移除覆盖";
            return;
        }
        root.policyRemoveConfirm = false;
        api("DELETE", "/api/v1/policies/" + root.policyScope + "/" + encodeURIComponent(root.policyScopeId), null, function(code, data) {
            if (code === 200) {
                root.toast("已移除覆盖，恢复继承上级");
                root.policyDirty = false;
                root.loadPolicies(true);
                root.refreshNodes();
            } else {
                root.policyStatus = data.message || "移除失败";
                root.toast(root.policyStatus);
            }
        });
    }

    function syncFormFromPolicyText() {
        var cfg;
        try {
            cfg = JSON.parse(root.policyText);
        } catch (e) {
            return;
        }
        if (!cfg || typeof cfg !== "object")
            return;
        var dl = (cfg.downlink && typeof cfg.downlink === "object") ? cfg.downlink : {};
        var v = (dl.video && typeof dl.video === "object") ? dl.video : {};
        var d = (dl.data && typeof dl.data === "object") ? dl.data : {};
        dlvEnabled.currentIndex = (v.enabled === false) ? 1 : 0;
        dlvProtocol.currentIndex = Math.max(0, ["udp", "rtp", "tcp"].indexOf(v.protocol || "udp"));
        dlvHost.text = (v.host !== undefined && v.host !== null) ? String(v.host) : "0.0.0.0";
        dlvPort.text = String(v.port !== undefined ? v.port : 5600);
        dlvPath.text = (v.path !== undefined && v.path !== null) ? String(v.path) : "/video";
        dlvCodec.currentIndex = Math.max(0, ["h264", "h265", "mjpeg"].indexOf(v.codec || "h264"));
        dlvBitrate.text = String(v.bitrate_kbps !== undefined ? v.bitrate_kbps : 4000);
        dlvFps.text = String(v.fps !== undefined ? v.fps : 30);
        dlvStartCmd.text = v.start_command || "";
        dlvStopCmd.text = v.stop_command || "";
        dldEnabled.currentIndex = (d.enabled === false) ? 1 : 0;
        dldProtocol.currentIndex = Math.max(0, ["tcp", "udp", "ws"].indexOf(d.protocol || "tcp"));
        dldHost.text = (d.host !== undefined && d.host !== null) ? String(d.host) : "0.0.0.0";
        dldPort.text = String(d.port !== undefined ? d.port : 5700);
        dldPath.text = (d.path !== undefined && d.path !== null) ? String(d.path) : "/data";
        dldInterval.text = String(d.interval_ms !== undefined ? d.interval_ms : 1000);
        dldStartCmd.text = d.start_command || "";
        dldStopCmd.text = d.stop_command || "";
    }

    function applyDownlinkForm() {
        var cfg;
        try {
            cfg = JSON.parse(root.policyText);
        } catch (e) {
            root.policyStatus = "JSON 解析失败，无法同步下行配置：" + e.message;
            return;
        }
        if (!cfg || typeof cfg !== "object")
            return;
        var dl = (cfg.downlink && typeof cfg.downlink === "object") ? cfg.downlink : {};
        dl.video = {
            enabled: dlvEnabled.currentIndex === 0,
            protocol: ["udp", "rtp", "tcp"][dlvProtocol.currentIndex] || "udp",
            host: dlvHost.text.trim() || "0.0.0.0",
            port: parseInt(dlvPort.text, 10) || 5600,
            path: dlvPath.text.trim(),
            codec: ["h264", "h265", "mjpeg"][dlvCodec.currentIndex] || "h264",
            bitrate_kbps: parseInt(dlvBitrate.text, 10) || 4000,
            fps: parseInt(dlvFps.text, 10) || 30,
            start_command: dlvStartCmd.text.trim(),
            stop_command: dlvStopCmd.text.trim()
        };
        dl.data = {
            enabled: dldEnabled.currentIndex === 0,
            protocol: ["tcp", "udp", "ws"][dldProtocol.currentIndex] || "tcp",
            host: dldHost.text.trim() || "0.0.0.0",
            port: parseInt(dldPort.text, 10) || 5700,
            path: dldPath.text.trim(),
            interval_ms: parseInt(dldInterval.text, 10) || 1000,
            start_command: dldStartCmd.text.trim(),
            stop_command: dldStopCmd.text.trim()
        };
        cfg.downlink = dl;
        root.policyText = JSON.stringify(cfg, null, 2);
        root.policyDirty = true;
        root.policyStatus = "有未保存修改";
    }

    function savePolicy() {
        var edited;
        try {
            edited = JSON.parse(root.policyText);
        } catch (e) {
            root.policyStatus = "JSON 解析失败：" + e.message;
            root.toast(root.policyStatus);
            return;
        }
        if (!edited || typeof edited !== "object" || Array.isArray(edited)) {
            root.policyStatus = "策略必须是 JSON 对象";
            root.toast(root.policyStatus);
            return;
        }
        var payload;
        if (root.policyScope === "global") {
            payload = edited;
        } else {
            var parent = root.computePolicyParent(root.policyData, root.policyScope, root.policyScopeId);
            payload = root.policyDiff(parent, edited);
            if (Object.keys(payload).length === 0) {
                root.policyStatus = root.policyHasOverride ? "与上级一致，可移除覆盖" : "与上级策略一致，无需保存";
                root.toast(root.policyStatus);
                return;
            }
        }
        var url = "/api/v1/policies/" + root.policyScope + "/" + encodeURIComponent(root.policyScopeId);
        api("PUT", url, {
            base_version: root.policyBaseVersion,
            config: payload
        }, function(code, data) {
            if (code === 200) {
                root.policyVersion = data.version;
                root.policyBaseVersion = data.version;
                root.policyStatus = "已保存 " + root.policyScopeLabel() + " v" + data.version + "，等待节点心跳同步";
                root.policyDirty = false;
                root.toast("策略已保存 v" + data.version);
                root.loadPolicies(true);
                root.refreshNodes();
            } else if (code === 409) {
                root.policyStatus = "版本冲突：" + (data.message || "请重新加载");
                root.toast("策略版本冲突，已重新加载");
                root.policyDirty = false;
                root.loadPolicies(true);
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
        ctx.fillStyle = Theme.chartAxis;
        ctx.strokeStyle = Theme.chartGrid;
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
        ctx.fillStyle = Theme.chartAxis;
        ctx.fillText("最近 60 个采样", left, h - 4);
        var data = root.metricsHistory || [];
        if (data.length < 2)
            return;
        drawSeries(ctx, left, top, pw, ph, data, "cpu_pct", Theme.chartCpu);
        drawSeries(ctx, left, top, pw, ph, data, "mem_pct", Theme.chartMem);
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
        id: cmdTimer
        interval: 450
        repeat: true
        running: root.loggedIn && root.activeCommandId !== "" &&
                 (root.cmdStatus === "pending" || root.cmdStatus === "running")
        onTriggered: root.refreshCommand()
    }

    Timer {
        id: cfgReadTimer
        interval: 500
        repeat: true
        onTriggered: root.pollConfigRead()
    }

    Timer {
        id: cfgApplyTimer
        interval: 500
        repeat: true
        onTriggered: root.pollConfigApply()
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
                var smokeIdx = root.preferredOnlineNodeIndex(root.selectedNodeId);
                if (smokeIdx >= 0)
                    root.selectNode(root.nodes[smokeIdx].id);
                root.page = "nodes";
            } else if (root.smokeStep === 2) {
                root.page = "commands";
                root.ensureCommandNodeSelection();
                cmdInput.text = "uname -a";
                root.runCommand();
            } else if (root.smokeStep === 3) {
                root.page = "policies";
                root.loadPolicies();
            } else if (root.smokeStep === 4) {
                root.page = "audit";
                root.refreshAudit();
                root.verifyAudit();
            } else if (root.smokeStep === 5) {
                root.page = "alerts";
                root.refreshAlerts();
            } else if (root.smokeStep === 6) {
                root.page = "enroll";
                root.refreshEnrollTokens();
            } else if (root.smokeStep === 7) {
                root.page = "configs";
                root.refreshConfigs();
            } else if (root.smokeStep === 8) {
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
                Text { text: "HWM 管理端"; color: Theme.topBarText; font.pixelSize: Theme.fontSubtitle; font.bold: true }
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
                Text { text: "策略 v" + (root.policyVersion || 0); color: Theme.topBarDim; font.pixelSize: Theme.fontSmall }
                HwmButton {
                    text: Theme.dark ? "深色模式" : "浅色模式"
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
                            { key: "nodes", label: "节点管理" },
                            { key: "enroll", label: "节点纳管" },
                            { key: "commands", label: "远程命令" },
                            { key: "configs", label: "配置下发" },
                            { key: "policies", label: "下行策略" },
                            { key: "audit", label: "审计日志" },
                            { key: "alerts", label: "告警中心" }
                        ]
                        delegate: Item {
                            width: parent.width
                            height: 40
                            visible: root.can(root.navPerm(modelData.key))

                            Rectangle {
                                anchors.fill: parent
                                anchors.leftMargin: 8
                                anchors.rightMargin: 8
                                anchors.topMargin: 2
                                anchors.bottomMargin: 2
                                radius: Theme.radiusMd
                                color: root.page === modelData.key ? Theme.accentSoft
                                       : (navMouse.containsMouse ? Theme.surfaceHover : "transparent")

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
                                onClicked: {
                                    root.page = modelData.key;
                                    if (modelData.key === "nodes" && root.selectedNodeId === "" && root.nodes.length > 0)
                                        if (root.preferredOnlineNodeIndex(root.selectedNodeId) >= 0)
                                            root.selectNode(root.nodes[root.preferredOnlineNodeIndex(root.selectedNodeId)].id);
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
                                }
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
                                        { label: "节点总数", value: String(root.ovNodesTotal || 0), color: Theme.text },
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
                                            width: ListView.view.width
                                            height: 32
                                            color: root.selectedNodeId === modelData.id ? Theme.accentSoft
                                                   : (rowHover.containsMouse ? Theme.rowHover
                                                      : (index % 2 === 0 ? Theme.surface : Theme.rowAlt))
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
                                                    text: (modelData.cpu_pct || 0).toFixed(0) + "%"
                                                    color: root.pctColor(modelData.cpu_pct || 0)
                                                    font.pixelSize: Theme.fontSmall
                                                    font.family: Theme.fontMono
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    width: 56
                                                    text: (modelData.mem_pct || 0).toFixed(0) + "%"
                                                    color: root.pctColor(modelData.mem_pct || 0)
                                                    font.pixelSize: Theme.fontSmall
                                                    font.family: Theme.fontMono
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    width: 56
                                                    text: (modelData.disk_pct || 0).toFixed(0) + "%"
                                                    color: root.pctColor(modelData.disk_pct || 0)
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
                                                onClicked: {
                                                    root.selectNode(modelData.id);
                                                    root.page = "nodes";
                                                }
                                            }
                                        }
                                    }
                                    HwmEmptyState {
                                        visible: root.nodes.length === 0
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
                            Text { text: "节点管理"; color: Theme.text; font.pixelSize: Theme.fontSection; font.bold: true }
                            Text { text: "节点指标、进程快照与服务状态"; color: Theme.textDim; font.pixelSize: Theme.fontBody }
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
                                            width: ListView.view.width
                                            height: 34
                                            color: root.selectedNodeId === modelData.id ? Theme.accentSoft
                                                   : (nodeHover.containsMouse ? Theme.rowHover
                                                      : (index % 2 === 0 ? Theme.surface : Theme.rowAlt))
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
                                                    text: (modelData.cpu_pct || 0).toFixed(0) + "%"
                                                    color: root.pctColor(modelData.cpu_pct || 0)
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
                                                onClicked: root.selectNode(modelData.id)
                                            }
                                        }
                                    }
                                    HwmEmptyState {
                                        visible: root.nodes.length === 0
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
                                                    text: "执行命令"
                                                    small: true
                                                    primary: true
                                                    onClicked: root.openCommandForNode(root.selectedNodeId)
                                                }
                                            }
                                        }

                                        Item {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 64
                                            Row {
                                                anchors.fill: parent
                                                spacing: 0
                                                Repeater {
                                                    model: [
                                                        { label: "CPU", value: root.detailCpu.toFixed(1) + "%", color: root.pctColor(root.detailCpu) },
                                                        { label: "内存", value: root.detailMem.toFixed(1) + "%", color: root.pctColor(root.detailMem) },
                                                        { label: "磁盘", value: root.detailDisk.toFixed(1) + "%", color: root.pctColor(root.detailDisk) },
                                                        { label: "负载", value: root.detailLoad.toFixed(2), color: Theme.text },
                                                        { label: "下行", value: (root.detailRx / 1024).toFixed(0) + " KB/s", color: Theme.text },
                                                        { label: "上行", value: (root.detailTx / 1024).toFixed(0) + " KB/s", color: Theme.text }
                                                    ]
                                                    delegate: Item {
                                                        width: parent.width / 6
                                                        height: parent.height
                                                        Column {
                                                            anchors.left: parent.left
                                                            anchors.leftMargin: 14
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            spacing: 3
                                                            Text { text: modelData.label; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                            Text {
                                                                text: modelData.value
                                                                color: modelData.color
                                                                font.pixelSize: Theme.fontCardTitle
                                                                font.bold: true
                                                                font.family: Theme.fontMono
                                                            }
                                                        }
                                                        Rectangle { visible: index < 5; width: 1; height: parent.height; anchors.right: parent.right; color: Theme.lineSoft }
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
                                                color: Theme.textDim
                                                font.pixelSize: Theme.fontSmall
                                            }
                                            Row {
                                                anchors.right: parent.right
                                                anchors.rightMargin: 12
                                                y: 8
                                                spacing: 12
                                                Rectangle { width: 14; height: 2; color: Theme.chartCpu; anchors.verticalCenter: parent.verticalCenter }
                                                Text { text: "CPU"; color: Theme.textDim; font.pixelSize: Theme.fontMicro }
                                                Rectangle { width: 14; height: 2; color: Theme.chartMem; anchors.verticalCenter: parent.verticalCenter }
                                                Text { text: "内存"; color: Theme.textDim; font.pixelSize: Theme.fontMicro }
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

                                        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.line }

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
                                                        Layout.preferredHeight: 28
                                                        color: Theme.surface
                                                        Text {
                                                            anchors.left: parent.left
                                                            anchors.leftMargin: 10
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            text: "进程快照（身份键：exe + cmdline）"
                                                            color: Theme.textDim
                                                            font.pixelSize: Theme.fontSmall
                                                        }
                                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                                    }
                                                    Row {
                                                        width: parent.width
                                                        height: 26
                                                        anchors.leftMargin: 10
                                                        spacing: 0
                                                        Text { width: 42; text: "PID"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 100; text: "名称"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 48; text: "CPU"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 52; text: "内存"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 60; text: "用户"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: Math.max(60, parent.width - 398); text: "命令行"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 60; text: "操作"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; anchors.verticalCenter: parent.verticalCenter }
                                                    }
                                                    ListView {
                                                        Layout.fillWidth: true
                                                        Layout.fillHeight: true
                                                        clip: true
                                                        model: root.processes
                                                        delegate: Rectangle {
                                                            width: ListView.view.width
                                                            height: 28
                                                            color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                                            Row {
                                                                anchors.fill: parent
                                                                anchors.leftMargin: 10
                                                                spacing: 0
                                                                Text { width: 42; text: modelData.pid; color: Theme.textDim; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                                Text { width: 100; text: modelData.name; color: Theme.text; font.pixelSize: Theme.fontMicro; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                                Text { width: 48; text: (modelData.cpu_pct || 0).toFixed(1) + "%"; color: Theme.text; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                                Text { width: 52; text: (modelData.mem_mb || 0).toFixed(0) + " MB"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                                Text { width: 60; text: modelData.user; color: Theme.textDim; font.pixelSize: Theme.fontMicro; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                                Text {
                                                                    width: Math.max(60, parent.width - 398)
                                                                    text: String(modelData.cmdline || "").replace(/[\r\n]+/g, " ")
                                                                    color: Theme.textDim
                                                                    font.pixelSize: Theme.fontMicro
                                                                    maximumLineCount: 1
                                                                    elide: Text.ElideRight
                                                                    anchors.verticalCenter: parent.verticalCenter
                                                                }
                                                                Item {
                                                                    width: 60
                                                                    height: 28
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
                                                            text: "受管服务"
                                                            color: Theme.textDim
                                                            font.pixelSize: Theme.fontSmall
                                                        }
                                                        Text {
                                                            anchors.left: parent.left
                                                            anchors.leftMargin: 64
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            text: root.serviceAutoReconcile ? "自动纠正" : "仅观察"
                                                            color: root.serviceAutoReconcile ? Theme.success : Theme.textDim
                                                            font.pixelSize: Theme.fontMicro
                                                        }
                                                        HwmButton {
                                                            text: "巡检"
                                                            small: true
                                                            anchors.right: parent.right
                                                            anchors.rightMargin: 8
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            onClicked: root.reconcileServices()
                                                        }
                                                        HwmButton {
                                                            text: "添加"
                                                            small: true
                                                            anchors.right: parent.right
                                                            anchors.rightMargin: 68
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            onClicked: root.openAddManagedService()
                                                        }
                                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                                    }
                                                    Text {
                                                        Layout.fillWidth: true
                                                        Layout.preferredHeight: Theme.pageHeaderHeight
                                                        visible: root.serviceTargets.length === 0
                                                        text: "该节点未配置受管服务，点击「添加」单独设置"
                                                        color: Theme.textDim
                                                        font.pixelSize: Theme.fontSmall
                                                        leftPadding: 10
                                                        elide: Text.ElideRight
                                                        verticalAlignment: Text.AlignVCenter
                                                    }
                                                    ListView {
                                                        Layout.fillWidth: true
                                                        Layout.preferredHeight: Math.min(root.serviceTargets.length * 30, 150)
                                                        visible: root.serviceTargets.length > 0
                                                        clip: true
                                                        model: root.serviceTargets
                                                        delegate: Rectangle {
                                                            width: ListView.view.width
                                                            height: 30
                                                            color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                                            Row {
                                                                anchors.fill: parent
                                                                anchors.leftMargin: 10
                                                                anchors.rightMargin: 8
                                                                spacing: 4
                                                                Text {
                                                                    id: svcNameText
                                                                    width: 74
                                                                    text: modelData.label || modelData.name
                                                                    color: svcNameArea.containsMouse ? Theme.accent : Theme.text
                                                                    font.pixelSize: Theme.fontSmall
                                                                    elide: Text.ElideRight
                                                                    anchors.verticalCenter: parent.verticalCenter
                                                                    MouseArea {
                                                                        id: svcNameArea
                                                                        anchors.fill: parent
                                                                        hoverEnabled: true
                                                                        cursorShape: Qt.PointingHandCursor
                                                                        onClicked: root.openEditManagedService(modelData)
                                                                    }
                                                                    ToolTip.visible: svcNameArea.containsMouse
                                                                    ToolTip.delay: 500
                                                                    ToolTip.text: "点击编辑或移除"
                                                                }
                                                                Text {
                                                                    width: 42
                                                                    text: root.serviceTargetText(modelData)
                                                                    color: root.serviceTargetColor(modelData)
                                                                    font.pixelSize: Theme.fontSmall
                                                                    anchors.verticalCenter: parent.verticalCenter
                                                                    HoverHandler { id: svcHover }
                                                                    ToolTip.visible: svcHover.hovered
                                                                    ToolTip.delay: 400
                                                                    ToolTip.text: root.serviceDesiredText(modelData.desired) +
                                                                        " · " + modelData.restart_policy +
                                                                        (modelData.last_result ? " · " + modelData.last_result : "")
                                                                }
                                                                HwmButton {
                                                                    text: "重启"
                                                                    small: true
                                                                    anchors.verticalCenter: parent.verticalCenter
                                                                    onClicked: root.serviceAction(modelData.name, "restart")
                                                                }
                                                                HwmButton {
                                                                    text: modelData.status === "running" ? "停止" : "启动"
                                                                    small: true
                                                                    anchors.verticalCenter: parent.verticalCenter
                                                                    onClicked: root.serviceAction(modelData.name, modelData.status === "running" ? "stop" : "start")
                                                                }
                                                            }
                                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                                        }
                                                    }
                                                    Rectangle {
                                                        Layout.fillWidth: true
                                                        Layout.preferredHeight: 28
                                                        color: Theme.surface
                                                        Text {
                                                            anchors.left: parent.left
                                                            anchors.leftMargin: 10
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            text: "服务 / 单元"
                                                            color: Theme.textDim
                                                            font.pixelSize: Theme.fontSmall
                                                        }
                                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                                    }
                                                    ListView {
                                                        Layout.fillWidth: true
                                                        Layout.fillHeight: true
                                                        clip: true
                                                        model: root.services
                                                        delegate: Rectangle {
                                                            width: ListView.view.width
                                                            height: 34
                                                            color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                                            Row {
                                                                anchors.fill: parent
                                                                anchors.leftMargin: 10
                                                                anchors.rightMargin: 8
                                                                spacing: 4
                                                                Text {
                                                                    width: 90
                                                                    text: modelData.name
                                                                    color: Theme.text
                                                                    font.pixelSize: Theme.fontSmall
                                                                    elide: Text.ElideRight
                                                                    anchors.verticalCenter: parent.verticalCenter
                                                                }
                                                                Text {
                                                                    width: 44
                                                                    text: statusText(modelData.status)
                                                                    color: modelData.status === "running" ? Theme.success
                                                                           : (modelData.status === "stopped" ? Theme.danger : Theme.warning)
                                                                    font.pixelSize: Theme.fontSmall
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
                                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                                Text {
                                    anchors.centerIn: parent
                                    visible: !root.nodeSelected
                                    text: "请从左侧选择节点"
                                    color: Theme.textMuted
                                    font.pixelSize: Theme.fontSubtitle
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
                                        Row {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            spacing: 0
                                            Text { width: 54; text: "状态"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 110; text: "节点"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 76; text: "分组"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 56; text: "类型"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                            Text { width: 64; text: "版本"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                            Text { text: "操作"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                        }
                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.line }
                                    }
                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        model: root.nodes
                                        delegate: Rectangle {
                                            width: ListView.view.width
                                            height: 34
                                            color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                            Row {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                spacing: 0
                                                Text {
                                                    width: 54
                                                    text: root.nodeStateText(modelData.status)
                                                    color: root.nodeStateColor(modelData.status)
                                                    font.pixelSize: Theme.fontSmall
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text { width: 110; text: modelData.name; color: Theme.text; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                Text { width: 76; text: modelData.group_name; color: Theme.textDim; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                Text { width: 56; text: modelData.type === "workstation" ? "工作机" : "主机"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                                Text { width: 64; text: modelData.agent_version || "-"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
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
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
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
                                                    Text { width: 90; text: modelData.group_name; color: Theme.text; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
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
                    onVisibleChanged: {
                        // 离开配置页时自动暂存未保存草稿 (UX-04)
                        if (!visible) {
                            if (root.cfgReady && root.loggedIn && root.cfgIsDirty())
                                root.stashConfigDraft(root.cfgNodeId, cfgPath.text.trim());
                            return;
                        }
                        // 默认优先选在线节点：节点列表按注册顺序排列，旧的离线测试节点
                        // 可能排在前面，若默认落在离线节点上，读取/下发都会 409 NODE_OFFLINE
                        if (visible && root.loggedIn) {
                            if (root.nodes.length > 0) {
                                var cur = cfgNodeCombo.currentIndex;
                                var preferId = (cur >= 0 && cur < root.nodes.length) ? root.nodes[cur].id : root.cfgNodeId;
                                var pick = root.preferredOnlineNodeIndex(preferId);
                                if (pick >= 0) {
                                    cfgNodeCombo.currentIndex = pick;
                                    root.onCfgNodeChanged(pick);
                                }
                            }
                            root.maybeRestoreConfigDraft();
                            root.refreshConfigs();
                            root.updateRecentPaths();
                        }
                    }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 16
                        spacing: 12

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Theme.pageHeaderHeight
                            spacing: Theme.space3
                            Text { text: "配置下发"; color: Theme.text; font.pixelSize: Theme.fontSection; font.bold: true }
                            Text {
                                text: cfgNodeCombo.currentIndex >= 0 ? ("当前目标：" + (cfgNodeCombo.currentText || "")) : "请选择目标节点"
                                color: Theme.textDim
                                font.pixelSize: Theme.fontBody
                                elide: Text.ElideRight
                                Layout.maximumWidth: 420
                            }
                            Item { Layout.fillWidth: true }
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
                                width: Math.max(Theme.configPanelMinWidth,
                                                Math.min(Theme.configPanelMaxWidth,
                                                         parent.width * Theme.configPanelWidthRatio))
                                color: Theme.surface
                                radius: Theme.radiusMd
                                border.color: Theme.line
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 14
                                    spacing: 8

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.space2
                                        Text { text: "编辑并下发配置"; color: Theme.text; font.pixelSize: Theme.fontSubtitle; font.bold: true }
                                        Item { Layout.fillWidth: true }
                                        HwmBadge {
                                            text: root.cfgDraftRestored ? "已恢复草稿"
                                                  : (root.cfgLoadedPath !== "" ? (root.cfgRecordDrift ? "已加载·漂移" : "已加载") : "未读取")
                                            tone: root.cfgDraftRestored ? "warning"
                                                  : (root.cfgLoadedPath !== "" ? (root.cfgRecordDrift ? "warning" : "success") : "muted")
                                        }
                                    }

                                    Text {
                                        visible: !root.canWriteConfig()
                                        Layout.fillWidth: true
                                        text: "只读角色：可读取配置，不能保存、回滚或重启服务"
                                        color: Theme.danger
                                        font.pixelSize: Theme.fontSmall
                                        wrapMode: Text.Wrap
                                    }

                                    Rectangle {
                                        visible: root.cfgDraftRestored
                                        Layout.fillWidth: true
                                        implicitHeight: cfgDraftRow.implicitHeight + 12
                                        color: Theme.warningSoft
                                        radius: Theme.radiusSm
                                        RowLayout {
                                            id: cfgDraftRow
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            anchors.leftMargin: 10
                                            anchors.rightMargin: 8
                                            anchors.verticalCenter: parent.verticalCenter
                                            spacing: 6
                                            Text {
                                                Layout.fillWidth: true
                                                text: "已自动恢复未保存草稿（" + root.cfgDraftRestoreTime + " 暂存）"
                                                color: Theme.warning
                                                font.pixelSize: Theme.fontSmall
                                                wrapMode: Text.Wrap
                                            }
                                            HwmButton {
                                                text: "丢弃"
                                                small: true
                                                onClicked: root.discardConfigDraft()
                                            }
                                        }
                                    }

                                    Text {
                                        visible: root.cfgRecordDrift && root.cfgNodeId !== "" && root.cfgPathError === ""
                                        Layout.fillWidth: true
                                        text: "提示：该路径节点现状与上次下发不一致（已漂移），保存前请确认差异"
                                        color: Theme.warning
                                        font.pixelSize: Theme.fontSmall
                                        wrapMode: Text.Wrap
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.space2
                                        Text { text: "目标节点"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; Layout.preferredWidth: Theme.inlineLabelWidth }
                                        HwmCombo {
                                            id: cfgNodeCombo
                                            Layout.fillWidth: true
                                            model: root.nodes
                                            textRole: "display_name"
                                            onActivated: function(index) { root.onCfgNodeChanged(index) }
                                        }
                                        HwmBadge {
                                            visible: cfgNodeCombo.currentIndex >= 0 && cfgNodeCombo.currentIndex < root.nodes.length
                                            text: cfgNodeCombo.currentIndex >= 0 && cfgNodeCombo.currentIndex < root.nodes.length
                                                  ? root.nodeStateText(root.cfgCurrentNodeStatus()) : ""
                                            tone: root.cfgCurrentNodeTone()
                                            showDot: true
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.space2
                                        Text { text: "配置模板"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; Layout.preferredWidth: Theme.inlineLabelWidth }
                                        HwmCombo {
                                            id: cfgProfileCombo
                                            Layout.fillWidth: true
                                            model: root.cfgProfileOptions
                                            textRole: "label"
                                            onActivated: function(index) {
                                                var id = (index >= 0 && index < root.cfgProfileOptions.length) ? root.cfgProfileOptions[index].id : "";
                                                root.applyProfileSelection(id);
                                            }
                                        }
                                    }

                                    Text {
                                        visible: root.cfgProfileNote.length > 0
                                        Layout.fillWidth: true
                                        text: root.cfgProfileNote
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontSmall
                                        wrapMode: Text.Wrap
                                    }

                                    Text {
                                        visible: root.cfgProfileReadOnly
                                        Layout.fillWidth: true
                                        text: root.cfgProfileReadOnlyReason
                                        color: Theme.danger
                                        font.pixelSize: Theme.fontSmall
                                        wrapMode: Text.Wrap
                                    }

                                    Text {
                                        visible: root.cfgProfileAdminOnly && !root.isAdminRole()
                                        Layout.fillWidth: true
                                        text: "该配置模板属于系统敏感路径（systemd 单元等），仅管理员可保存"
                                        color: Theme.danger
                                        font.pixelSize: Theme.fontSmall
                                        wrapMode: Text.Wrap
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.space2
                                        Text { text: "文件路径"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; Layout.preferredWidth: Theme.inlineLabelWidth }
                                        HwmField {
                                            id: cfgPath
                                            Layout.fillWidth: true
                                            placeholderText: "绝对路径，例如 /etc/default/vision"
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.fontSmall
                                            onTextChanged: root.onCfgPathEdited()
                                        }
                                        HwmButton {
                                            text: "最近"
                                            small: true
                                            enabled: !root.cfgBusy
                                            onClicked: { root.updateRecentPaths(); recentPathPopup.open(); }
                                        }
                                        HwmButton {
                                            text: "快照"
                                            small: true
                                            enabled: !root.cfgBusy && !root.cfgProfileReadOnly && root.cfgNodeId !== "" && root.cfgPathError === ""
                                            onClicked: root.loadObservedSnapshot(root.cfgNodeId, cfgPath.text.trim())
                                        }
                                        HwmButton {
                                            text: root.cfgBusy ? "读取中…" : "读取配置"
                                            small: true
                                            enabled: !root.cfgBusy && !root.cfgProfileReadOnly && root.cfgPathError === ""
                                            onClicked: root.readConfig()
                                        }
                                    }

                                    Text {
                                        visible: root.cfgPathError.length > 0
                                        Layout.fillWidth: true
                                        text: root.cfgPathError
                                        color: Theme.danger
                                        font.pixelSize: Theme.fontSmall
                                        wrapMode: Text.Wrap
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.space2
                                        Text { text: "重启服务(可选)"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; Layout.preferredWidth: Theme.inlineLabelWidthWide }
                                        HwmField {
                                            id: cfgRestartService
                                            Layout.fillWidth: true
                                            readOnly: !root.canWriteConfig()
                                            placeholderText: "留空不重启，例如 vision"
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.fontSmall
                                        }
                                        HwmButton {
                                            text: "选择服务"
                                            small: true
                                            enabled: root.canWriteConfig()
                                            onClicked: root.openServicePicker()
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 6
                                        Text { text: "文件内容"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                        Text { text: root.cfgFormatLabel; color: Theme.textMuted; font.pixelSize: Theme.fontSmall }
                                        Item { Layout.fillWidth: true }
                                        Text {
                                            text: cfgContent.text.length + " B / 1 MB"
                                            color: cfgContent.text.length > 1048576 ? Theme.danger : Theme.textMuted
                                            font.pixelSize: Theme.fontMicro
                                        }
                                        HwmButton {
                                            text: "结构化表单"
                                            small: true
                                            primary: root.cfgFormMode
                                            onClicked: root.switchConfigMode(true)
                                        }
                                        HwmButton {
                                            text: "文本编辑"
                                            small: true
                                            primary: !root.cfgFormMode
                                            onClicked: root.switchConfigMode(false)
                                        }
                                    }

                                    Text {
                                        visible: root.cfgStatusText.length > 0
                                        Layout.fillWidth: true
                                        text: root.cfgStatusText
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontSmall
                                        wrapMode: Text.Wrap
                                    }

                                    Text {
                                        visible: root.cfgValidationError.length > 0
                                        Layout.fillWidth: true
                                        text: root.cfgValidationError
                                        color: Theme.danger
                                        font.pixelSize: Theme.fontSmall
                                        wrapMode: Text.Wrap
                                    }

                                    Repeater {
                                        model: root.cfgWarnings
                                        Text {
                                            Layout.fillWidth: true
                                            text: "提示：" + modelData
                                            color: Theme.warning
                                            font.pixelSize: Theme.fontSmall
                                            wrapMode: Text.Wrap
                                        }
                                    }

                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        Layout.minimumHeight: Theme.configEditorMinHeight
                                        color: Theme.rowAlt
                                        radius: Theme.radiusSm
                                        border.color: Theme.lineSoft
                                        border.width: 1

                                        ScrollView {
                                            id: cfgFormScroll
                                            anchors.fill: parent
                                            anchors.margins: 1
                                            clip: true
                                            visible: root.cfgFormMode
                                            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                                            Column {
                                                width: cfgFormScroll.availableWidth
                                                spacing: 0

                                                Repeater {
                                                    model: root.cfgFormRows
                                                    delegate: Item {
                                                        width: parent.width
                                                        height: modelData.type === "group" ? Theme.formGroupHeight : Theme.formFieldHeight

                                                        Rectangle {
                                                            visible: modelData.type === "group"
                                                            width: parent.width
                                                            height: Theme.formGroupHeight
                                                            color: Theme.surface
                                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                                            Text {
                                                                anchors.left: parent.left
                                                                anchors.leftMargin: Theme.space3
                                                                anchors.verticalCenter: parent.verticalCenter
                                                                text: modelData.type === "group" ? modelData.title : ""
                                                                color: Theme.text
                                                                font.pixelSize: Theme.fontSmall
                                                                font.bold: true
                                                            }
                                                        }

                                                        RowLayout {
                                                            visible: modelData.type === "field"
                                                            anchors.fill: parent
                                                            anchors.leftMargin: Theme.space3
                                                            anchors.rightMargin: Theme.space3
                                                            spacing: Theme.space2
                                                            Text {
                                                                Layout.preferredWidth: Theme.formLabelWidth
                                                                Layout.alignment: Qt.AlignVCenter
                                                                text: modelData.type === "field" ? ((modelData.required ? "* " : "") + modelData.label) : ""
                                                                color: modelData.type === "field" && (modelData.help || "").length > 0 ? Theme.text : Theme.textDim
                                                                font.pixelSize: Theme.fontSmall
                                                                font.family: Theme.fontMono
                                                                elide: Text.ElideRight
                                                                HoverHandler { id: cfgFieldHover }
                                                                ToolTip.visible: cfgFieldHover.hovered && modelData.type === "field" && (modelData.help || "").length > 0
                                                                ToolTip.text: modelData.type === "field" ? (modelData.help || "") : ""
                                                                ToolTip.delay: 400
                                                            }
                                                            HwmCombo {
                                                                visible: modelData.type === "field" && modelData.profileType === "enum"
                                                                Layout.fillWidth: true
                                                                Layout.alignment: Qt.AlignVCenter
                                                                model: modelData.type === "field" ? modelData.enumModel : []
                                                                textRole: "label"
                                                                currentIndex: modelData.type === "field" ? modelData.enumIndex : 0
                                                                onActivated: function(index) {
                                                                    if (modelData.type === "field" && index >= 0 && index < modelData.enumModel.length)
                                                                        root.updateConfigField(modelData.fieldIndex, modelData.enumModel[index].value);
                                                                }
                                                            }
                                                            HwmCombo {
                                                                visible: modelData.type === "field" && modelData.profileType !== "enum" && modelData.kind === "boolean"
                                                                Layout.fillWidth: true
                                                                Layout.alignment: Qt.AlignVCenter
                                                                model: ["false", "true"]
                                                                currentIndex: modelData.type === "field" && modelData.value === "true" ? 1 : 0
                                                                onActivated: function(index) {
                                                                    root.updateConfigField(modelData.fieldIndex, index === 1 ? "true" : "false")
                                                                }
                                                            }
                                                            HwmField {
                                                                visible: modelData.type === "field" && modelData.profileType !== "enum" && modelData.kind !== "boolean"
                                                                Layout.fillWidth: true
                                                                Layout.alignment: Qt.AlignVCenter
                                                                text: modelData.type === "field" ? modelData.value : ""
                                                                font.family: Theme.fontMono
                                                                font.pixelSize: Theme.fontSmall
                                                                placeholderText: modelData.type === "field"
                                                                                 ? ((modelData.help || "").length > 0 ? modelData.help : (modelData.kind === "json" ? "JSON 值" : ""))
                                                                                 : ""
                                                                onEditingFinished: {
                                                                    if (modelData.type === "field")
                                                                        root.updateConfigField(modelData.fieldIndex, text)
                                                                }
                                                            }
                                                        }
                                                    }
                                                }

                                                Text {
                                                    visible: root.cfgFields.length === 0
                                                    width: parent.width
                                                    topPadding: 24
                                                    horizontalAlignment: Text.AlignHCenter
                                                    text: root.cfgFormatLabel === "JSON 解析失败" ? "内容不是合法 JSON，请切换到「文本编辑」检查" : "当前文件暂不支持表单编辑，请切换到「文本编辑」直接修改"
                                                    color: Theme.textMuted
                                                    font.pixelSize: Theme.fontSmall
                                                    wrapMode: Text.Wrap
                                                }
                                            }
                                        }

                                        ScrollView {
                                            id: cfgEditorScroll
                                            anchors.fill: parent
                                            anchors.margins: 1
                                            clip: true
                                            visible: !root.cfgFormMode
                                            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                                            ScrollBar.horizontal: ScrollBar { policy: ScrollBar.AlwaysOff }

                                            TextArea {
                                                id: cfgContent
                                                width: cfgEditorScroll.availableWidth
                                                height: Math.max(cfgEditorScroll.availableHeight, implicitHeight)
                                                color: Theme.text
                                                font.family: Theme.fontMono
                                                font.pixelSize: Theme.fontBody
                                                wrapMode: TextEdit.Wrap
                                                selectByMouse: true
                                                leftPadding: 12
                                                rightPadding: 12
                                                topPadding: 10
                                                bottomPadding: 10
                                                background: Rectangle { color: "transparent" }
                                                onTextChanged: root.updateConfigDiff()
                                            }
                                        }
                                    }

                                    Rectangle {
                                        visible: root.cfgRestartBannerText().length > 0
                                        Layout.fillWidth: true
                                        implicitHeight: cfgRestartBannerTextItem.implicitHeight + 16
                                        color: cfgRestartService.text.trim().length > 0 ? Theme.warningSoft : Theme.rowAlt
                                        radius: Theme.radiusSm
                                        border.color: cfgRestartService.text.trim().length > 0 ? Theme.warning : Theme.lineSoft
                                        border.width: 1
                                        Text {
                                            id: cfgRestartBannerTextItem
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            anchors.leftMargin: 10
                                            anchors.rightMargin: 10
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: root.cfgRestartBannerText()
                                            color: cfgRestartService.text.trim().length > 0 ? Theme.warning : Theme.textDim
                                            font.pixelSize: Theme.fontSmall
                                            font.bold: cfgRestartService.text.trim().length > 0
                                            wrapMode: Text.Wrap
                                        }
                                    }

                                    Rectangle {
                                        Layout.fillWidth: true
                                        implicitHeight: cfgSaveBar.implicitHeight + 18
                                        color: Theme.surfaceAlt
                                        radius: Theme.radiusSm
                                        border.color: Theme.lineSoft
                                        border.width: 1

                                        RowLayout {
                                            id: cfgSaveBar
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            anchors.leftMargin: Theme.space3
                                            anchors.rightMargin: Theme.space3
                                            anchors.verticalCenter: parent.verticalCenter
                                            spacing: Theme.space2
                                            Text {
                                                Layout.fillWidth: true
                                                text: root.cfgAllowedRootsHint()
                                                color: Theme.textMuted
                                                font.pixelSize: Theme.fontSmall
                                                wrapMode: Text.Wrap
                                            }
                                            HwmButton {
                                                large: true
                                                primary: cfgRestartService.text.trim().length === 0 && !root.cfgProfileAdminOnly
                                                caution: cfgRestartService.text.trim().length > 0 && !root.cfgProfileAdminOnly
                                                solidDanger: root.cfgProfileAdminOnly
                                                text: root.cfgBusy ? "处理中…"
                                                      : (root.cfgProfileReadOnly ? "只读模板"
                                                         : (root.cfgConfigUnchanged() ? "内容未修改"
                                                            : (cfgRestartService.text.trim().length > 0 ? "保存并重启服务" : "保存配置")))
                                                enabled: root.canWriteConfig() && !root.cfgBusy && !root.cfgProfileReadOnly
                                                         && (!root.cfgProfileAdminOnly || root.isAdminRole())
                                                         && cfgContent.text.length > 0 && !root.cfgConfigUnchanged()
                                                onClicked: root.applyConfig()
                                            }
                                        }
                                    }
                                }
                            }

                            ColumnLayout {
                                anchors.left: cfgLeftPanel.right
                                anchors.leftMargin: 10
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                spacing: 10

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
                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: Theme.space3
                                                anchors.rightMargin: Theme.space3
                                                spacing: Theme.space2
                                                Text { text: "变更对比"; color: Theme.text; font.pixelSize: Theme.fontSubtitle; font.bold: true }
                                                Text {
                                                    text: root.cfgDiffSummary
                                                    color: root.cfgDiffLines.length === 0 ? Theme.textMuted : Theme.accent
                                                    font.pixelSize: Theme.fontSmall
                                                }
                                                HwmBadge {
                                                    visible: root.cfgRecordDrift
                                                    text: "已漂移"
                                                    tone: "warning"
                                                }
                                                Item { Layout.fillWidth: true }
                                                Text {
                                                    visible: root.cfgObservedInfo.length > 0
                                                    text: root.cfgObservedInfo
                                                    color: root.cfgRecordDrift ? Theme.warning : Theme.textMuted
                                                    font.pixelSize: Theme.fontSmall
                                                    elide: Text.ElideRight
                                                    Layout.maximumWidth: 300
                                                }
                                                HwmButton {
                                                    text: root.cfgDiffWrap ? "单行显示" : "长行换行"
                                                    small: true
                                                    onClicked: root.cfgDiffWrap = !root.cfgDiffWrap
                                                }
                                                HwmBadge {
                                                    visible: root.cfgOriginal !== ""
                                                    text: "已加载原件"
                                                    tone: "success"
                                                }
                                            }
                                        }

                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 24
                                            color: Theme.surface
                                            Row {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                spacing: 0
                                                Text { width: 34; text: "原行"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; anchors.verticalCenter: parent.verticalCenter }
                                                Text { width: 34; text: "新行"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; anchors.verticalCenter: parent.verticalCenter }
                                                Text { width: 16; text: ""; color: Theme.textDim; font.pixelSize: Theme.fontMicro; anchors.verticalCenter: parent.verticalCenter }
                                                Text { text: "变更内容"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; anchors.verticalCenter: parent.verticalCenter }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                        }

                                        ListView {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            clip: true
                                            visible: root.cfgDiffLines.length > 0
                                            model: root.cfgDiffLines
                                            delegate: Rectangle {
                                                width: ListView.view.width
                                                height: Math.max(Theme.diffRowHeight, diffLineText.implicitHeight + 4)
                                                color: modelData.type === "add" ? Theme.successSoft
                                                     : (modelData.type === "del" ? Theme.dangerSoft : "transparent")
                                                Text {
                                                    x: 10
                                                    y: 2
                                                    width: 34
                                                    text: modelData.oldNo > 0 ? String(modelData.oldNo) : ""
                                                    color: Theme.textMuted
                                                    font.pixelSize: Theme.fontMicro
                                                    font.family: Theme.fontMono
                                                }
                                                Text {
                                                    x: 44
                                                    y: 2
                                                    width: 34
                                                    text: modelData.newNo > 0 ? String(modelData.newNo) : ""
                                                    color: Theme.textMuted
                                                    font.pixelSize: Theme.fontMicro
                                                    font.family: Theme.fontMono
                                                }
                                                Text {
                                                    x: 78
                                                    y: 2
                                                    width: 16
                                                    text: modelData.type === "add" ? "+" : (modelData.type === "del" ? "-" : " ")
                                                    color: modelData.type === "add" ? Theme.success
                                                         : (modelData.type === "del" ? Theme.danger : Theme.textMuted)
                                                    font.pixelSize: Theme.fontSmall
                                                    font.bold: modelData.type !== "same"
                                                    font.family: Theme.fontMono
                                                }
                                                Text {
                                                    id: diffLineText
                                                    x: 94
                                                    y: 2
                                                    width: Math.max(40, parent.width - 104)
                                                    text: modelData.text.length > 0 ? modelData.text : " "
                                                    color: modelData.type === "add" ? Theme.success
                                                         : (modelData.type === "del" ? Theme.danger : Theme.textDim)
                                                    font.pixelSize: Theme.fontSmall
                                                    font.family: Theme.fontMono
                                                    wrapMode: root.cfgDiffWrap ? Text.Wrap : Text.NoWrap
                                                    elide: root.cfgDiffWrap ? Text.ElideNone : Text.ElideRight
                                                }
                                                HoverHandler { id: diffLineHover }
                                                ToolTip.visible: diffLineHover.hovered && !root.cfgDiffWrap
                                                ToolTip.text: modelData.text
                                                ToolTip.delay: 400
                                            }
                                        }

                                        HwmEmptyState {
                                            visible: root.cfgDiffLines.length === 0
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            title: root.cfgOriginal === "" && cfgContent.text.length === 0 ? "尚未读取或编辑配置" : "内容未修改"
                                            hint: root.cfgOriginal === "" && cfgContent.text.length === 0
                                                  ? "选择节点与路径后点击「读取配置」，或直接编辑左侧文件内容"
                                                  : "修改左侧文件内容后，这里会实时显示行级差异"
                                        }
                                    }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: Math.max(Theme.subPanelMinHeight,
                                                                    Math.min(Theme.subPanelMaxHeight,
                                                                             (parent ? parent.height : 700) * Theme.subPanelHeightRatio))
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
                                            Layout.preferredHeight: Theme.panelHeaderHeight
                                            color: Theme.surface
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                anchors.rightMargin: 12
                                                spacing: Theme.space2
                                                HwmButton {
                                                    text: "配置文件 " + (root.cfgRecordsAllNodes ? root.configs.length : root.cfgNodeRecords.length)
                                                    small: true
                                                    primary: root.cfgRightTab === "records"
                                                    onClicked: root.cfgRightTab = "records"
                                                }
                                                HwmButton {
                                                    text: "版本历史 " + root.cfgVersions.length
                                                    small: true
                                                    primary: root.cfgRightTab === "versions"
                                                    onClicked: root.cfgRightTab = "versions"
                                                }
                                                HwmButton {
                                                    text: "操作结果" + (root.cfgLastResultTime !== "" ? " · " + root.cfgLastResultTime : "")
                                                    small: true
                                                    primary: root.cfgRightTab === "result"
                                                    onClicked: root.cfgRightTab = "result"
                                                }
                                                Item { Layout.fillWidth: true }
                                                HwmButton {
                                                    visible: root.cfgRightTab === "records"
                                                    text: root.cfgRecordsAllNodes ? "仅看当前节点" : "查看全部节点"
                                                    small: true
                                                    onClicked: root.cfgRecordsAllNodes = !root.cfgRecordsAllNodes
                                                }
                                                Text {
                                                    visible: root.cfgRightTab === "records"
                                                    text: root.cfgDriftCount() > 0 ? ("漂移 " + root.cfgDriftCount() + " 项") : "点击记录先确认再读取"
                                                    color: root.cfgDriftCount() > 0 ? Theme.warning : Theme.textMuted
                                                    font.pixelSize: Theme.fontSmall
                                                }
                                                Text {
                                                    visible: root.cfgRightTab === "versions"
                                                    text: root.cfgLoadedPath !== "" ? root.cfgLoadedPath : "读取配置后显示该文件的历史版本"
                                                    color: Theme.textMuted
                                                    font.pixelSize: Theme.fontSmall
                                                    elide: Text.ElideMiddle
                                                    Layout.maximumWidth: 300
                                                }
                                                Text {
                                                    visible: root.cfgRightTab === "result"
                                                    text: "完整结果与操作时间线"
                                                    color: Theme.textMuted
                                                    font.pixelSize: Theme.fontSmall
                                                }
                                            }
                                        }

                                        // 配置文件清单
                                        Item {
                                            visible: root.cfgRightTab === "records"
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true

                                            ColumnLayout {
                                                anchors.fill: parent
                                                spacing: 0

                                                Rectangle {
                                                    Layout.fillWidth: true
                                                    Layout.preferredHeight: Theme.tableHeaderHeight
                                                    color: Theme.surface
                                                    Row {
                                                        anchors.fill: parent
                                                        anchors.leftMargin: 10
                                                        spacing: 0
                                                        Text { width: 110; text: "节点"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: Math.max(80, parent.width - 322); text: "路径"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 40; text: "版本"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 94; text: "现状/状态"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 68; text: "更新时间"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                                    }
                                                    Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.line }
                                                }

                                                ListView {
                                                    Layout.fillWidth: true
                                                    Layout.fillHeight: true
                                                    clip: true
                                                    visible: (root.cfgRecordsAllNodes ? root.configs.length : root.cfgNodeRecords.length) > 0
                                                    model: root.cfgRecordsAllNodes ? root.configs : root.cfgNodeRecords
                                                    delegate: Rectangle {
                                                        width: ListView.view.width
                                                        height: Theme.rowHeightCompact
                                                        color: root.cfgNodeId === modelData.node_id && cfgPath.text === modelData.path
                                                               ? Theme.accentSoft
                                                               : (cfgRecMouse.containsMouse ? Theme.rowHover
                                                                  : (index % 2 === 0 ? Theme.surface : Theme.rowAlt))
                                                        Row {
                                                            anchors.fill: parent
                                                            anchors.leftMargin: 10
                                                            spacing: 0
                                                            Text {
                                                                width: 110
                                                                text: modelData.node_name || modelData.node_id
                                                                color: root.cfgNodeId === modelData.node_id && cfgPath.text === modelData.path ? Theme.accent : Theme.text
                                                                font.pixelSize: Theme.fontSmall
                                                                elide: Text.ElideRight
                                                                anchors.verticalCenter: parent.verticalCenter
                                                            }
                                                            Text {
                                                                width: Math.max(80, parent.width - 322)
                                                                text: modelData.path
                                                                color: Theme.textDim
                                                                font.pixelSize: Theme.fontSmall
                                                                font.family: Theme.fontMono
                                                                elide: Text.ElideMiddle
                                                                anchors.verticalCenter: parent.verticalCenter
                                                            }
                                                            Text { width: 40; text: modelData.has_applied ? ("v" + (modelData.version || 0)) : "-"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                            Item {
                                                                width: 94
                                                                height: parent.height
                                                                HwmBadge {
                                                                    anchors.verticalCenter: parent.verticalCenter
                                                                    text: root.configStateText(modelData.status)
                                                                    tone: root.configTone(modelData.status)
                                                                }
                                                            }
                                                            Text { width: 68; text: root.fmtTime(modelData.observed_at && !modelData.has_applied ? modelData.observed_at : modelData.updated_at); color: Theme.textDim; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                        }
                                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                                        MouseArea {
                                                            id: cfgRecMouse
                                                            anchors.fill: parent
                                                            hoverEnabled: true
                                                            onClicked: root.requestLoadConfigRecord(modelData)
                                                        }
                                                    }
                                                }

                                                HwmEmptyState {
                                                    visible: (root.cfgRecordsAllNodes ? root.configs.length : root.cfgNodeRecords.length) === 0
                                                    Layout.fillWidth: true
                                                    Layout.fillHeight: true
                                                    title: root.cfgNodeId === "" && !root.cfgRecordsAllNodes ? "请先选择节点" : "暂无配置文件记录"
                                                    hint: "读取或下发配置后会记录当前节点基线；点击记录先确认再读取"
                                                }
                                            }
                                        }

                                        // 版本历史
                                        Item {
                                            visible: root.cfgRightTab === "versions"
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true

                                            ColumnLayout {
                                                anchors.fill: parent
                                                spacing: 0

                                                Rectangle {
                                                    Layout.fillWidth: true
                                                    Layout.preferredHeight: 28
                                                    color: Theme.surface
                                                    Row {
                                                        anchors.fill: parent
                                                        anchors.leftMargin: 10
                                                        anchors.rightMargin: 10
                                                        spacing: 0
                                                        Text { width: 50; text: "版本"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 74; text: "时间"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 80; text: "操作者"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { width: 64; text: "大小"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                                        Text { text: "SHA-256"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                                        Item { width: 56 }
                                                    }
                                                    Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.line }
                                                }

                                                ListView {
                                                    Layout.fillWidth: true
                                                    Layout.fillHeight: true
                                                    clip: true
                                                    visible: root.cfgVersions.length > 0
                                                    model: root.cfgVersions
                                                    delegate: Rectangle {
                                                        width: ListView.view.width
                                                        height: 30
                                                        color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                                        Row {
                                                            anchors.fill: parent
                                                            anchors.leftMargin: 10
                                                            anchors.rightMargin: 10
                                                            spacing: 0
                                                            Text { width: 50; text: "v" + (modelData.version || 0); color: Theme.text; font.pixelSize: Theme.fontSmall; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                            Text { width: 74; text: root.fmtTime(modelData.created_at); color: Theme.textDim; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                            Text { width: 80; text: modelData.created_by || "-"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                            Text { width: 64; text: (modelData.size || 0) + " B"; color: Theme.textDim; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                            Text { width: Math.max(60, parent.width - 324); text: String(modelData.sha256 || "").substring(0, 12); color: Theme.textMuted; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                            HwmButton {
                                                                width: 56
                                                                small: true
                                                                enabled: root.canWriteConfig() && !root.cfgBusy
                                                                text: "回滚"
                                                                anchors.verticalCenter: parent.verticalCenter
                                                                onClicked: root.rollbackConfig(modelData.version)
                                                            }
                                                        }
                                                        Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                                    }
                                                }

                                                HwmEmptyState {
                                                    visible: root.cfgVersions.length === 0
                                                    Layout.fillWidth: true
                                                    Layout.fillHeight: true
                                                    title: "暂无历史版本"
                                                    hint: "读取并保存配置后，每次下发都会记录版本，可一键回滚"
                                                }
                                            }
                                        }

                                        // 操作结果与时间线
                                        Item {
                                            visible: root.cfgRightTab === "result"
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true

                                            ColumnLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 12
                                                anchors.rightMargin: 12
                                                spacing: 6

                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    Layout.topMargin: 8
                                                    spacing: Theme.space2
                                                    HwmBadge {
                                                        visible: root.cfgLastResultTitle !== ""
                                                        text: root.cfgLastResultOk ? "成功" : "失败"
                                                        tone: root.cfgLastResultOk ? "success" : "danger"
                                                    }
                                                    Text {
                                                        Layout.fillWidth: true
                                                        text: root.cfgLastResultTitle !== "" ? root.cfgLastResultTitle : "暂无操作结果"
                                                        color: root.cfgLastResultTitle === "" ? Theme.textMuted : Theme.text
                                                        font.pixelSize: Theme.fontBody
                                                        font.bold: true
                                                        elide: Text.ElideRight
                                                    }
                                                    Text {
                                                        visible: root.cfgLastResultTime !== ""
                                                        text: root.cfgLastResultTime
                                                        color: Theme.textMuted
                                                        font.pixelSize: Theme.fontSmall
                                                        font.family: Theme.fontMono
                                                    }
                                                    HwmButton {
                                                        visible: root.cfgLastResultOk === false && root.cfgRetryAction !== null
                                                        text: "重试"
                                                        small: true
                                                        onClicked: root.retryLastAction()
                                                    }
                                                }

                                                ScrollView {
                                                    Layout.fillWidth: true
                                                    Layout.preferredHeight: 78
                                                    clip: true
                                                    visible: root.cfgLastResultDetail !== ""
                                                    Text {
                                                        width: parent.width
                                                        text: root.cfgLastResultDetail
                                                        color: root.cfgLastResultOk ? Theme.textDim : Theme.danger
                                                        font.pixelSize: Theme.fontSmall
                                                        font.family: Theme.fontMono
                                                        wrapMode: Text.Wrap
                                                        padding: 8
                                                    }
                                                }

                                                Text {
                                                    visible: root.cfgTimeline.length > 0
                                                    Layout.fillWidth: true
                                                    text: "操作时间线"
                                                    color: Theme.textMuted
                                                    font.pixelSize: Theme.fontSmall
                                                }

                                                ListView {
                                                    Layout.fillWidth: true
                                                    Layout.fillHeight: true
                                                    clip: true
                                                    visible: root.cfgTimeline.length > 0
                                                    model: root.cfgTimeline
                                                    delegate: Rectangle {
                                                        width: ListView.view.width
                                                        height: 24
                                                        color: "transparent"
                                                        Row {
                                                            anchors.fill: parent
                                                            spacing: 8
                                                            Text { width: 62; text: modelData.time; color: Theme.textMuted; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                            Text { width: 18; text: modelData.ok ? "成功" : "失败"; color: modelData.ok ? Theme.success : Theme.danger; font.pixelSize: Theme.fontMicro; anchors.verticalCenter: parent.verticalCenter }
                                                            Text { width: Math.max(60, parent.width - 100); text: modelData.title; color: Theme.textDim; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                        }
                                                    }
                                                }

                                                HwmEmptyState {
                                                    visible: root.cfgLastResultDetail === "" && root.cfgTimeline.length === 0
                                                    Layout.fillWidth: true
                                                    Layout.fillHeight: true
                                                    title: "暂无操作记录"
                                                    hint: "读取、下发与回滚的完整结果会显示在这里"
                                                }
                                            }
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
                    onVisibleChanged: {
                        if (visible && root.loggedIn) {
                            root.ensureCommandNodeSelection();
                            root.refreshCommandNodePolicy();
                        }
                    }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 16
                        spacing: 12

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Theme.pageHeaderHeight
                            spacing: Theme.space3
                            Text { text: "远程命令"; color: Theme.text; font.pixelSize: Theme.fontSection; font.bold: true }
                            Text { text: "向在线节点下发命令并回显输出"; color: Theme.textDim; font.pixelSize: Theme.fontBody }
                            Item { Layout.fillWidth: true }
                            Text { text: "重复提交自动去重 · 输出最多保留 2 MB"; color: Theme.textMuted; font.pixelSize: Theme.fontSmall }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 96
                            color: Theme.surface
                            radius: Theme.radiusMd
                            border.color: Theme.line
                            border.width: 1

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 12
                                spacing: 8

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8
                                    Text { text: "目标节点"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                    HwmCombo {
                                        id: cmdNodeCombo
                                        model: root.nodes
                                        textRole: "display_name"
                                        Layout.preferredWidth: 240
                                        onActivated: function(index) {
                                            if (index >= 0 && index < root.nodes.length) {
                                                root.cmdNodeId = root.nodes[index].id;
                                                root.loadNodePolicy(root.cmdNodeId);
                                                var n = root.nodes[index];
                                                var osName = String(n.os || "").toLowerCase();
                                                var isWin = osName.indexOf("windows") >= 0 || (osName === "" && n.type === "workstation");
                                                cmdShell.currentIndex = isWin ? 1 : 0;
                                            }
                                        }
                                    }
                                    HwmBadge {
                                        visible: root.nodes.length > 0 && cmdNodeCombo.currentIndex >= 0 && cmdNodeCombo.currentIndex < root.nodes.length
                                        text: visible && root.cmdSelectedNode() ? root.nodeStateText(root.cmdSelectedNode().status) : ""
                                        tone: root.cmdSelectedNode() ? root.nodeStatusTone(root.cmdSelectedNode().status) : "muted"
                                    }
                                    Text { text: "执行环境"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                    HwmCombo {
                                        id: cmdShell
                                        model: ["Bash（Linux）", "CMD（Windows）", "PowerShell（Windows）"]
                                        Layout.preferredWidth: 150
                                    }
                                    Text { text: "超时(秒)"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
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
                                        enabled: cmdInput.text.trim().length > 0 && root.cmdSelectedNodeOnline()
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
                                    Text { text: "命令"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                    HwmField {
                                        id: cmdInput
                                        Layout.fillWidth: true
                                        placeholderText: "例如：hostname / uname -a / systemctl status vision"
                                        font.family: Theme.fontMono
                                        onAccepted: root.runCommand()
                                    }
                                    Text { text: root.cmdError; color: Theme.danger; font.pixelSize: Theme.fontSmall }
                                }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 112
                            color: Theme.surface
                            radius: Theme.radiusMd
                            border.color: Theme.line
                            border.width: 1

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 10
                                spacing: 6

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8
                                    Text { text: "下行指令"; color: Theme.text; font.pixelSize: Theme.fontBody; font.bold: true }
                                    Text { text: "按节点生效策略生成，点击填入命令框后确认执行"; color: Theme.textMuted; font.pixelSize: Theme.fontSmall }
                                    Item { Layout.fillWidth: true }
                                    HwmButton { text: "刷新配置"; small: true; onClicked: root.refreshCommandNodePolicy() }
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6
                                    Text { text: "视频"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; Layout.preferredWidth: 28 }
                                    Rectangle {
                                        width: 7
                                        height: 7
                                        radius: 4
                                        color: !root.dlVideoLoaded ? Theme.textMuted
                                               : (root.dlVideoEnabled ? Theme.success : Theme.danger)
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: root.dlVideoLoaded
                                              ? (root.dlVideoEnabled ? "已启用" : "已停用") + " · " + root.dlVideoSummary
                                              : "未加载节点下行配置"
                                        color: Theme.textDim
                                        font.pixelSize: Theme.fontSmall
                                        elide: Text.ElideRight
                                    }
                                    HwmButton {
                                        text: "启动"
                                        small: true
                                        enabled: root.dlVideoLoaded && root.dlVideoEnabled
                                        onClicked: root.fillDownlinkCommand("video", "start")
                                    }
                                    HwmButton {
                                        text: "停止"
                                        small: true
                                        enabled: root.dlVideoLoaded
                                        onClicked: root.fillDownlinkCommand("video", "stop")
                                    }
                                    HwmButton {
                                        text: "状态"
                                        small: true
                                        enabled: root.dlVideoLoaded
                                        onClicked: root.fillDownlinkCommand("video", "status")
                                    }
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6
                                    Text { text: "数据"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; Layout.preferredWidth: 28 }
                                    Rectangle {
                                        width: 7
                                        height: 7
                                        radius: 4
                                        color: !root.dlDataLoaded ? Theme.textMuted
                                               : (root.dlDataEnabled ? Theme.success : Theme.danger)
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: root.dlDataLoaded
                                              ? (root.dlDataEnabled ? "已启用" : "已停用") + " · " + root.dlDataSummary
                                              : "未加载节点下行配置"
                                        color: Theme.textDim
                                        font.pixelSize: Theme.fontSmall
                                        elide: Text.ElideRight
                                    }
                                    HwmButton {
                                        text: "启动"
                                        small: true
                                        enabled: root.dlDataLoaded && root.dlDataEnabled
                                        onClicked: root.fillDownlinkCommand("data", "start")
                                    }
                                    HwmButton {
                                        text: "停止"
                                        small: true
                                        enabled: root.dlDataLoaded
                                        onClicked: root.fillDownlinkCommand("data", "stop")
                                    }
                                    HwmButton {
                                        text: "状态"
                                        small: true
                                        enabled: root.dlDataLoaded
                                        onClicked: root.fillDownlinkCommand("data", "status")
                                    }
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
                                            text: "最近命令"
                                            color: Theme.text
                                            font.pixelSize: Theme.fontBody
                                            font.bold: true
                                        }
                                    }
                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        visible: root.commands.length > 0
                                        model: root.commands
                                        delegate: Rectangle {
                                            width: ListView.view.width
                                            height: 50
                                            clip: true
                                            color: root.activeCommandId === modelData.id ? Theme.accentSoft
                                                   : (index % 2 === 0 ? Theme.surface : Theme.rowAlt)
                                            Column {
                                                anchors.left: parent.left
                                                anchors.leftMargin: 10
                                                anchors.right: parent.right
                                                anchors.rightMargin: 8
                                                anchors.verticalCenter: parent.verticalCenter
                                                spacing: 3
                                                Text {
                                                    // 多行命令折叠为单行后省略显示，避免溢出相邻项
                                                    text: String(modelData.content || "").replace(/\s+/g, " ").trim()
                                                    color: root.activeCommandId === modelData.id ? Theme.accent : Theme.text
                                                    font.pixelSize: Theme.fontSmall
                                                    font.bold: root.activeCommandId === modelData.id
                                                    elide: Text.ElideRight
                                                    wrapMode: Text.NoWrap
                                                    maximumLineCount: 1
                                                    width: parent.width
                                                }
                                                Row {
                                                    spacing: Theme.space2
                                                    HwmBadge {
                                                        text: statusText(modelData.status)
                                                        tone: root.configTone(modelData.status)
                                                    }
                                                    Text {
                                                        text: root.fmtTime(modelData.created_at)
                                                        color: Theme.textDim
                                                        font.pixelSize: Theme.fontMicro
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }
                                                }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                            MouseArea {
                                                anchors.fill: parent
                                                onClicked: root.loadCommand(modelData.id)
                                            }
                                        }
                                    }
                                    HwmEmptyState {
                                        visible: root.commands.length === 0
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        title: "暂无命令记录"
                                        hint: "在上方选择节点并输入命令"
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                Layout.minimumWidth: 0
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
                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            anchors.rightMargin: 10
                                            spacing: 10
                                            Text { text: "执行输出"; color: Theme.text; font.pixelSize: Theme.fontBody; font.bold: true }
                                            Text {
                                                text: root.activeCommandId === "" ? "未选择命令"
                                                      : (root.activeCommandId + " · " + statusText(root.cmdStatus) +
                                                         (root.cmdExitCode !== -999 ? " · exit " + root.cmdExitCode : ""))
                                                color: root.cmdStatus === "succeeded" ? Theme.success
                                                       : (root.cmdStatus === "failed" ? Theme.danger : Theme.textDim)
                                                font.pixelSize: Theme.fontSmall
                                                font.family: Theme.fontMono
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
                                            color: Theme.terminalText
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.fontBody
                                            wrapMode: TextEdit.NoWrap
                                            selectByMouse: true
                                            leftPadding: 12
                                            rightPadding: 12
                                            topPadding: 10
                                            bottomPadding: 10
                                            background: Rectangle { color: Theme.terminalBg }
                                        }
                                        Text {
                                            visible: root.cmdOutput.length === 0
                                            anchors.left: parent.left
                                            anchors.top: parent.top
                                            anchors.margins: 12
                                            text: root.activeCommandId === "" ? "在上方输入命令，或从左侧选择历史命令" : "等待输出…"
                                            color: Theme.terminalDim
                                            font.pixelSize: Theme.fontBody
                                            font.family: Theme.fontMono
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
                        anchors.margins: 16
                        spacing: 12

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Theme.pageHeaderHeight
                            spacing: Theme.space3
                            Text { text: "下行策略"; color: Theme.text; font.pixelSize: Theme.fontSection; font.bold: true }
                            Text { text: "三级合并 · schema v1 · base_version 乐观锁 · 心跳同步并回报哈希"; color: Theme.textDim; font.pixelSize: Theme.fontBody }
                            Item { Layout.fillWidth: true }
                            Text { text: root.policyScopeLabel() + " · " + (root.policyHasOverride || root.policyScope === "global" ? "v" + (root.policyVersion || 0) : "继承"); color: Theme.textDim; font.pixelSize: Theme.fontSmall }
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
                                                text: "节点同步状态"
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
                                                Text { width: 130; text: "节点"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                                Text { width: 44; text: "版本"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                                Text { text: "状态"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
                                            }
                                            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.line }
                                        }
                                        ListView {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            clip: true
                                            model: root.nodes
                                            delegate: Rectangle {
                                                width: ListView.view.width
                                                height: 30
                                                color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                                Row {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: 10
                                                    spacing: 0
                                                    Text { width: 130; text: modelData.name; color: Theme.text; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { width: 44; text: "v" + (modelData.policy_version || 0); color: Theme.textDim; font.pixelSize: Theme.fontSmall; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                    Text {
                                                        text: modelData.policy_synced ? "已同步"
                                                              : (modelData.status === "online" ? "待同步" : "离线")
                                                        color: modelData.policy_synced ? Theme.success
                                                               : (modelData.status === "online" ? Theme.warning : Theme.textMuted)
                                                        font.pixelSize: Theme.fontSmall
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }
                                                }
                                                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
                                            }
                                        }
                                    }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 164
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
                                                text: "版本记录"
                                                color: Theme.text
                                                font.pixelSize: Theme.fontBody
                                                font.bold: true
                                            }
                                        }
                                        ListView {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            clip: true
                                            model: root.policyVersions
                                            delegate: Rectangle {
                                                width: ListView.view.width
                                                height: 24
                                                color: index % 2 === 0 ? Theme.surface : Theme.rowAlt
                                                Row {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: 10
                                                    spacing: 8
                                                    Text { text: "v" + modelData.version; color: Theme.text; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; width: 30; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { text: modelData.created_by; color: Theme.textDim; font.pixelSize: Theme.fontMicro; width: 70; elide: Text.ElideRight; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { text: root.fmtTime(modelData.created_at); color: Theme.textDim; font.pixelSize: Theme.fontMicro; font.family: Theme.fontMono; width: 54; anchors.verticalCenter: parent.verticalCenter }
                                                    Text { text: (modelData.sha256 || "").substring(0, 8); color: Theme.textMuted; font.pixelSize: 9; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
                                                }
                                                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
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
                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            anchors.rightMargin: 8
                                            spacing: 6
                                            HwmCombo {
                                                id: policyScopeCombo
                                                Layout.preferredWidth: 76
                                                model: ["全局", "分组", "节点"]
                                                onActivated: function(index) {
                                                    root.changePolicyScope(["global", "group", "node"][index] || "global");
                                                }
                                            }
                                            HwmCombo {
                                                id: policyTargetCombo
                                                Layout.preferredWidth: 150
                                                model: root.policyTargetOptions
                                                textRole: "label"
                                                enabled: root.policyScope !== "global"
                                                onActivated: function(index) {
                                                    if (index >= 0 && index < root.policyTargetOptions.length)
                                                        root.changePolicyTarget(root.policyTargetOptions[index].id);
                                                }
                                            }
                                            Text {
                                                Layout.maximumWidth: 210
                                                text: root.policyStatus
                                                color: (root.policyStatus.indexOf("失败") >= 0 || root.policyStatus.indexOf("冲突") >= 0) ? Theme.danger : Theme.textDim
                                                font.pixelSize: Theme.fontSmall
                                                elide: Text.ElideRight
                                            }
                                            Item { Layout.fillWidth: true }
                                            HwmButton {
                                                visible: root.policyScope !== "global" && root.policyHasOverride
                                                text: root.policyRemoveConfirm ? "确认移除" : "移除覆盖"
                                                small: true
                                                danger: root.policyRemoveConfirm
                                                onClicked: root.removePolicyOverride()
                                            }
                                            HwmButton { text: "重新加载"; small: true; onClicked: root.reloadPolicies() }
                                            HwmButton { text: "保存策略"; small: true; primary: true; onClicked: root.savePolicy() }
                                        }
                                    }
                                    Rectangle {
                                        visible: root.policyScope !== "global"
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 26
                                        color: Theme.rowAlt
                                        Text {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            anchors.rightMargin: 10
                                            verticalAlignment: Text.AlignVCenter
                                            text: root.policyHasOverride
                                                  ? "正在编辑生效策略；保存时只把与上级的差异写入本层覆盖，删除字段不会清除继承值"
                                                  : "正在编辑生效策略；保存后将创建本层覆盖，未修改字段继续继承上级"
                                            color: Theme.textMuted
                                            font.pixelSize: Theme.fontSmall
                                            elide: Text.ElideRight
                                        }
                                    }
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 222
                                        color: Theme.rowAlt
                                        border.color: Theme.lineSoft
                                        border.width: 1

                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.margins: 10
                                            spacing: 12

                                            ColumnLayout {
                                                Layout.fillWidth: true
                                                Layout.fillHeight: true
                                                spacing: 6

                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 6
                                                    Text { text: "下行视频"; color: Theme.text; font.pixelSize: Theme.fontBody; font.bold: true }
                                                    Item { Layout.fillWidth: true }
                                                    Text { text: "启用"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmCombo {
                                                        id: dlvEnabled
                                                        Layout.preferredWidth: 70
                                                        model: ["启用", "禁用"]
                                                        onActivated: function(index) { root.applyDownlinkForm() }
                                                    }
                                                }
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 6
                                                    Text { text: "协议"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmCombo {
                                                        id: dlvProtocol
                                                        Layout.preferredWidth: 78
                                                        model: ["udp", "rtp", "tcp"]
                                                        onActivated: function(index) { root.applyDownlinkForm() }
                                                    }
                                                    Text { text: "地址"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmField {
                                                        id: dlvHost
                                                        Layout.fillWidth: true
                                                        onTextEdited: function(value) { root.applyDownlinkForm() }
                                                    }
                                                    Text { text: "端口"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmField {
                                                        id: dlvPort
                                                        Layout.preferredWidth: 56
                                                        validator: IntValidator { bottom: 1; top: 65535 }
                                                        onTextEdited: function(value) { root.applyDownlinkForm() }
                                                    }
                                                }
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 6
                                                    Text { text: "路径"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmField {
                                                        id: dlvPath
                                                        Layout.preferredWidth: 70
                                                        onTextEdited: function(value) { root.applyDownlinkForm() }
                                                    }
                                                    Text { text: "编码"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmCombo {
                                                        id: dlvCodec
                                                        Layout.preferredWidth: 86
                                                        model: ["h264", "h265", "mjpeg"]
                                                        onActivated: function(index) { root.applyDownlinkForm() }
                                                    }
                                                    Text { text: "码率"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmField {
                                                        id: dlvBitrate
                                                        Layout.preferredWidth: 54
                                                        validator: IntValidator { bottom: 100; top: 50000 }
                                                        onTextEdited: function(value) { root.applyDownlinkForm() }
                                                    }
                                                    Text { text: "帧率"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmField {
                                                        id: dlvFps
                                                        Layout.preferredWidth: 42
                                                        validator: IntValidator { bottom: 1; top: 120 }
                                                        onTextEdited: function(value) { root.applyDownlinkForm() }
                                                    }
                                                }
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 6
                                                    Text { text: "启动命令"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmField {
                                                        id: dlvStartCmd
                                                        Layout.fillWidth: true
                                                        placeholderText: "留空使用 hwm-downlink video start ..."
                                                        font.family: Theme.fontMono
                                                        onTextEdited: function(value) { root.applyDownlinkForm() }
                                                    }
                                                }
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 6
                                                    Text { text: "停止命令"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmField {
                                                        id: dlvStopCmd
                                                        Layout.fillWidth: true
                                                        placeholderText: "留空使用 hwm-downlink video stop"
                                                        font.family: Theme.fontMono
                                                        onTextEdited: function(value) { root.applyDownlinkForm() }
                                                    }
                                                }
                                                Item { Layout.fillHeight: true }
                                            }

                                            Rectangle { Layout.preferredWidth: 1; Layout.fillHeight: true; color: Theme.lineSoft }

                                            ColumnLayout {
                                                Layout.fillWidth: true
                                                Layout.fillHeight: true
                                                spacing: 6

                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 6
                                                    Text { text: "下行数据"; color: Theme.text; font.pixelSize: Theme.fontBody; font.bold: true }
                                                    Item { Layout.fillWidth: true }
                                                    Text { text: "启用"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmCombo {
                                                        id: dldEnabled
                                                        Layout.preferredWidth: 70
                                                        model: ["启用", "禁用"]
                                                        onActivated: function(index) { root.applyDownlinkForm() }
                                                    }
                                                }
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 6
                                                    Text { text: "协议"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmCombo {
                                                        id: dldProtocol
                                                        Layout.preferredWidth: 78
                                                        model: ["tcp", "udp", "ws"]
                                                        onActivated: function(index) { root.applyDownlinkForm() }
                                                    }
                                                    Text { text: "地址"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmField {
                                                        id: dldHost
                                                        Layout.fillWidth: true
                                                        onTextEdited: function(value) { root.applyDownlinkForm() }
                                                    }
                                                    Text { text: "端口"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmField {
                                                        id: dldPort
                                                        Layout.preferredWidth: 56
                                                        validator: IntValidator { bottom: 1; top: 65535 }
                                                        onTextEdited: function(value) { root.applyDownlinkForm() }
                                                    }
                                                }
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 6
                                                    Text { text: "路径"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmField {
                                                        id: dldPath
                                                        Layout.fillWidth: true
                                                        onTextEdited: function(value) { root.applyDownlinkForm() }
                                                    }
                                                    Text { text: "间隔(ms)"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmField {
                                                        id: dldInterval
                                                        Layout.preferredWidth: 64
                                                        validator: IntValidator { bottom: 100; top: 60000 }
                                                        onTextEdited: function(value) { root.applyDownlinkForm() }
                                                    }
                                                }
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 6
                                                    Text { text: "启动命令"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmField {
                                                        id: dldStartCmd
                                                        Layout.fillWidth: true
                                                        placeholderText: "留空使用 hwm-downlink data start ..."
                                                        font.family: Theme.fontMono
                                                        onTextEdited: function(value) { root.applyDownlinkForm() }
                                                    }
                                                }
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 6
                                                    Text { text: "停止命令"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                                                    HwmField {
                                                        id: dldStopCmd
                                                        Layout.fillWidth: true
                                                        placeholderText: "留空使用 hwm-downlink data stop"
                                                        font.family: Theme.fontMono
                                                        onTextEdited: function(value) { root.applyDownlinkForm() }
                                                    }
                                                }
                                                Item { Layout.fillHeight: true }
                                            }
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
                                        color: Theme.text
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.fontBody
                                        wrapMode: TextEdit.NoWrap
                                        selectByMouse: true
                                        leftPadding: 12
                                        rightPadding: 12
                                        topPadding: 10
                                        bottomPadding: 10
                                        onActiveFocusChanged: if (!activeFocus) root.syncFormFromPolicyText()
                                        onTextChanged: {
                                            if (root.policyText !== text) {
                                                root.policyText = text;
                                                root.policyDirty = true;
                                                root.policyStatus = "有未保存修改";
                                            }
                                        }
                                        background: Rectangle { color: Theme.rowAlt }
                                    }
                                    Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.lineSoft }
                                    Text {
                                        Layout.fillWidth: true
                                        Layout.leftMargin: 10
                                        Layout.rightMargin: 10
                                        Layout.topMargin: 6
                                        Layout.bottomMargin: 6
                                        text: "硬约束：upgrade.signature_required 固定 true；configpush.allow_symlink_target 不可配置；downlink.enabled=false 时仍允许 PolicySync / 取消 / 紧急恢复。"
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontSmall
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
                        anchors.margins: 16
                        spacing: 12

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Theme.pageHeaderHeight
                            spacing: Theme.space3
                            Text { text: "审计日志"; color: Theme.text; font.pixelSize: Theme.fontSection; font.bold: true }
                            Text { text: "哈希链校验 · 单写者串行 · 1 分钟签名锚点"; color: Theme.textDim; font.pixelSize: Theme.fontBody }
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
                                            Text { text: (modelData.record_hash || "").substring(0, 12); color: Theme.textMuted; font.pixelSize: 9; font.family: Theme.fontMono; anchors.verticalCenter: parent.verticalCenter }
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
                            Text { text: "阈值来自下行策略 alert.*；恢复后保留历史"; color: Theme.textDim; font.pixelSize: Theme.fontBody }
                            Item { Layout.fillWidth: true }
                            Text { text: "活跃 " + (root.ovAlertsFiring || 0); color: Theme.danger; font.pixelSize: Theme.fontSmall }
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
                                        Text { width: Math.max(120, parent.width - 396); text: "内容"; color: Theme.textDim; font.pixelSize: Theme.fontSmall; anchors.verticalCenter: parent.verticalCenter }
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
                                            Text { text: modelData.title; color: Theme.text; font.pixelSize: Theme.fontSmall; elide: Text.ElideRight; width: Math.max(120, parent.width - 396); anchors.verticalCenter: parent.verticalCenter }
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
                Item { Layout.fillWidth: true }
                Rectangle {
                    visible: root.showToast
                    Layout.alignment: Qt.AlignVCenter
                    width: toastLabel.implicitWidth + 20
                    height: 20
                    radius: 10
                    color: Theme.accentSoft
                    Text {
                        id: toastLabel
                        anchors.centerIn: parent
                        text: root.toastText
                        color: Theme.accent
                        font.pixelSize: Theme.fontSmall
                        font.bold: true
                    }
                }
                Text {
                    visible: !root.showToast
                    text: "策略 v" + (root.policyVersion || 0) + " · 自动刷新 1.5s"
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSmall
                }
            }
        }
    }

    Popup {
        id: svcEditPopup
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: 380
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
                    text: root.svcEditIsNew ? "添加受管服务" : "编辑受管服务"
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

                Text { text: "服务名"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                HwmField {
                    id: svcNameField
                    Layout.fillWidth: true
                    placeholderText: "Windows 服务名 / systemd unit 名"
                }
                Item { Layout.preferredHeight: 4 }
                Text { text: "显示名（可选）"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                HwmField {
                    id: svcLabelField
                    Layout.fillWidth: true
                    placeholderText: "留空则显示服务名"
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
                    visible: root.svcEditHasProfile
                    text: "编辑配置文件"
                    small: true
                    onClicked: {
                        var name = svcNameField.text;
                        svcEditPopup.close();
                        root.openServiceConfig(name);
                    }
                }
                HwmButton {
                    visible: !root.svcEditIsNew
                    text: "移除"
                    small: true
                    danger: true
                    onClicked: {
                        var name = svcNameField.text;
                        svcEditPopup.close();
                        root.removeManagedService(name);
                    }
                }
                Item { Layout.fillWidth: true }
                HwmButton {
                    text: "取消"
                    small: true
                    onClicked: svcEditPopup.close()
                }
                HwmButton {
                    text: "保存"
                    small: true
                    primary: true
                    onClicked: root.saveManagedService()
                }
            }
        }
    }

    Popup {
        id: svcPickPopup
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: 400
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
                Layout.preferredHeight: 44
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    text: "选择要重启的服务（共 " + root.cfgServiceOptions.length + " 项）"
                    color: Theme.text
                    font.pixelSize: Theme.fontBody
                    font.bold: true
                }
                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
            }
            HwmField {
                Layout.fillWidth: true
                Layout.leftMargin: 14
                Layout.rightMargin: 14
                Layout.topMargin: 10
                placeholderText: "输入关键字搜索服务名"
                onTextChanged: {
                    root.svcPickQuery = text;
                    root.refreshServicePick();
                }
            }
            ListView {
                Layout.fillWidth: true
                Layout.preferredHeight: 260
                Layout.topMargin: 8
                clip: true
                visible: root.svcPickOptions.length > 0
                model: root.svcPickOptions
                delegate: ItemDelegate {
                    width: ListView.view ? ListView.view.width : 372
                    height: 30
                    hoverEnabled: true
                    contentItem: Text {
                        leftPadding: 12
                        rightPadding: 12
                        text: modelData.label || modelData.name || ""
                        color: Theme.text
                        font.pixelSize: Theme.fontSmall
                        elide: Text.ElideRight
                        verticalAlignment: Text.AlignVCenter
                    }
                    background: Rectangle {
                        radius: 4
                        color: parent.hovered ? Theme.accentSoft : "transparent"
                    }
                    onClicked: {
                        cfgRestartService.text = modelData.name || "";
                        svcPickPopup.close();
                    }
                }
            }
            HwmEmptyState {
                visible: root.svcPickOptions.length === 0
                Layout.fillWidth: true
                Layout.preferredHeight: 120
                title: "无匹配服务"
                hint: "清空关键字查看全部服务，或直接手输服务名"
            }
            Item { Layout.preferredHeight: 8 }
        }
    }

    Popup {
        id: recentPathPopup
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
                Layout.preferredHeight: 44
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    text: "最近使用的路径"
                    color: Theme.text
                    font.pixelSize: Theme.fontBody
                    font.bold: true
                }
                Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.lineSoft }
            }
            ListView {
                Layout.fillWidth: true
                Layout.preferredHeight: 240
                Layout.topMargin: 6
                clip: true
                visible: root.cfgRecentPaths.length > 0
                model: root.cfgRecentPaths
                delegate: ItemDelegate {
                    width: ListView.view ? ListView.view.width : 400
                    height: 32
                    hoverEnabled: true
                    contentItem: Text {
                        leftPadding: 14
                        rightPadding: 14
                        text: modelData
                        color: Theme.text
                        font.pixelSize: Theme.fontSmall
                        font.family: Theme.fontMono
                        elide: Text.ElideMiddle
                        verticalAlignment: Text.AlignVCenter
                    }
                    background: Rectangle {
                        radius: 4
                        color: parent.hovered ? Theme.accentSoft : "transparent"
                    }
                    onClicked: {
                        cfgPath.text = modelData;
                        recentPathPopup.close();
                    }
                }
            }
            HwmEmptyState {
                visible: root.cfgRecentPaths.length === 0
                Layout.fillWidth: true
                Layout.preferredHeight: 120
                title: "暂无历史路径"
                hint: "从配置模板选择，或读取/保存配置后会自动记录"
            }
            Item { Layout.preferredHeight: 8 }
        }
    }

    Popup {
        id: cfgConfirmPopup
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: 600
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape
        padding: 0
        onClosed: root.cfgConfirmOpen = false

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
                    text: root.cfgConfirmTitle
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
                spacing: 8
                Text {
                    Layout.fillWidth: true
                    text: "路径：" + root.cfgConfirmPath +
                          (root.cfgConfirmSummary !== "" ? " · 差异：" + root.cfgConfirmSummary : "")
                    color: Theme.textDim
                    font.pixelSize: Theme.fontSmall
                    font.family: Theme.fontMono
                    wrapMode: Text.Wrap
                }
                Text {
                    Layout.fillWidth: true
                    text: root.cfgConfirmNote
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSmall
                    wrapMode: Text.Wrap
                }
                Repeater {
                    model: root.cfgConfirmWarnings
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: confirmWarnText.implicitHeight + 12
                        color: Theme.warningSoft
                        radius: Theme.radiusSm
                        Text {
                            id: confirmWarnText
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.leftMargin: 8
                            anchors.rightMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            text: "提示：" + modelData
                            color: Theme.warning
                            font.pixelSize: Theme.fontSmall
                            wrapMode: Text.Wrap
                        }
                    }
                }
                RowLayout {
                    visible: root.cfgConfirmMode === "rollback"
                    Layout.fillWidth: true
                    spacing: 8
                    Text { text: "回滚后重启服务"; color: Theme.textDim; font.pixelSize: Theme.fontSmall }
                    HwmField {
                        id: cfgConfirmServiceField
                        Layout.fillWidth: true
                        text: root.cfgConfirmService
                        onTextChanged: root.cfgConfirmService = text
                        placeholderText: "留空不重启，例如 vision"
                        font.family: Theme.fontMono
                        font.pixelSize: Theme.fontSmall
                    }
                }
                Rectangle {
                    visible: root.cfgConfirmDiffLines.length > 0
                    Layout.fillWidth: true
                    Layout.preferredHeight: Math.min(240, cfgConfirmDiffList.contentHeight + 4)
                    color: Theme.rowAlt
                    radius: Theme.radiusSm
                    border.color: Theme.lineSoft
                    border.width: 1
                    ListView {
                        id: cfgConfirmDiffList
                        anchors.fill: parent
                        anchors.margins: 2
                        clip: true
                        model: root.cfgConfirmDiffLines
                        delegate: Rectangle {
                            width: ListView.view.width
                            height: Math.max(Theme.diffRowHeight, confirmDiffText.implicitHeight + 4)
                            color: modelData.type === "add" ? Theme.successSoft
                                 : (modelData.type === "del" ? Theme.dangerSoft : "transparent")
                            Text {
                                id: confirmDiffText
                                x: 8
                                y: 2
                                width: Math.max(40, parent.width - 16)
                                text: (modelData.type === "add" ? "+ " : (modelData.type === "del" ? "- " : "  ")) + modelData.text
                                color: modelData.type === "add" ? Theme.success
                                     : (modelData.type === "del" ? Theme.danger : Theme.textDim)
                                font.pixelSize: Theme.fontSmall
                                font.family: Theme.fontMono
                                wrapMode: Text.Wrap
                            }
                        }
                    }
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
                Text {
                    Layout.fillWidth: true
                    text: root.cfgConfirmMode === "record" ? "确认后才会切换目标并读取"
                        : (root.canWriteConfig() ? "请确认变更内容与影响范围" : "只读角色无法执行")
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSmall
                }
                HwmButton {
                    text: "取消"
                    small: true
                    onClicked: root.cfgConfirmOpen = false
                }
                HwmButton {
                    text: root.cfgConfirmMode === "rollback" ? "确认回滚"
                        : (root.cfgConfirmMode === "record" ? "确认读取" : "确认下发")
                    large: true
                    primary: root.cfgConfirmMode === "record" ||
                             (root.cfgConfirmMode === "apply" && root.cfgConfirmService === "" &&
                              root.cfgConfirmWarnings.length === 0 && !root.cfgProfileAdminOnly)
                    caution: root.cfgConfirmMode === "apply" && !root.cfgProfileAdminOnly &&
                             (root.cfgConfirmService !== "" || root.cfgConfirmWarnings.length > 0)
                    solidDanger: root.cfgConfirmMode === "rollback" ||
                                 (root.cfgConfirmMode === "apply" && root.cfgProfileAdminOnly)
                    enabled: root.cfgConfirmMode === "record" ? true : root.canWriteConfig()
                    onClicked: {
                        if (root.cfgConfirmMode === "rollback")
                            root.doRollback();
                        else if (root.cfgConfirmMode === "record")
                            root.doLoadConfigRecord();
                        else
                            root.doApplyConfig();
                    }
                }
            }
        }
    }

    Connections {
        target: root
        function onCfgConfirmOpenChanged() {
            if (root.cfgConfirmOpen) {
                if (root.cfgConfirmMode === "rollback" && cfgConfirmServiceField)
                    cfgConfirmServiceField.text = root.cfgConfirmService;
                cfgConfirmPopup.open();
            } else {
                cfgConfirmPopup.close();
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
                    text: "登录 HWM 管理端"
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
}
