'use strict';

// ===================== 常量与状态 =====================
const TOKEN_KEY = 'hwm_token';
const THEME_KEY = 'hwm_theme';
const NODE_KEY = 'hwm_node';

const NAV = [
    { key: 'overview', label: '运行总览', perm: 'node.read' },
    { key: 'nodes', label: 'Windows 主机与电源', perm: 'node.read' },
    { key: 'programs', label: '挂载程序', perm: 'program.read' },
    { key: 'configs', label: '配置文件', perm: 'config.read' },
    { key: 'alerts', label: '告警中心', perm: 'node.read' },
    { key: 'audit', label: '审计日志', perm: 'audit.read' },
    { key: 'enroll', label: '节点纳管', perm: 'enroll.write' },
];

const PAGE_TITLES = {
    overview: '运行总览',
    nodes: 'Windows 主机与电源',
    programs: '挂载程序',
    configs: '配置文件',
    alerts: '告警中心',
    audit: '审计日志',
    enroll: '节点纳管',
};

const NODE_SCOPED_PAGES = ['nodes', 'programs', 'configs'];

const state = {
    token: localStorage.getItem(TOKEN_KEY) || '',
    user: null,
    role: '',
    permissions: [],
    loginMode: false,
    page: 'overview',
    theme: localStorage.getItem(THEME_KEY) || 'light',
    online: true,
    lastUpdate: 0,

    nodes: [],
    selectedNodeId: localStorage.getItem(NODE_KEY) || '',
    nodeDetail: null,
    programs: [],
    programCfg: { auto_reconcile: true, interval_sec: 10 },
    configs: [],
    config: {
        path: '', loadedPath: '', content: '', baseSha: '', restartService: '',
        busy: false, dirty: false, message: '', ok: true, taskId: 0, versions: [],
    },
    powerEvents: [],
    alerts: [],
    alertFilter: 'all',
    audit: [],
    auditQuery: '',
    auditVerify: null,
    tokens: [],
    newToken: null,
    overview: null,
    deploying: null,
    pendingSelectConfig: '',
    qcfg: null,

    modalOk: null,
    modalReturnFocus: null,
    locks: new Set(),
    lastHtml: '',
    chartHover: false,
    chartRaf: 0,
    hoverPlot: null,
    hoverX: 0,
    apiFailStreak: 0,
    loading: false,
    reloadAfter: false,
    pollTimer: 0,
};

// ===================== 基础工具 =====================
function $(sel, root) { return (root || document).querySelector(sel); }
function $$(sel, root) { return Array.from((root || document).querySelectorAll(sel)); }
function enc(v) { return encodeURIComponent(String(v == null ? '' : v)); }
function sleep(ms) { return new Promise(resolve => setTimeout(resolve, ms)); }
function esc(v) {
    if (v === null || v === undefined) return '';
    return String(v)
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&#39;');
}
function num(v) {
    if (v === null || v === undefined || v === '') return null;
    const n = Number(v);
    return Number.isFinite(n) ? n : null;
}
function truthy(v) { return v === true || v === 1 || v === '1'; }

function toast(msg, isErr) {
    const root = document.getElementById('toast-root');
    if (!root) return;
    const el = document.createElement('div');
    el.className = 'toast' + (isErr ? ' err' : '');
    el.textContent = String(msg || '');
    root.appendChild(el);
    setTimeout(() => { if (el.parentNode) el.parentNode.removeChild(el); }, 3600);
}

const pad2 = n => String(n).padStart(2, '0');
function fmtTime(ts) {
    const n = num(ts);
    if (!n) return '-';
    const d = new Date(n * 1000);
    return pad2(d.getHours()) + ':' + pad2(d.getMinutes()) + ':' + pad2(d.getSeconds());
}
function fmtDateTime(ts) {
    const n = num(ts);
    if (!n) return '-';
    const d = new Date(n * 1000);
    return d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) + ' ' +
        pad2(d.getHours()) + ':' + pad2(d.getMinutes()) + ':' + pad2(d.getSeconds());
}
function fmtAgo(ts) {
    const n = num(ts);
    if (!n) return '-';
    const diff = Math.max(0, Math.floor(Date.now() / 1000 - n));
    if (diff < 60) return diff + ' 秒前';
    if (diff < 3600) return Math.floor(diff / 60) + ' 分钟前';
    if (diff < 86400) return Math.floor(diff / 3600) + ' 小时前';
    return fmtDateTime(ts);
}
function fmtPct(v, digits) {
    const n = num(v);
    return n === null ? '-' : n.toFixed(digits === undefined ? 0 : digits) + '%';
}
function fmtMB(v) {
    const n = num(v);
    if (n === null) return '-';
    if (n >= 1024) return (n / 1024).toFixed(1) + ' GB';
    return n.toFixed(n >= 100 ? 0 : 1) + ' MB';
}
function fmtRate(v) {
    const n = num(v);
    if (n === null) return '-';
    const a = Math.abs(n);
    if (a >= 1024 * 1024) return (n / 1024 / 1024).toFixed(1) + ' MB/s';
    if (a >= 1024) return (n / 1024).toFixed(1) + ' KB/s';
    return n.toFixed(0) + ' B/s';
}
function fmtInt(v) {
    const n = num(v);
    return n === null ? '-' : String(Math.round(n));
}
function meterCell(v) {
    const n = num(v);
    if (n === null) return '-';
    const clamped = Math.max(0, Math.min(100, n));
    const cls = clamped >= 90 ? 'danger' : (clamped >= 75 ? 'warn' : '');
    return `<span class="cell-meter"><span class="mono">${esc(n.toFixed(0))}%</span><span class="meter" aria-hidden="true"><span class="meter-fill ${cls}" style="width:${clamped}%"></span></span></span>`;
}

function roleText(role) {
    if (role === 'admin') return '管理员';
    if (role === 'operator') return '操作员';
    if (role === 'viewer') return '观察员';
    return role || '';
}
function nodeState(s) {
    const map = {
        online: ['在线', 'ok'],
        offline: ['离线', 'muted'],
        pending: ['待审批', 'warn'],
        disabled: ['已禁用', 'danger'],
        rejected: ['已拒绝', 'danger'],
    };
    return map[s] || [s || '-', 'muted'];
}
function nodeForSelected() {
    if (!state.selectedNodeId) return null;
    return state.nodeDetail && state.nodeDetail.id === state.selectedNodeId
        ? state.nodeDetail
        : (state.nodes.find(n => n.id === state.selectedNodeId) || null);
}
function typeLabel(t) { return t === 'workstation' ? '工作站' : (t === 'host' ? '主机' : (t || '-')); }
function actionText(a) {
    if (a === 'shutdown') return '关机';
    if (a === 'reboot') return '重启';
    if (a === 'wol') return '远程开机（WoL）';
    return a || '';
}
function powerStatusText(s) {
    if (s === 'succeeded') return ['已执行', 'ok'];
    if (s === 'dispatched') return ['已下发', 'accent'];
    if (s === 'pending') return ['等待执行', 'warn'];
    if (s === 'failed') return ['失败', 'danger'];
    return [s || '-', 'muted'];
}
function severityLabel(s) {
    const map = { critical: ['严重', 'danger'], high: ['高', 'danger'], warning: ['警告', 'warn'], medium: ['中', 'warn'], low: ['低', 'muted'] };
    return map[String(s || '').toLowerCase()] || [s || '-', 'muted'];
}
function configStatus(c) {
    if (!c) return ['-', 'muted'];
    if (c.drift) return ['配置漂移', 'warn'];
    const map = {
        applied: ['已应用', 'ok'],
        pending: ['待下发', 'accent'],
        failed: ['失败', 'danger'],
        missing: ['文件缺失', 'danger'],
        observed: ['仅读取', 'muted'],
        rolled_back: ['已回滚', 'warn'],
    };
    return map[c.status] || [c.status || '-', 'muted'];
}

// ===================== API 与鉴权 =====================
async function api(method, path, body, opts) {
    opts = opts || {};
    const headers = {};
    if (state.token) headers['Authorization'] = 'Bearer ' + state.token;
    let payload;
    if (body instanceof FormData) {
        payload = body;
    } else if (body !== undefined && body !== null) {
        headers['Content-Type'] = 'application/json';
        payload = JSON.stringify(body);
    }
    let resp;
    try {
        resp = await fetch(path, { method: method, headers: headers, body: payload });
    } catch (e) {
        if (!opts.silent) toast('网络不可达：' + e.message, true);
        return { code: 0, data: { message: '网络不可达' } };
    }
    const text = await resp.text();
    let data = {};
    if (text) {
        try { data = JSON.parse(text); } catch (e) { data = { message: text.slice(0, 200) }; }
    }
    if (resp.status === 401 && !opts.noAuthRedirect) {
        handleUnauthorized();
        return { code: 401, data: data };
    }
    if (!resp.ok && !opts.silent && !opts.noAuthRedirect) {
        toast((data && data.message) || ('请求失败（HTTP ' + resp.status + '）'), true);
    }
    return { code: resp.status, data: data };
}

function applyMe(data) {
    state.user = (data && data.user) || {};
    state.role = state.user.role || '';
    state.permissions = Array.isArray(data && data.permissions) ? data.permissions : [];
}
function can(perm) {
    return state.permissions.indexOf(perm) >= 0;
}

function handleUnauthorized() {
    state.token = '';
    localStorage.removeItem(TOKEN_KEY);
    state.user = null;
    state.permissions = [];
    state.loginMode = true;
    stopPolling();
    closeModal();
    renderLogin('会话已过期，请重新登录');
}

async function boot() {
    applyTheme();
    if (!location.hash) history.replaceState(null, '', '#/overview');
    state.page = pageFromHash();
    const r = await api('GET', '/api/v1/auth/me', null, { silent: true, noAuthRedirect: true });
    if (r.code === 200) {
        applyMe(r.data);
        state.loginMode = !!state.token;
        enterApp();
    } else if (r.code === 401) {
        state.loginMode = true;
        renderLogin();
    } else {
        renderLogin((r.data && r.data.message) || '无法连接管理服务');
    }
}

function renderLogin(err) {
    closeModal();
    state.lastHtml = '';
    const app = document.getElementById('app');
    app.innerHTML = `
    <div class="login-wrap">
        <form class="login-card" data-form="login">
            <h1 class="login-brand"><span class="logo">H</span>HWM 主机管理端</h1>
            <div class="login-sub">服务端已启用账号与权限控制，请登录</div>
            <label class="lbl" for="login-user">用户名</label>
            <input class="field" id="login-user" autocomplete="username" required>
            <label class="lbl" for="login-pass">口令</label>
            <input class="field" id="login-pass" type="password" autocomplete="current-password" required>
            <div class="login-err" id="login-err" role="alert">${esc(err || '')}</div>
            <button class="btn primary block" type="submit">登录</button>
        </form>
    </div>`;
    const u = document.getElementById('login-user');
    if (u) u.focus();
}

async function handleLogin(e) {
    if (e) e.preventDefault();
    const userEl = document.getElementById('login-user');
    const passEl = document.getElementById('login-pass');
    const errEl = document.getElementById('login-err');
    const username = userEl ? userEl.value.trim() : '';
    const password = passEl ? passEl.value : '';
    if (errEl) errEl.textContent = '';
    const r = await api('POST', '/api/v1/auth/login', { username: username, password: password }, { silent: true, noAuthRedirect: true });
    if (r.code === 200 && r.data && r.data.token) {
        state.token = r.data.token;
        localStorage.setItem(TOKEN_KEY, state.token);
        state.loginMode = true;
        applyMe(r.data);
        enterApp();
    } else if (errEl) {
        errEl.textContent = (r.data && r.data.message) || '登录失败';
    }
}

async function logout() {
    await api('POST', '/api/v1/auth/logout', {}, { silent: true, noAuthRedirect: true });
    state.token = '';
    localStorage.removeItem(TOKEN_KEY);
    state.user = null;
    state.permissions = [];
    state.loginMode = false;
    stopPolling();
    closeModal();
    renderLogin();
}

function enterApp() {
    if (!NAV.some(n => n.key === state.page && can(n.perm))) state.page = 'overview';
    renderShell();
    loadPage(state.page);
    startPolling();
}

// ===================== 主题与外壳 =====================
function applyTheme() {
    document.documentElement.dataset.theme = state.theme === 'dark' ? 'dark' : 'light';
    const btn = document.getElementById('theme-btn');
    if (btn) {
        btn.textContent = state.theme === 'dark' ? '浅色' : '深色';
        btn.setAttribute('aria-label', state.theme === 'dark' ? '切换主题，当前深色，点击改为浅色' : '切换主题，当前浅色，点击改为深色');
        btn.setAttribute('aria-pressed', state.theme === 'dark' ? 'true' : 'false');
    }
}
function toggleTheme() {
    state.theme = state.theme === 'dark' ? 'light' : 'dark';
    localStorage.setItem(THEME_KEY, state.theme);
    applyTheme();
}

function skeletonHTML() {
    const kpis = Array.from({ length: 6 }).map(() => '<div class="kpi"><span class="sk sk-label"></span><span class="sk sk-value"></span></div>').join('');
    const rows = Array.from({ length: 5 }).map(() => '<div class="sk sk-row"></div>').join('');
    return `<div class="page-head"><div><span class="sk sk-title"></span><span class="sk sk-sub"></span></div></div>
        <div class="kpi-bar sk-kpi">${kpis}</div>
        <div class="card"><div class="card-body"><div class="sk-table">${rows}</div></div></div>`;
}

function setNavOpen(open) {
    const nav = document.getElementById('nav');
    const btn = document.getElementById('nav-toggle');
    if (!nav) return;
    nav.classList.toggle('open', !!open);
    if (btn) btn.setAttribute('aria-expanded', open ? 'true' : 'false');
}

function renderShell() {
    state.lastHtml = '';
    document.getElementById('app').innerHTML = `
    <div class="shell">
        <header class="topbar">
            <button class="btn top-btn nav-toggle" type="button" data-action="toggle-nav" id="nav-toggle" aria-label="切换导航" aria-expanded="false">菜单</button>
            <div class="brand"><span class="logo">H</span><span>HWM Windows 主机管理端</span></div>
            <span class="top-divider"></span>
            <span class="top-title" id="top-title"></span>
            <span class="top-spacer"></span>
            <label class="top-node" id="top-node"><span>主机</span><select id="node-select" class="top-select"></select></label>
            <span class="top-status" id="conn-status" role="status" aria-live="polite">服务连接中</span>
            <button class="btn top-btn" type="button" data-action="refresh" title="重新加载当前页面">刷新</button>
            <button class="btn top-btn" type="button" data-action="toggle-theme" id="theme-btn" title="切换深浅主题">深色</button>
            <span class="top-user" id="top-user"></span>
            <button class="btn top-btn" type="button" data-action="logout" id="logout-btn" hidden>退出</button>
        </header>
        <div class="shell-body">
            <nav class="nav" id="nav" aria-label="主导航"></nav>
            <main class="main"><div class="main-progress" id="main-progress" aria-hidden="true"></div><div id="view" class="view" aria-busy="false"></div></main>
        </div>
    </div>`;
    const view = document.getElementById('view');
    if (view) view.innerHTML = skeletonHTML();
    applyTheme();
    renderNav();
    updateTopbar();
}

function renderNav() {
    const nav = document.getElementById('nav');
    if (!nav) return;
    const items = NAV.filter(n => can(n.perm)).map(n => {
        const active = state.page === n.key;
        return `<a class="nav-item ${active ? 'active' : ''}" href="#/${n.key}" data-nav="${n.key}"${active ? ' aria-current="page"' : ''}>${esc(n.label)}</a>`;
    }).join('');
    nav.innerHTML = '<div class="nav-section">工作区</div>' + items + '<div class="nav-foot">HWM Web 0.3.0</div>';
}

function updateTopbar() {
    const titleEl = document.getElementById('top-title');
    if (!titleEl) return;
    titleEl.textContent = PAGE_TITLES[state.page] || '';
    const userEl = document.getElementById('top-user');
    if (userEl) {
        const name = state.user && state.user.username ? state.user.username : '';
        userEl.textContent = name ? (name + (state.role ? '（' + roleText(state.role) + '）' : '')) : '';
    }
    const logoutBtn = document.getElementById('logout-btn');
    if (logoutBtn) logoutBtn.hidden = !state.loginMode;
    const statusEl = document.getElementById('conn-status');
    if (statusEl) {
        statusEl.textContent = state.online ? '服务正常' : '服务不可达';
        statusEl.className = 'top-status' + (state.online ? '' : ' bad');
        statusEl.title = state.lastUpdate ? ('最近更新 ' + fmtTime(state.lastUpdate / 1000)) : '';
    }
    const topNode = document.getElementById('top-node');
    const showNode = NODE_SCOPED_PAGES.indexOf(state.page) >= 0;
    if (topNode) topNode.style.display = showNode ? '' : 'none';
    const sel = document.getElementById('node-select');
    if (sel && document.activeElement !== sel) {
        if (state.nodes.length === 0) {
            sel.innerHTML = '<option value="">暂无主机</option>';
        } else {
            sel.innerHTML = state.nodes.map(n => {
                const st = nodeState(n.status)[0];
                return `<option value="${esc(n.id)}">${esc(n.name)}（${esc(st)}）</option>`;
            }).join('');
            sel.value = state.selectedNodeId;
            if (!sel.value && state.nodes.length > 0) sel.value = state.nodes[0].id;
        }
    }
}

function pageFromHash() {
    const raw = (location.hash || '').replace(/^#\/?/, '').split('?')[0];
    return NAV.some(n => n.key === raw) ? raw : 'overview';
}

function onHashChange() {
    if (!state.user) return;
    const page = pageFromHash();
    if (page === state.page) return;
    if (!NAV.some(n => n.key === page && can(n.perm))) {
        history.replaceState(null, '', '#/overview');
        return;
    }
    state.page = page;
    setNavOpen(false);
    renderNav();
    updateTopbar();
    renderView();
    loadPage(page);
}

// ===================== 数据加载 =====================
function ensureNodeSelection() {
    const exists = state.selectedNodeId && state.nodes.some(n => n.id === state.selectedNodeId);
    if (exists) return;
    if (state.nodes.length === 0) {
        state.selectedNodeId = '';
        localStorage.removeItem(NODE_KEY);
        return;
    }
    const online = state.nodes.find(n => n.status === 'online');
    const pick = online || state.nodes[0];
    state.selectedNodeId = pick.id;
    localStorage.setItem(NODE_KEY, pick.id);
    state.nodeDetail = null;
    resetConfigState();
}

async function refreshNodes() {
    const r = await api('GET', '/api/v1/nodes', null, { silent: true });
    if (r.code === 200) {
        state.online = true;
        state.apiFailStreak = 0;
        state.nodes = (r.data && r.data.nodes) || [];
        ensureNodeSelection();
    } else if (r.code !== 401) {
        state.online = false;
        if (r.code === 0 || r.code === 429 || r.code >= 500) {
            state.apiFailStreak = Math.min((state.apiFailStreak || 0) + 1, 4);
        }
    }
}

function nodeLiveSig(n) {
    if (!n) return '';
    return JSON.stringify({
        id: n.id, name: n.name, type: n.type, group_name: n.group_name, labels: n.labels,
        status: n.status, os: n.os, agent_version: n.agent_version, ip: n.ip, mac: n.mac,
        wol_enabled: n.wol_enabled, policy_effective_version: n.policy_effective_version,
        policy_synced: n.policy_synced, allowed_roots: n.allowed_roots,
        programs: (n.programs || []).length, configs: (n.configs || []).length,
    });
}

async function refreshPrograms() {
    const id = state.selectedNodeId;
    if (!id) {
        state.programs = [];
        state.programCfg = { auto_reconcile: true, interval_sec: 10 };
        state.nodeDetail = null;
        return;
    }
    const [pr, nd] = await Promise.all([
        api('GET', '/api/v1/nodes/' + enc(id) + '/programs', null, { silent: true }),
        api('GET', '/api/v1/nodes/' + enc(id), null, { silent: true }),
    ]);
    if (state.selectedNodeId !== id) return;
    if (pr.code === 200) {
        state.programs = (pr.data && pr.data.manage) || [];
        state.programCfg = {
            auto_reconcile: pr.data.auto_reconcile !== false,
            interval_sec: pr.data.interval_sec || 10,
        };
    }
    if (nd.code === 200 && nd.data && nd.data.node) {
        state.nodeDetail = nd.data.node;
    }
}

async function refreshConfigsList() {
    const id = state.selectedNodeId;
    if (!id) { state.configs = []; return; }
    const r = await api('GET', '/api/v1/configs?node_id=' + enc(id), null, { silent: true });
    if (state.selectedNodeId !== id) return;
    if (r.code === 200) state.configs = (r.data && r.data.configs) || [];
}

async function refreshTokens() {
    const r = await api('GET', '/api/v1/enrollment-tokens', null, { silent: true });
    if (r.code === 200) state.tokens = (r.data && r.data.tokens) || [];
}

function setLoadingBar(on) {
    const bar = document.getElementById('main-progress');
    if (bar) bar.classList.toggle('active', !!on);
    const view = document.getElementById('view');
    if (view) view.setAttribute('aria-busy', on ? 'true' : 'false');
}

async function loadPage(page, background) {
    if (state.loading) {
        if (!background) {
            state.reloadAfter = true;
            setLoadingBar(true);
        }
        return;
    }
    state.loading = true;
    if (!background) setLoadingBar(true);
    try {
        await refreshNodes();
        if (!state.user) return;
        let nodesPatched = false;
        if (page === 'overview') {
            const [ov, al] = await Promise.all([
                api('GET', '/api/v1/overview', null, { silent: true }),
                api('GET', '/api/v1/alerts', null, { silent: true }),
            ]);
            if (ov.code === 200) state.overview = ov.data || null;
            if (al.code === 200) state.alerts = (al.data && al.data.alerts) || [];
        } else if (page === 'nodes') {
            const id = state.selectedNodeId;
            const prevDetail = state.nodeDetail;
            const prevEventsKey = JSON.stringify(state.powerEvents);
            const pePromise = api('GET', '/api/v1/power-events?limit=30', null, { silent: true });
            const ndPromise = id
                ? api('GET', '/api/v1/nodes/' + enc(id), null, { silent: true })
                : Promise.resolve({ code: 0, data: {} });
            const [pe, nd] = await Promise.all([pePromise, ndPromise]);
            if (pe.code === 200) state.powerEvents = (pe.data && pe.data.events) || [];
            let newDetail = null;
            if (state.selectedNodeId === id) {
                if (nd.code === 200 && nd.data && nd.data.node) {
                    newDetail = nd.data.node;
                    state.nodeDetail = newDetail;
                } else if (id === '') {
                    state.nodeDetail = null;
                }
            }
            const aeNow = document.activeElement;
            const chartFocused = !!(aeNow && aeNow.closest && aeNow.closest('.chart-plot'));
            if (background && newDetail && prevDetail && prevDetail.id === newDetail.id &&
                nodeLiveSig(prevDetail) === nodeLiveSig(newDetail) &&
                prevEventsKey === JSON.stringify(state.powerEvents) &&
                !isEditing() && !state.chartHover && !chartFocused) {
                const ms = newDetail.metrics || [];
                if (updatePerfGridInPlace(ms)) {
                    const last = ms.length ? ms[ms.length - 1] : null;
                    const sumEl = document.getElementById('perf-summary');
                    if (sumEl) sumEl.textContent = '最近 ' + ms.length + ' 个采样点 · 悬停或聚焦图表查看采样值';
                    const lastEl = document.getElementById('perf-last-sample');
                    if (lastEl) lastEl.textContent = '最近采样：' + (last ? fmtAgo(last.ts) : '-');
                    const seenEl = document.getElementById('node-last-seen');
                    if (seenEl) seenEl.textContent = '最近心跳：' + fmtAgo(newDetail.last_seen);
                    nodesPatched = true;
                }
            }
        } else if (page === 'programs') {
            await refreshPrograms();
        } else if (page === 'configs') {
            await refreshPrograms();
            await refreshConfigsList();
            if (state.pendingSelectConfig) {
                const pth = state.pendingSelectConfig;
                state.pendingSelectConfig = '';
                await applySelectConfigPath(pth);
            }
        } else if (page === 'alerts') {
            const al = await api('GET', '/api/v1/alerts', null, { silent: true });
            if (al.code === 200) state.alerts = (al.data && al.data.alerts) || [];
        } else if (page === 'audit') {
            const au = await api('GET', '/api/v1/audit-logs?limit=100', null, { silent: true });
            if (au.code === 200) state.audit = (au.data && au.data.logs) || [];
        } else if (page === 'enroll') {
            await refreshTokens();
        }
        state.lastUpdate = Date.now();
        updateTopbar();
        if (page === state.page && (!background || (!isEditing() && !state.chartHover))) {
            if (!nodesPatched) renderView();
        }
    } finally {
        state.loading = false;
        if (!background) setLoadingBar(false);
        if (state.reloadAfter) {
            state.reloadAfter = false;
            if (state.user) loadPage(state.page, false);
        }
    }
}

function schedulePoll() {
    stopPolling();
    const delay = Math.min(30000, 3000 * Math.pow(2, Math.min(state.apiFailStreak || 0, 3)));
    const id = setTimeout(async () => {
        if (state.pollTimer !== id) return;
        state.pollTimer = 0;
        if (state.user && !document.hidden) await loadPage(state.page, true);
        if (state.user) schedulePoll();
    }, delay);
    state.pollTimer = id;
}
function startPolling() {
    state.apiFailStreak = 0;
    schedulePoll();
}
function stopPolling() {
    if (state.pollTimer) {
        clearTimeout(state.pollTimer);
        state.pollTimer = 0;
    }
}

function isEditing() {
    if (document.querySelector('.modal-backdrop')) return true;
    const ae = document.activeElement;
    const view = document.getElementById('view');
    if (!ae || !view || !view.contains(ae)) return false;
    if (ae.closest && ae.closest('.chart-plot')) return true;
    return ae.tagName === 'INPUT' || ae.tagName === 'TEXTAREA' || ae.tagName === 'SELECT';
}

function refreshCurrent() {
    loadPage(state.page, false);
}

function onNodeSelect(id) {
    if (!id || id === state.selectedNodeId) return;
    if (state.config.dirty) {
        const sel = document.getElementById('node-select');
        if (sel) sel.value = state.selectedNodeId;
        confirmModal('切换主机', '配置编辑器中有尚未下发的修改，切换主机将丢弃这些修改。', '放弃并切换', () => {
            state.config.dirty = false;
            applyNodeSelect(id);
        });
        return;
    }
    applyNodeSelect(id);
}

function applyNodeSelect(id) {
    state.selectedNodeId = id;
    localStorage.setItem(NODE_KEY, id);
    state.nodeDetail = null;
    state.programs = [];
    state.configs = [];
    state.deploying = null;
    resetConfigState();
    const sel = document.getElementById('node-select');
    if (sel) sel.value = id;
    updateTopbar();
    loadPage(state.page, false);
}

function openNode(id) {
    state.selectedNodeId = id;
    localStorage.setItem(NODE_KEY, id);
    state.nodeDetail = null;
    resetConfigState();
    state.page = 'nodes';
    if (location.hash !== '#/nodes') history.replaceState(null, '', '#/nodes');
    renderNav();
    updateTopbar();
    loadPage('nodes', false);
}

// ===================== 页面渲染 =====================
function captureScroll(view) {
    const main = view.closest('.main');
    const items = [];
    view.querySelectorAll('.table-wrap, .cfg-list-scroll, #cfg-editor').forEach((el, i) => {
        if (el.scrollTop || el.scrollLeft) items.push([i, el.scrollTop, el.scrollLeft]);
    });
    return { main: main ? main.scrollTop : 0, items: items };
}

function restoreScroll(view, saved) {
    const main = view.closest('.main');
    if (main && saved.main) main.scrollTop = saved.main;
    const els = view.querySelectorAll('.table-wrap, .cfg-list-scroll, #cfg-editor');
    for (const item of saved.items) {
        const el = els[item[0]];
        if (el) { el.scrollTop = item[1]; el.scrollLeft = item[2]; }
    }
}

function captureFocus(view) {
    const ae = document.activeElement;
    if (!ae || !view.contains(ae)) return null;
    const d = ae.dataset || {};
    return {
        id: ae.id || '',
        action: d.action || '',
        key: JSON.stringify([d.name || '', d.id || '', d.act || '', d.path || '', d.version || '', d.format || '', d.filter || '']),
    };
}

function restoreFocus(view, f) {
    if (!f) return;
    let el = f.id ? document.getElementById(f.id) : null;
    if (!el && f.action) {
        el = Array.from(view.querySelectorAll('[data-action]')).find(x => {
            const d = x.dataset || {};
            return d.action === f.action && JSON.stringify([d.name || '', d.id || '', d.act || '', d.path || '', d.version || '', d.format || '', d.filter || '']) === f.key;
        }) || null;
    }
    if (el && view.contains(el) && typeof el.focus === 'function') {
        el.focus({ preventScroll: true });
    }
}

function renderView() {
    const view = document.getElementById('view');
    if (!view) return;
    let html = '';
    if (state.page === 'overview') html = viewOverview();
    else if (state.page === 'nodes') html = viewNodes();
    else if (state.page === 'programs') html = viewPrograms();
    else if (state.page === 'configs') html = viewConfigs();
    else if (state.page === 'alerts') html = viewAlerts();
    else if (state.page === 'audit') html = viewAudit();
    else if (state.page === 'enroll') html = viewEnroll();
    if (html !== state.lastHtml) {
        const savedScroll = captureScroll(view);
        const savedFocus = captureFocus(view);
        view.innerHTML = html;
        state.lastHtml = html;
        restoreScroll(view, savedScroll);
        restoreFocus(view, savedFocus);
        if (state.page === 'audit') applyAuditFilter();
    }
    updateTopbar();
}

function pageHead(title, sub, actions) {
    return `<div class="page-head">
        <h1 class="page-title">${esc(title)}</h1>
        ${sub ? `<span class="page-sub">${esc(sub)}</span>` : ''}
        <span class="page-actions">${actions || ''}</span>
    </div>`;
}

function emptyState(text) {
    return `<div class="card"><div class="empty">${esc(text)}</div></div>`;
}

function niceMax(v) {
    if (!(v > 0)) return 1;
    const exp = Math.pow(10, Math.floor(Math.log10(v)));
    const n = v / exp;
    const m = n <= 1 ? 1 : (n <= 2 ? 2 : (n <= 5 ? 5 : 10));
    return m * exp;
}

function chartPoints(ms) {
    return (ms || []).map(m => ({ ts: num(m.ts), raw: m }))
        .filter(p => p.ts !== null && p.ts > 0)
        .sort((a, b) => a.ts - b.ts);
}

// 纯 SVG 折线图：defs 每项 {cls, get(m)}；返回空串表示采样点不足
function buildChartHTML(ms, cfg) {
    const pts = chartPoints(ms);
    if (pts.length < 2) return '';
    const t0 = pts[0].ts, t1 = pts[pts.length - 1].ts;
    const span = (t1 - t0) || 1;
    const series = cfg.defs.map(d => ({ cls: d.cls, vals: pts.map(p => d.get(p.raw)) }));
    let maxV = 0;
    series.forEach(s => s.vals.forEach(v => { if (v !== null && v > maxV) maxV = v; }));
    const yMax = cfg.yMax != null ? cfg.yMax : niceMax(maxV * 1.15 || 1);
    const W = 1000, H = 200;
    const xs = p => ((p.ts - t0) / span) * W;
    const ys = v => H - Math.max(0, Math.min(1, v / yMax)) * H;
    const lines = series.map(s => {
        const coords = [];
        pts.forEach((p, i) => {
            const v = s.vals[i];
            if (v !== null) coords.push(xs(p).toFixed(1) + ',' + ys(v).toFixed(1));
        });
        return coords.length > 1 ? `<polyline class="chart-line ${s.cls}" points="${coords.join(' ')}"></polyline>` : '';
    }).join('');
    const ticks = cfg.ticks || 5;
    let grid = '', labels = '';
    for (let i = 0; i < ticks; i++) {
        const frac = i / (ticks - 1);
        const y = (frac * H).toFixed(1);
        grid += `<line x1="0" y1="${y}" x2="${W}" y2="${y}"></line>`;
        const val = yMax * (1 - frac);
        labels += `<span>${esc(cfg.yFmt ? cfg.yFmt(val) : Math.round(val))}</span>`;
    }
    return `<div class="chart-wrap chart-${cfg.kind}" data-chart="${cfg.kind}">
        <div class="chart-y">${labels}</div>
        <div class="chart-plot" tabindex="0" role="group" aria-label="${esc(cfg.ariaLabel || (cfg.kind + ' 趋势图'))}">
            <svg class="chart-svg" viewBox="0 0 ${W} ${H}" preserveAspectRatio="none" aria-hidden="true">
                <g class="chart-grid">${grid}</g>
                <g class="chart-lines">${lines}</g>
                <line class="chart-cursor" x1="0" y1="0" x2="0" y2="${H}" visibility="hidden"></line>
            </svg>
            <div class="chart-tip" role="status" aria-live="polite" hidden></div>
        </div>
        <div class="chart-x"><span>${esc(fmtTime(t0))}</span><span>${esc(fmtTime(t1))}</span></div>
    </div>`;
}

const CHART_META = {
    cpu: { key: 'cpu_pct', label: 'CPU 使用率', swatch: 'cpu', fmt: v => fmtPct(v, 0) },
    mem: { key: 'mem_pct', label: '内存使用率', swatch: 'mem', fmt: v => fmtPct(v, 0) },
    disk: { key: 'disk_pct', label: '磁盘使用率', swatch: 'disk', fmt: v => fmtPct(v, 0) },
    rx: { key: 'net_rx_bps', label: '网络下行', swatch: 'net-down', fmt: v => fmtRate(v) },
    tx: { key: 'net_tx_bps', label: '网络上行', swatch: 'net-up', fmt: v => fmtRate(v) },
};

function perfDefsFor(ms) {
    const last = ms.length ? ms[ms.length - 1] : null;
    return [
        { kind: 'cpu', cls: 'cpu', swatch: 'cpu', title: 'CPU 使用率', value: last ? fmtPct(last.cpu_pct, 0) : '-', get: m => num(m.cpu_pct), yMax: 100, ticks: 5, yFmt: v => Math.round(v) + '%' },
        { kind: 'mem', cls: 'mem', swatch: 'mem', title: '内存使用率', value: last ? fmtPct(last.mem_pct, 0) : '-', get: m => num(m.mem_pct), yMax: 100, ticks: 5, yFmt: v => Math.round(v) + '%' },
        { kind: 'disk', cls: 'disk', swatch: 'disk', title: '磁盘使用率', value: last ? fmtPct(last.disk_pct, 0) : '-', get: m => num(m.disk_pct), yMax: 100, ticks: 5, yFmt: v => Math.round(v) + '%' },
        { kind: 'rx', cls: 'net-down', swatch: 'net-down', title: '网络下行', value: last ? fmtRate(last.net_rx_bps) : '-', get: m => { const v = num(m.net_rx_bps); return v === null ? null : Math.max(0, v); }, ticks: 3, yFmt: v => fmtRate(v), wide: true },
        { kind: 'tx', cls: 'net-up', swatch: 'net-up', title: '网络上行', value: last ? fmtRate(last.net_tx_bps) : '-', get: m => { const v = num(m.net_tx_bps); return v === null ? null : Math.max(0, v); }, ticks: 3, yFmt: v => fmtRate(v), wide: true },
    ];
}

function perfAriaLabel(c, count) {
    return `${c.title}趋势，最近 ${count} 个采样点，当前 ${c.value}；可用左右方向键逐点查看`;
}

function buildPerfCardsHTML(ms) {
    const defs = perfDefsFor(ms);
    return defs.map(c => {
        const chart = buildChartHTML(ms, {
            kind: c.kind,
            defs: [{ cls: c.cls, get: c.get }],
            yMax: c.yMax,
            ticks: c.ticks,
            yFmt: c.yFmt,
            ariaLabel: perfAriaLabel(c, ms.length),
        });
        return `<div class="perf-card ${c.wide ? 'wide' : ''}">
            <div class="perf-head">
                <span class="perf-title"><i class="swatch ${c.swatch}"></i>${esc(c.title)}</span>
                <span class="perf-value mono">${esc(c.value)}</span>
            </div>
            ${chart || '<div class="chart-empty">采样点不足，等待主机上报…</div>'}
        </div>`;
    }).join('');
}

// 局部更新资源面板，避免后台轮询重建整页 DOM 与 5 个 SVG
function updatePerfGridInPlace(ms) {
    const grid = document.querySelector('.perf-grid');
    if (!grid) return false;
    const defs = perfDefsFor(ms);
    if (grid.children.length !== defs.length) return false;
    const pts = chartPoints(ms);
    if (pts.length < 2) return false;
    const W = 1000, H = 200;
    for (let i = 0; i < defs.length; i++) {
        const c = defs[i];
        const card = grid.children[i];
        const valEl = card.querySelector('.perf-value');
        if (valEl) valEl.textContent = c.value;
        const wrap = card.querySelector('.chart-wrap');
        if (!wrap) return false;
        const vals = pts.map(p => c.get(p.raw));
        let maxV = 0;
        vals.forEach(v => { if (v !== null && v > maxV) maxV = v; });
        const yMax = c.yMax != null ? c.yMax : niceMax(maxV * 1.15 || 1);
        const t0 = pts[0].ts, t1 = pts[pts.length - 1].ts;
        const span = (t1 - t0) || 1;
        const coords = [];
        pts.forEach((p, j) => {
            const v = vals[j];
            if (v !== null) {
                const xs = ((p.ts - t0) / span) * W;
                const ys = H - Math.max(0, Math.min(1, v / yMax)) * H;
                coords.push(xs.toFixed(1) + ',' + ys.toFixed(1));
            }
        });
        const line = wrap.querySelector('polyline.chart-line');
        if (!line) return false;
        line.setAttribute('points', coords.join(' '));
        const yEl = wrap.querySelector('.chart-y');
        if (yEl) {
            const ticks = c.ticks || 5;
            let labels = '';
            for (let k = 0; k < ticks; k++) {
                const frac = k / (ticks - 1);
                const val = yMax * (1 - frac);
                labels += `<span>${esc(c.yFmt ? c.yFmt(val) : Math.round(val))}</span>`;
            }
            yEl.innerHTML = labels;
        }
        const xSpans = wrap.querySelectorAll('.chart-x span');
        if (xSpans.length >= 2) {
            xSpans[0].textContent = fmtTime(t0);
            xSpans[1].textContent = fmtTime(t1);
        }
        const plot = wrap.querySelector('.chart-plot');
        if (plot) plot.setAttribute('aria-label', perfAriaLabel(c, pts.length));
    }
    return true;
}

function hideChartHover() {
    if (state.chartRaf) {
        cancelAnimationFrame(state.chartRaf);
        state.chartRaf = 0;
    }
    state.hoverPlot = null;
    if (!state.chartHover) return;
    state.chartHover = false;
    document.querySelectorAll('.chart-plot .chart-cursor').forEach(el => el.setAttribute('visibility', 'hidden'));
    document.querySelectorAll('.chart-tip').forEach(el => { el.hidden = true; });
}

function renderChartSample(plot, idx) {
    const pts = chartPoints(state.nodeDetail && state.nodeDetail.metrics);
    if (pts.length < 2) return;
    idx = Math.max(0, Math.min(pts.length - 1, idx));
    plot.dataset.index = String(idx);
    const t0 = pts[0].ts, t1 = pts[pts.length - 1].ts;
    const span = (t1 - t0) || 1;
    const m = pts[idx].raw;
    const px = ((pts[idx].ts - t0) / span) * 1000;
    const cursor = plot.querySelector('.chart-cursor');
    if (cursor) {
        cursor.setAttribute('x1', px.toFixed(1));
        cursor.setAttribute('x2', px.toFixed(1));
        cursor.setAttribute('visibility', 'visible');
    }
    const tip = plot.querySelector('.chart-tip');
    if (!tip) return;
    const wrap = plot.closest('.chart-wrap');
    const kind = wrap ? wrap.dataset.chart : 'cpu';
    const meta = CHART_META[kind] || CHART_META.cpu;
    const val = meta.fmt(num(m[meta.key]));
    tip.innerHTML = `<div class="chart-tip-time mono">${esc(fmtTime(m.ts))}</div>
        <div class="chart-tip-row"><i class="swatch ${meta.swatch}"></i>${esc(meta.label)} <b class="mono">${esc(val)}</b></div>`;
    tip.hidden = false;
    state.chartHover = true;
    const rect = plot.getBoundingClientRect();
    if (rect.width > 0) {
        const leftPx = (px / 1000) * rect.width;
        const tipW = 150;
        let left = leftPx + 12;
        if (left + tipW > rect.width - 4) left = leftPx - tipW - 12;
        tip.style.left = Math.max(4, left) + 'px';
        tip.style.top = '6px';
    }
}

function onChartHover(e) {
    const plot = e.target && e.target.closest ? e.target.closest('.chart-plot') : null;
    if (!plot) {
        const ae = document.activeElement;
        if (!(ae && ae.closest && ae.closest('.chart-plot'))) hideChartHover();
        return;
    }
    state.hoverPlot = plot;
    state.hoverX = e.clientX;
    if (state.chartRaf) return;
    state.chartRaf = requestAnimationFrame(() => {
        state.chartRaf = 0;
        const p = state.hoverPlot;
        if (!p || !p.isConnected) return;
        const pts = chartPoints(state.nodeDetail && state.nodeDetail.metrics);
        if (pts.length < 2) return;
        const rect = p.getBoundingClientRect();
        if (rect.width <= 0) return;
        const t0 = pts[0].ts, t1 = pts[pts.length - 1].ts;
        const frac = Math.max(0, Math.min(1, (state.hoverX - rect.left) / rect.width));
        const target = t0 + frac * ((t1 - t0) || 1);
        let idx = 0, best = Infinity;
        pts.forEach((pnt, i) => {
            const d = Math.abs(pnt.ts - target);
            if (d < best) { best = d; idx = i; }
        });
        renderChartSample(p, idx);
    });
}

function onChartKeydown(e) {
    const plot = e.target && e.target.closest ? e.target.closest('.chart-plot') : null;
    if (!plot) return;
    if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight' && e.key !== 'Home' && e.key !== 'End') return;
    const pts = chartPoints(state.nodeDetail && state.nodeDetail.metrics);
    if (pts.length < 2) return;
    e.preventDefault();
    let idx = parseInt(plot.dataset.index || '', 10);
    if (isNaN(idx)) idx = pts.length - 1;
    if (e.key === 'ArrowLeft') idx -= 1;
    else if (e.key === 'ArrowRight') idx += 1;
    else if (e.key === 'Home') idx = 0;
    else if (e.key === 'End') idx = pts.length - 1;
    renderChartSample(plot, idx);
}

function onChartFocusIn(e) {
    const plot = e.target && e.target.closest ? e.target.closest('.chart-plot') : null;
    if (!plot) return;
    const pts = chartPoints(state.nodeDetail && state.nodeDetail.metrics);
    if (pts.length < 2) return;
    const idx = parseInt(plot.dataset.index || '', 10);
    renderChartSample(plot, isNaN(idx) ? pts.length - 1 : idx);
}

function onChartFocusOut(e) {
    const plot = e.target && e.target.closest ? e.target.closest('.chart-plot') : null;
    if (!plot) return;
    if (e.relatedTarget && plot.contains(e.relatedTarget)) return;
    hideChartHover();
}

function viewOverview() {
    const ov = state.overview || {};
    const firing = state.alerts.filter(a => a.status === 'firing');
    const stats = [
        ['节点总数', fmtInt(ov.nodes_total), ''],
        ['在线', fmtInt(ov.nodes_online), 'ok'],
        ['离线', fmtInt(ov.nodes_offline), ''],
        ['待审批', fmtInt(ov.nodes_pending), (num(ov.nodes_pending) || 0) > 0 ? 'warn' : ''],
        ['活动告警', fmtInt(ov.alerts_firing), (num(ov.alerts_firing) || 0) > 0 ? 'danger' : ''],
        ['策略版本', ov.policy_version ? ('v' + esc(ov.policy_version)) : '-', ''],
    ].map(s => `<div class="kpi"><div class="kpi-label">${esc(s[0])}</div><div class="kpi-value ${s[2]}">${s[1]}</div></div>`).join('');

    const nodeRows = state.nodes.map(n => {
        const st = nodeState(n.status);
        return `<tr class="clickable" data-action="open-node" data-id="${esc(n.id)}">
            <td>
                <button type="button" class="link-btn" data-action="open-node" data-id="${esc(n.id)}">${esc(n.name)}</button>
                <div class="sub">${esc(n.group_name || '')}${n.ip ? ' · ' + esc(n.ip) : ''}</div>
            </td>
            <td><span class="badge ${st[1]}">${esc(st[0])}</span></td>
            <td>${meterCell(n.cpu_pct)}</td>
            <td>${meterCell(n.mem_pct)}</td>
            <td>${meterCell(n.disk_pct)}</td>
            <td class="mono">${n.metric_ts ? esc(fmtRate(n.net_rx_bps)) + ' / ' + esc(fmtRate(n.net_tx_bps)) : '-'}</td>
            <td class="mono">${esc(fmtAgo(n.last_seen))}</td>
        </tr>`;
    }).join('');

    const alertItems = firing.map(a => {
        const sev = severityLabel(a.severity);
        return `<a class="side-item side-link" href="#/alerts">
            <span class="badge ${sev[1]}">${esc(sev[0])}</span>
            <div class="side-main">
                <div class="side-title">${esc(a.title || '-')}</div>
                <div class="sub">${esc(a.node_name || '-')} · ${esc(fmtDateTime(a.created_at))}</div>
            </div>
        </a>`;
    }).join('');

    const auditRows = ((ov.recent_audit) || []).map(a => `<tr>
        <td class="mono">${esc(fmtTime(a.ts))}</td>
        <td>${esc(a.actor || '-')}</td>
        <td class="mono">${esc(a.action || '-')}</td>
        <td>${esc(a.target || '-')}</td>
        <td>${esc(a.result || '-')}</td>
    </tr>`).join('');

    return `${pageHead('运行总览', 'Windows 主机在线状态、资源与活动告警', '')}
    <div class="kpi-bar">${stats}</div>
    <div class="overview-grid">
        <div class="stack">
            <div class="card">
                <div class="card-head"><h2 class="card-title">Windows 主机</h2><span class="muted">${state.nodes.length} 台 · 点击主机名查看详情与电源控制</span><span class="spacer"></span><a class="head-link" href="#/nodes">主机与电源</a></div>
                <div class="card-body tight">
                    <div class="table-wrap" tabindex="0" role="region" aria-label="数据表格区域">
                        <table class="table">
                            <thead><tr><th scope="col">主机</th><th scope="col">状态</th><th scope="col">CPU</th><th scope="col">内存</th><th scope="col">磁盘</th><th scope="col">网络下行 / 上行</th><th scope="col">最近心跳</th></tr></thead>
                            <tbody>${nodeRows || '<tr><td colspan="7"><div class="empty">暂无主机，请先到「节点纳管」生成注册令牌并安装 Agent</div></td></tr>'}</tbody>
                        </table>
                    </div>
                </div>
            </div>
            <div class="card">
                <div class="card-head"><h2 class="card-title">最近审计</h2><span class="spacer"></span>${can('audit.read') ? '<a class="head-link" href="#/audit">审计日志</a>' : ''}</div>
                <div class="card-body tight">
                    <div class="table-wrap" tabindex="0" role="region" aria-label="数据表格区域">
                        <table class="table">
                            <thead><tr><th scope="col">时间</th><th scope="col">操作者</th><th scope="col">动作</th><th scope="col">目标</th><th scope="col">结果</th></tr></thead>
                            <tbody>${auditRows || '<tr><td colspan="5"><div class="empty">暂无审计记录，关键操作会自动记录在这里</div></td></tr>'}</tbody>
                        </table>
                    </div>
                </div>
            </div>
        </div>
        <div class="stack">
            <div class="card">
                <div class="card-head"><h2 class="card-title">活动告警</h2><span class="muted">${firing.length} 条</span><span class="spacer"></span><a class="head-link" href="#/alerts">告警中心</a></div>
                ${alertItems ? `<div class="side-list">${alertItems}</div>` : '<div class="empty compact">当前没有触发中的告警</div>'}
            </div>
        </div>
    </div>`;
}

function viewNodes() {
    if (!state.selectedNodeId) {
        return `${pageHead('Windows 主机与电源', '主机资源监控、电源控制与远程开机', '')}
        ${emptyState('暂无主机。请先到「节点纳管」生成注册令牌，并在目标主机安装运行 hwm-agent。')}`;
    }
    const node = state.nodeDetail;
    if (!node) return `${pageHead('Windows 主机与电源', '主机资源监控、电源控制与远程开机', '')}${emptyState('正在加载主机详情…')}`;

    const st = nodeState(node.status);
    const roots = Array.isArray(node.allowed_roots) ? node.allowed_roots : [];
    const ms = node.metrics || [];
    const last = ms.length ? ms[ms.length - 1] : null;
    const progCount = Array.isArray(node.programs) ? node.programs.length : 0;
    const cfgCount = Array.isArray(node.configs) ? node.configs.length : 0;

    let nodeOps = '';
    if (can('node.write')) {
        nodeOps += `<button class="btn small" data-action="edit-node">编辑信息</button>`;
        if (node.status === 'pending') {
            nodeOps += `<button class="btn small primary" data-action="node-action" data-id="${esc(node.id)}" data-act="approve">审批通过</button>`;
            nodeOps += `<button class="btn small danger" data-action="node-action" data-id="${esc(node.id)}" data-act="reject">拒绝</button>`;
        }
        if (node.status === 'online') {
            nodeOps += `<button class="btn small" data-action="node-action" data-id="${esc(node.id)}" data-act="disable">禁用主机</button>`;
        } else if (node.status === 'offline' || node.status === 'disabled') {
            nodeOps += `<button class="btn small" data-action="node-action" data-id="${esc(node.id)}" data-act="enable">启用主机</button>`;
        }
        nodeOps += `<button class="btn small danger" data-action="node-action" data-id="${esc(node.id)}" data-act="delete">删除主机</button>`;
    }

    const powerOps = can('power.control')
        ? `<button class="btn small" data-action="power-action" data-act="shutdown" ${node.status === 'online' ? '' : 'disabled'}>关机</button>
           <button class="btn small" data-action="power-action" data-act="reboot" ${node.status === 'online' ? '' : 'disabled'}>重启</button>
           <button class="btn small primary" data-action="power-action" data-act="wol">远程开机（WoL）</button>`
        : '<span class="muted">电源控制需要管理员权限</span>';

    const metricsHtml = `<div class="perf-grid">${buildPerfCardsHTML(ms)}</div>`;

    const powerForm = `
    <form class="inline-form" data-form="power-config">
        <label>MAC 地址（AA:BB:CC:DD:EE:FF）
            <input class="field mono" id="pwr-mac" value="${esc(node.mac || '')}" placeholder="AA:BB:CC:DD:EE:FF" ${can('power.control') ? '' : 'disabled'}>
        </label>
        <label class="check"><input type="checkbox" id="pwr-wol" ${truthy(node.wol_enabled) ? 'checked' : ''} ${can('power.control') ? '' : 'disabled'}> 启用远程唤醒（WoL）</label>
        <button class="btn primary small" type="submit" ${can('power.control') ? '' : 'disabled'}>保存电源配置</button>
    </form>`;

    const eventRows = state.powerEvents.map(ev => {
        const ps = powerStatusText(ev.status);
        return `<tr>
            <td class="mono">${esc(fmtDateTime(ev.created_at))}</td>
            <td>${esc(ev.node_name || '-')}</td>
            <td>${esc(actionText(ev.action))}</td>
            <td>${esc(ev.actor || '-')}</td>
            <td><span class="badge ${ps[1]}">${esc(ps[0])}</span></td>
            <td class="dim">${esc(ev.detail || '')}</td>
        </tr>`;
    }).join('');

    return `${pageHead('Windows 主机与电源', '主机资源监控、电源控制与远程开机', nodeOps)}
    <div class="card">
        <div class="card-head">
            <h2 class="card-title">${esc(node.name)}</h2>
            <span class="badge ${st[1]}">${esc(st[0])}</span>
            <span class="muted">${esc(node.group_name || '未分组')}${node.labels ? ' · ' + esc(node.labels) : ''}</span>
            <span class="spacer"></span>
            ${can('program.read') ? `<a class="head-link" href="#/programs">挂载程序 ${progCount}</a>` : ''}
            ${can('config.read') ? `<a class="head-link" href="#/configs">配置文件 ${cfgCount}</a>` : ''}
            <span class="muted" id="node-last-seen">最近心跳：${esc(fmtAgo(node.last_seen))}</span>
        </div>
        <div class="card-body">
            <div class="kv-grid">
                <div class="kv"><span class="k">主机 IP</span><span class="v mono">${esc(node.ip || '-')}</span></div>
                <div class="kv"><span class="k">操作系统</span><span class="v">${esc(node.os || '-')}</span></div>
                <div class="kv"><span class="k">Agent 版本</span><span class="v mono">${esc(node.agent_version || '-')}</span></div>
                <div class="kv"><span class="k">纳管类型</span><span class="v">${esc(typeLabel(node.type))}</span></div>
                <div class="kv"><span class="k">策略版本</span><span class="v mono">v${esc(node.policy_effective_version || node.policy_version || 0)}${node.policy_synced ? ' · 已同步' : ' · 待同步'}</span></div>
                <div class="kv wide"><span class="k">允许根目录</span><span class="v mono" title="${esc(roots.join('；'))}">${esc(roots.length ? roots.join('；') : '未上报')}</span></div>
            </div>
        </div>
    </div>
    <div class="card">
        <div class="card-head"><h2 class="card-title">资源监控</h2><span class="muted" id="perf-summary">最近 ${ms.length} 个采样点 · 悬停或聚焦图表查看采样值</span><span class="spacer"></span><span class="muted" id="perf-last-sample">最近采样：${last ? esc(fmtAgo(last.ts)) : '-'}</span></div>
        <div class="card-body">${metricsHtml}</div>
    </div>
    <div class="card">
        <div class="card-head"><h2 class="card-title">电源控制</h2><span class="muted">关机 / 重启由在线 Agent 执行；WoL 以主机重新上线为准</span><span class="spacer"></span>${powerOps}</div>
        <div class="card-body">${powerForm}</div>
    </div>
    <div class="card">
        <div class="card-head"><h2 class="card-title">电源操作记录</h2></div>
        <div class="card-body tight">
            <div class="table-wrap" tabindex="0" role="region" aria-label="数据表格区域">
                <table class="table">
                    <thead><tr><th scope="col">时间</th><th scope="col">主机</th><th scope="col">操作</th><th scope="col">操作者</th><th scope="col">状态</th><th scope="col">详情</th></tr></thead>
                    <tbody>${eventRows || '<tr><td colspan="6"><div class="empty">暂无电源操作记录</div></td></tr>'}</tbody>
                </table>
            </div>
        </div>
    </div>`;
}

// ---------- 挂载程序页 ----------
function serializeProgram(p) {
    return {
        name: p.name,
        label: p.label || p.name,
        exe: p.exe,
        args: p.args || '',
        work_dir: p.work_dir || '',
        config_path: p.config_path || '',
        desired: p.desired === 'stopped' ? 'stopped' : 'running',
        restart_policy: ['always', 'on-failure', 'never'].indexOf(p.restart_policy) >= 0 ? p.restart_policy : 'always',
    };
}

function progState(p) {
    if (!p || p.status === 'unknown' || !p.status) return ['未知', 'muted'];
    if (p.status === 'running') return ['运行中', 'ok'];
    if (p.status === 'stopped') return ['已停止', 'muted'];
    if (p.status === 'failed') return ['异常', 'danger'];
    if (p.status === 'installing') return ['安装中', 'warn'];
    return [p.status, 'muted'];
}

function viewPrograms() {
    if (!state.selectedNodeId) {
        return `${pageHead('挂载程序', 'Agent 直接托管挂载的 Windows .exe 子进程', '')}
        ${emptyState('暂无主机。请先到「节点纳管」生成注册令牌并安装 Agent。')}`;
    }
    const node = nodeForSelected();
    const nodeName = node ? node.name : state.selectedNodeId;
    const roots = node && Array.isArray(node.allowed_roots) ? node.allowed_roots : [];
    const canWrite = can('program.write');
    const counts = { running: 0, stopped: 0, failed: 0, other: 0 };
    state.programs.forEach(p => {
        const s = p.status || 'unknown';
        if (s === 'running') counts.running++;
        else if (s === 'stopped') counts.stopped++;
        else if (s === 'failed') counts.failed++;
        else counts.other++;
    });
    const distTotal = state.programs.length || 1;
    const distWrap = state.programs.length > 0
        ? `<div class="dist-wrap">
            <div class="dist-bar" role="img" aria-label="运行中 ${counts.running}，已停止 ${counts.stopped}，异常 ${counts.failed}">
                ${counts.running ? `<span class="dist-seg running" style="width:${(counts.running / distTotal * 100).toFixed(1)}%" title="运行中 ${counts.running}"></span>` : ''}
                ${counts.stopped ? `<span class="dist-seg stopped" style="width:${(counts.stopped / distTotal * 100).toFixed(1)}%" title="已停止 ${counts.stopped}"></span>` : ''}
                ${counts.failed ? `<span class="dist-seg failed" style="width:${(counts.failed / distTotal * 100).toFixed(1)}%" title="异常 ${counts.failed}"></span>` : ''}
                ${counts.other ? `<span class="dist-seg other" style="width:${(counts.other / distTotal * 100).toFixed(1)}%" title="其他 ${counts.other}"></span>` : ''}
            </div>
            <div class="dist-legend">
                <span><i class="swatch running"></i>运行中 <b class="mono">${counts.running}</b></span>
                <span><i class="swatch stopped"></i>已停止 <b class="mono">${counts.stopped}</b></span>
                <span><i class="swatch failed"></i>异常 <b class="mono">${counts.failed}</b></span>
                ${counts.other ? `<span><i class="swatch other"></i>其他 <b class="mono">${counts.other}</b></span>` : ''}
            </div>
        </div>`
        : '';

    const toolbar = canWrite ? `
        <button class="btn small primary" type="button" data-action="quick-deploy">一键部署</button>
        <button class="btn small" type="button" data-action="open-upload">高级部署</button>
        <button class="btn small" type="button" data-action="reconcile">巡检</button>
        <button class="btn small" type="button" data-action="open-add-program">手动添加</button>
        <input type="file" id="quick-deploy-file" accept=".exe" hidden>` : '';

    const deploy = state.deploying && state.deploying.nodeId === state.selectedNodeId ? state.deploying : null;
    const deployBanner = deploy
        ? `<div class="deploy-banner ${deploy.status === 'err' ? 'err' : (deploy.status === 'ok' ? 'ok' : '')}" role="status" aria-live="polite">
            <span>${deploy.status === 'pending' ? '正在部署 ' + esc(deploy.name) + '…' : (deploy.status === 'ok' ? esc(deploy.name) + ' ' + esc(deploy.message) : esc(deploy.message))}</span>
            ${deploy.status === 'pending' ? '' : `<span class="spacer"></span>
                ${deploy.status === 'ok' ? `<button class="btn small" type="button" data-action="open-quick-config" data-name="${esc(deploy.name)}">编辑配置</button>` : ''}
                <button class="btn small" type="button" data-action="dismiss-deploy">收起</button>`}
        </div>`
        : '';

    const rows = state.programs.map(p => {
        const ps = progState(p);
        const running = p.status === 'running';
        const cpu = running && num(p.cpu_pct) !== null ? fmtPct(p.cpu_pct, 1) : '-';
        const mem = running && num(p.mem_mb) !== null ? fmtMB(p.mem_mb) : '-';
        const policyLabel = p.restart_policy === 'on-failure' ? 'on-failure 异常拉起'
            : (p.restart_policy === 'never' ? 'never 仅观察' : 'always 偏离即纠正');
        const configBtn = can('config.read')
            ? `<button class="btn small" type="button" data-action="open-quick-config" data-name="${esc(p.name)}">配置</button>`
            : '';
        const ops = configBtn + (canWrite ? `
            <button class="btn small" type="button" data-action="program-action" data-name="${esc(p.name)}" data-act="restart">重启</button>
            <button class="btn small" type="button" data-action="program-action" data-name="${esc(p.name)}" data-act="${running ? 'stop' : 'start'}">${running ? '停止' : '启动'}</button>
            <button class="btn small" type="button" data-action="open-edit-program" data-name="${esc(p.name)}">编辑</button>` : '');
        return `<tr>
            <td>
                <div>${esc(p.label || p.name)}</div>
                <div class="sub mono">${esc(p.name)}</div>
            </td>
            <td>
                <div class="mono">${esc(p.exe || '')}</div>
                <div class="sub">${esc(p.args ? ('参数 ' + p.args + ' · ') : '')}${esc(p.last_result || ('策略 ' + policyLabel))}${p.config_path ? (' · 配置 ' + p.config_path) : ''}</div>
            </td>
            <td><span class="badge ${ps[1]}">${esc(ps[0])}</span>${p.pid > 0 ? `<div class="sub mono">PID ${esc(p.pid)}</div>` : ''}</td>
            <td class="mono">${esc(cpu)}</td>
            <td class="mono">${esc(mem)}</td>
            <td>${p.desired === 'stopped' ? '期望停止' : '期望运行'}</td>
            <td>${esc(policyLabel)}</td>
            <td><div class="row-actions">${ops || '<span class="muted">-</span>'}</div></td>
        </tr>`;
    }).join('');

    return `${pageHead('挂载程序', '选择或拖入 .exe 一键部署 · 起停控制 · 配置行内修改', toolbar)}
    <div class="card">
        <div class="card-head">
            <h2 class="card-title">${esc(nodeName)} · 挂载程序 ${state.programs.length} 项</h2>
            <span class="badge ${state.programCfg.auto_reconcile ? 'ok' : 'muted'}">${state.programCfg.auto_reconcile ? '自动纠正' : '仅观察'}</span>
            <span class="muted">部署目录：${esc(roots.length ? roots[0] : '主机默认程序目录')}</span>
        </div>
        <div class="card-body tight">
            ${canWrite ? '<div class="drop-overlay" id="drop-overlay" hidden><div class="drop-card">松开鼠标，一键部署 .exe 到当前主机</div></div>' : ''}
            ${deployBanner}
            ${distWrap}
            <div class="table-wrap" tabindex="0" role="region" aria-label="数据表格区域">
                <table class="table">
                    <thead><tr><th scope="col">程序</th><th scope="col">可执行文件 / 参数</th><th scope="col">状态 / PID</th><th scope="col">CPU</th><th scope="col">内存</th><th scope="col">期望</th><th scope="col">重启策略</th><th scope="col">操作</th></tr></thead>
                    <tbody>${rows || '<tr><td colspan="8"><div class="empty">该主机尚未部署程序。点击「一键部署」选择本机 .exe（或直接把 .exe 拖到本页）即可上传并启动，一般无需填写其他配置；已有程序可用「手动添加」登记。</div></td></tr>'}</tbody>
                </table>
            </div>
        </div>
    </div>`;
}

// ---------- 配置文件页 ----------
function configStatusRow(c) {
    const [label, cls] = configStatus(c);
    const time = fmtAgo(c.updated_at > 0 ? c.updated_at : c.observed_at);
    const ver = c.version > 0 ? ('v' + c.version) : '-';
    return `<div class="cfg-row ${state.config.path === c.path ? 'active' : ''}" role="button" tabindex="0" data-action="cfg-select" data-path="${esc(c.path)}">
        <div class="cfg-row-top"><span class="cfg-path" title="${esc(c.path)}">${esc(c.path)}</span><span class="badge ${cls}">${esc(label)}</span></div>
        <div class="cfg-row-sub"><span class="mono">${esc(ver)}</span><span>${esc(time)}</span></div>
    </div>`;
}

function viewConfigs() {
    if (!state.selectedNodeId) {
        return `${pageHead('配置文件', '远程读取与编辑挂载程序配置文件 · 保存前备份 · 版本历史与回滚', '')}
        ${emptyState('暂无主机。请先到「节点纳管」生成注册令牌并安装 Agent。')}`;
    }
    const node = nodeForSelected();
    const nodeName = node ? node.name : state.selectedNodeId;
    const canWrite = can('config.write');
    const cfg = state.config;
    const cfgContent = cfg.content || '';
    const cfgLines = cfgContent ? cfgContent.split('\n').length : 0;
    const cfgBytes = new TextEncoder().encode(cfgContent).length;

    const listHtml = state.configs.length
        ? state.configs.map(configStatusRow).join('')
        : '<div class="empty">暂无配置记录<br>可输入主机上的配置文件路径并点击「打开」，或点击「读取节点现状」拉取当前文件</div>';

    const restartOptions = ['<option value="">不重启</option>'].concat(
        state.programs.map(p => `<option value="${esc(p.name)}" ${cfg.restartService === p.name ? 'selected' : ''}>${esc(p.name)}</option>`)
    ).join('');

    const withCfg = state.programs.filter(p => p.config_path && String(p.config_path).length > 0);
    const quickOptions = ['<option value="">选择已绑定配置的程序…</option>'].concat(
        withCfg.map(p => `<option value="${esc(p.config_path)}">${esc((p.label || p.name) + ' → ' + p.config_path)}</option>`)
    ).join('');

    const msgClass = cfg.ok ? 'ok' : 'err';
    const msgText = cfg.message || (cfg.busy ? '处理中…' : '');

    return `${pageHead('配置文件', '远程读取与编辑挂载程序配置文件 · 保存前备份 · 版本历史与回滚',
        `<button class="btn small" data-action="refresh">刷新</button>`)}
    <div class="cfg-layout">
        <div class="card">
            <div class="card-head">
                <h2 class="card-title">配置文件列表</h2>
                <span class="muted">${esc(nodeName)}</span>
                <span class="spacer"></span>
                ${canWrite ? '<button class="btn small" data-action="cfg-new">新建配置</button>' : ''}
            </div>
            <div class="card-body tight"><div class="cfg-list-scroll">${listHtml}</div></div>
        </div>
        <div class="card">
            <div class="card-body">
                <div class="inline-form">
                    <label class="grow">配置文件路径（主机上的 Windows 绝对路径）
                        <input class="field mono" id="cfg-path" value="${esc(cfg.path)}" placeholder="D:\\HWM\\apps\\vision\\config.ini">
                    </label>
                    <button class="btn" type="button" data-action="cfg-open">打开</button>
                </div>
                <div class="inline-form mt-10">
                    <label class="fit">保存后重启程序
                        <select class="field" id="cfg-restart">${restartOptions}</select>
                    </label>
                    <label class="grow">快速打开程序配置
                        <select class="field" id="cfg-program-select">${quickOptions}</select>
                    </label>
                </div>
                <textarea class="field editor" id="cfg-editor" spellcheck="false" aria-label="配置内容" ${cfg.busy ? 'readonly' : ''} placeholder="在此编辑配置内容；可先点「读取节点现状」载入主机上的实际文件">${esc(cfg.content)}</textarea>
                <div class="editor-row">
                    <span class="msg ${msgClass}" role="status" aria-live="polite" title="${esc(msgText)}">${esc(msgText) || ' '}</span>
                    <span class="badge warn" id="cfg-dirty" ${cfg.dirty ? '' : 'hidden'}>未保存</span>
                    <span class="editor-meta mono" id="cfg-meta">${cfgLines} 行 · ${cfgBytes} B</span>
                    <button class="btn small" type="button" data-action="cfg-read" ${canWrite && !cfg.busy ? '' : 'disabled'}>读取节点现状</button>
                    <button class="btn small" type="button" data-action="cfg-versions" ${cfg.path ? '' : 'disabled'}>版本历史</button>
                    <button class="btn small primary" type="button" data-action="cfg-save" title="Ctrl+S" ${canWrite && !cfg.busy ? '' : 'disabled'}>${cfg.restartService ? '保存并重启' : '保存并下发'}</button>
                    ${canWrite ? '' : '<span class="muted">当前账号只读</span>'}
                </div>
            </div>
        </div>
    </div>`;
}

// ---------- 告警 / 审计 / 纳管 ----------
function viewAlerts() {
    const active = state.alertFilter || 'all';
    const counts = {
        all: state.alerts.length,
        firing: state.alerts.filter(a => a.status === 'firing').length,
        acked: state.alerts.filter(a => a.status === 'acked').length,
    };
    const list = active === 'all' ? state.alerts : state.alerts.filter(a => (a.status || '') === active);
    const seg = [['all', '全部'], ['firing', '触发中'], ['acked', '已确认']].map(f => {
        const on = active === f[0];
        return `<button type="button" class="seg-btn ${on ? 'active' : ''}" data-action="alert-filter" data-filter="${f[0]}" aria-pressed="${on ? 'true' : 'false'}">${f[1]} ${counts[f[0]]}</button>`;
    }).join('');
    const rows = list.map(a => {
        const sev = severityLabel(a.severity);
        const st = a.status === 'firing' ? ['触发中', 'danger'] : (a.status === 'acked' ? ['已确认', 'muted'] : [a.status || '-', 'muted']);
        const canAck = a.status === 'firing' && can('alert.ack');
        return `<tr>
            <td class="mono">${esc(fmtDateTime(a.created_at))}</td>
            <td><span class="badge ${sev[1]}">${esc(sev[0])}</span></td>
            <td class="mono">${esc(a.kind || '-')}</td>
            <td>${esc(a.node_name || '-')}</td>
            <td>${esc(a.title || '-')}</td>
            <td><span class="badge ${st[1]}">${esc(st[0])}</span></td>
            <td>${canAck ? `<button class="btn small primary" type="button" data-action="alert-ack" data-id="${esc(a.id)}">确认</button>` : esc(a.acked_by || '-')}</td>
        </tr>`;
    }).join('');
    const emptyText = active === 'all' ? '当前没有告警记录；主机离线或资源越限时会在这里出现'
        : (active === 'firing' ? '当前没有触发中的告警' : '当前没有已确认的告警');
    return `${pageHead('告警中心', '主机离线与资源告警的触发与确认', '<button class="btn small" type="button" data-action="refresh">刷新</button>')}
    <div class="card">
        <div class="card-head">
            <h2 class="card-title">告警列表</h2>
            <span class="spacer"></span>
            <div class="seg" role="group" aria-label="按状态筛选">${seg}</div>
        </div>
        <div class="card-body tight">
            <div class="table-wrap" tabindex="0" role="region" aria-label="数据表格区域">
                <table class="table">
                    <thead><tr><th scope="col">时间</th><th scope="col">级别</th><th scope="col">类型</th><th scope="col">主机</th><th scope="col">标题</th><th scope="col">状态</th><th scope="col">操作 / 确认人</th></tr></thead>
                    <tbody>${rows || `<tr><td colspan="7"><div class="empty">${emptyText}</div></td></tr>`}</tbody>
                </table>
            </div>
        </div>
    </div>`;
}

function viewAudit() {
    const v = state.auditVerify;
    let verifyHtml = '';
    if (v) {
        verifyHtml = v.ok
            ? `<span class="badge ok">审计链完整 · ${esc(v.count)} 条</span>`
            : `<span class="badge danger">审计链异常 · broken_id=${esc(v.broken_id)}</span>`;
    }
    const exportBtns = can('audit.export')
        ? `<button class="btn small" type="button" data-action="audit-export" data-format="csv">导出 CSV</button>
           <button class="btn small" type="button" data-action="audit-export" data-format="json">导出 JSON</button>` : '';
    const rows = state.audit.map(a => {
        const cls = a.result === 'ok' || a.result === 'succeeded' ? 'ok'
            : (a.result === 'failed' ? 'danger' : (a.result === 'denied' ? 'warn' : 'muted'));
        const label = a.result === 'ok' || a.result === 'succeeded' ? '成功'
            : (a.result === 'failed' ? '失败' : (a.result === 'denied' ? '拒绝' : (a.result || '-')));
        const search = [fmtDateTime(a.ts), a.actor, a.action, a.target, a.result, a.detail].map(x => String(x || '')).join(' ').toLowerCase();
        return `<tr data-search="${esc(search)}">
            <td class="mono">${esc(fmtDateTime(a.ts))}</td>
            <td>${esc(a.actor || '-')}</td>
            <td class="mono">${esc(a.action || '-')}</td>
            <td>${esc(a.target || '-')}</td>
            <td><span class="badge ${cls}">${esc(label)}</span></td>
            <td class="dim">${esc(a.detail || '')}</td>
        </tr>`;
    }).join('');
    return `${pageHead('审计日志', '记录关键操作与结果，支持哈希链完整性校验',
        `${verifyHtml}<button class="btn small primary" type="button" data-action="audit-verify">校验审计链</button>${exportBtns}<button class="btn small" type="button" data-action="refresh">刷新</button>`)}
    <div class="card">
        <div class="card-head">
            <h2 class="card-title">最近 100 条审计记录</h2>
            <span class="muted" id="audit-count">${state.audit.length} 条</span>
            <span class="spacer"></span>
            <input class="field audit-search" id="audit-search" type="search" value="${esc(state.auditQuery)}" placeholder="筛选操作者、动作、目标、详情" aria-label="筛选审计记录">
        </div>
        <div class="card-body tight">
            <div class="table-wrap" tabindex="0" role="region" aria-label="数据表格区域">
                <table class="table" id="audit-table">
                    <thead><tr><th scope="col">时间</th><th scope="col">操作者</th><th scope="col">动作</th><th scope="col">目标</th><th scope="col">结果</th><th scope="col">详情</th></tr></thead>
                    <tbody>${rows || '<tr><td colspan="6"><div class="empty">暂无审计记录，关键操作会自动记录在这里</div></td></tr>'}${rows ? '<tr id="audit-no-match" hidden><td colspan="6"><div class="empty">没有匹配的审计记录</div></td></tr>' : ''}</tbody>
                </table>
            </div>
        </div>
    </div>`;
}

function applyAuditFilter() {
    const table = document.getElementById('audit-table');
    if (!table) return;
    const input = document.getElementById('audit-search');
    const q = (input ? input.value : state.auditQuery || '').trim().toLowerCase();
    const rows = Array.from(table.querySelectorAll('tbody tr[data-search]'));
    let visible = 0;
    rows.forEach(tr => {
        const show = !q || tr.dataset.search.indexOf(q) >= 0;
        tr.hidden = !show;
        if (show) visible++;
    });
    const noMatch = document.getElementById('audit-no-match');
    if (noMatch) noMatch.hidden = !(rows.length > 0 && visible === 0);
    const count = document.getElementById('audit-count');
    if (count) count.textContent = rows.length === 0 ? '0 条' : (q ? (visible + ' / ' + rows.length + ' 条') : (rows.length + ' 条'));
}

function viewEnroll() {
    let banner = '';
    if (state.newToken && state.newToken.token) {
        const nt = state.newToken;
        banner = `<div class="token-banner">
            <div class="token-banner-head">
                <strong>新注册令牌（仅显示一次，请立即复制）</strong>
                <span class="muted">分组 ${esc(nt.group_name || '')} · 类型 ${esc(typeLabel(nt.node_type))}</span>
                <span class="spacer"></span>
                <button class="btn small" type="button" data-action="dismiss-token">隐藏</button>
            </div>
            <div class="token-value">${esc(nt.token)}</div>
            <button class="btn small primary" type="button" data-action="copy-token" data-token="${esc(nt.token)}">复制令牌</button>
        </div>`;
    }
    const rows = state.tokens.map(t => {
        const revoked = truthy(t.revoked);
        const used = num(t.used_at) !== null;
        const expires = num(t.expires_at);
        let status = ['有效', 'ok'];
        if (revoked) status = ['已撤销', 'muted'];
        else if (used) status = ['已使用', 'muted'];
        else if (expires && expires < Date.now() / 1000) status = ['已过期', 'warn'];
        const revocable = !revoked && !used && can('enroll.write');
        return `<tr>
            <td class="mono">${esc(t.id || '-')}</td>
            <td>${esc(t.group_name || '-')}${t.note ? `<div class="sub">${esc(t.note)}</div>` : ''}</td>
            <td>${esc(typeLabel(t.node_type))}</td>
            <td>${truthy(t.auto_approve) ? '自动审批' : '需审批'}</td>
            <td>${esc(t.created_by || '-')}</td>
            <td class="mono">${esc(fmtDateTime(t.created_at))}</td>
            <td class="mono">${esc(fmtDateTime(t.expires_at))}</td>
            <td><span class="badge ${status[1]}">${esc(status[0])}</span></td>
            <td>${revocable ? `<button class="btn small danger" type="button" data-action="token-revoke" data-id="${esc(t.id)}">撤销</button>` : ''}</td>
        </tr>`;
    }).join('');
    return `${pageHead('节点纳管', '生成一次性注册令牌，在 Windows 主机上运行 Agent 完成纳管', '<button class="btn small" type="button" data-action="refresh">刷新</button>')}
    ${banner}
    <div class="card">
        <div class="card-head"><h2 class="card-title">生成注册令牌</h2><span class="muted">令牌有效期最长 1440 分钟</span></div>
        <div class="card-body">
            <form class="inline-form" data-form="enroll">
                <label>分组<input class="field" id="tok-group" value="未分组"></label>
                <label>主机类型<select class="field" id="tok-type"><option value="host">主机（host）</option><option value="workstation">工作站（workstation）</option></select></label>
                <label>有效期（分钟）<input class="field mono" id="tok-ttl" type="number" min="1" max="1440" value="30"></label>
                <label class="check"><input type="checkbox" id="tok-auto"> 自动审批</label>
                <label class="grow">备注<input class="field" id="tok-note" placeholder="可选"></label>
                <button class="btn primary" type="submit">生成注册令牌</button>
            </form>
        </div>
    </div>
    <div class="card">
        <div class="card-head"><h2 class="card-title">注册令牌</h2><span class="muted">${state.tokens.length} 条</span></div>
        <div class="card-body tight">
            <div class="table-wrap" tabindex="0" role="region" aria-label="数据表格区域">
                <table class="table">
                    <thead><tr><th scope="col">ID</th><th scope="col">分组</th><th scope="col">类型</th><th scope="col">审批</th><th scope="col">创建人</th><th scope="col">创建时间</th><th scope="col">过期时间</th><th scope="col">状态</th><th scope="col">操作</th></tr></thead>
                    <tbody>${rows || '<tr><td colspan="9"><div class="empty">暂无注册令牌；生成后到目标主机运行 hwm-agent 完成纳管</div></td></tr>'}</tbody>
                </table>
            </div>
        </div>
    </div>`;
}

// ===================== 配置编辑与任务轮询 =====================
function resetConfigState() {
    state.config = {
        path: '', loadedPath: '', content: '', baseSha: '', restartService: '',
        busy: false, dirty: false, message: '', ok: true, taskId: 0, versions: [],
    };
}
function setConfigMessage(msg, ok) {
    state.config.message = msg || '';
    state.config.ok = ok !== false;
}

function updateConfigMeta() {
    const meta = document.getElementById('cfg-meta');
    if (!meta) return;
    const content = state.config.content || '';
    const lines = content ? content.split('\n').length : 0;
    const bytes = new TextEncoder().encode(content).length;
    meta.textContent = lines + ' 行 · ' + bytes + ' B';
}

function guardConfigDirty(next) {
    if (!state.config.dirty) { next(); return; }
    confirmModal('放弃未保存的配置修改',
        '配置编辑器中有尚未下发的修改，继续操作会丢弃这些修改。',
        '放弃修改', () => {
            state.config.dirty = false;
            next();
        });
}

function selectConfigPath(path) {
    path = String(path || '').trim();
    if (!path || !state.selectedNodeId) return;
    if (state.config.dirty) {
        guardConfigDirty(() => applySelectConfigPath(path));
        return;
    }
    applySelectConfigPath(path);
}

async function applySelectConfigPath(path) {
    const nid = state.selectedNodeId;
    const cfg = state.config;
    cfg.path = path;
    cfg.loadedPath = '';
    cfg.baseSha = '';
    cfg.content = '';
    cfg.versions = [];
    cfg.taskId = 0;
    cfg.busy = false;
    cfg.dirty = false;
    setConfigMessage('正在加载配置版本…', true);
    renderView();

    const vr = await api('GET', '/api/v1/configs/versions?node_id=' + enc(nid) + '&path=' + enc(path), null, { silent: true });
    if (state.selectedNodeId !== nid || state.config.path !== path) return;
    if (vr.code !== 200) {
        setConfigMessage((vr.data && vr.data.message) || '读取版本列表失败', false);
        renderView();
        return;
    }
    const versions = (vr.data && vr.data.versions) || [];
    cfg.versions = versions;
    if (versions.length > 0) {
        const v = versions[0].version;
        const cr = await api('GET', '/api/v1/configs/versions/content?node_id=' + enc(nid) + '&path=' + enc(path) + '&version=' + enc(v), null, { silent: true });
        if (state.selectedNodeId !== nid || state.config.path !== path) return;
        if (cr.code === 200) {
            cfg.content = (cr.data && cr.data.content) || '';
            cfg.baseSha = (cr.data && cr.data.sha256) || '';
            cfg.loadedPath = path;
            setConfigMessage('已载入最新下发版本 v' + v + '（编辑后点击「保存并下发」写入主机）', true);
        } else {
            setConfigMessage((cr.data && cr.data.message) || '加载版本内容失败', false);
        }
    } else {
        const ob = await api('GET', '/api/v1/configs/observed?node_id=' + enc(nid) + '&path=' + enc(path), null, { silent: true });
        if (state.selectedNodeId !== nid || state.config.path !== path) return;
        if (ob.code === 200 && ob.data && ob.data.observed) {
            cfg.content = ob.data.observed.content || '';
            cfg.baseSha = ob.data.observed.sha256 || '';
            cfg.loadedPath = path;
            setConfigMessage('已载入主机读取的现状（未下发过），编辑保存后将下发该文件', true);
        } else {
            cfg.content = '';
            cfg.baseSha = '';
            cfg.loadedPath = '';
            const node = nodeForSelected();
            if (can('node.write') && node && node.status === 'online') {
                renderView();
                autoReadConfigFromNode(nid, path);
                return;
            }
            setConfigMessage('该路径尚无下发记录，可点击「读取节点现状」从主机拉取当前文件', true);
        }
    }
    renderView();
}

function openConfigByPath() {
    const el = document.getElementById('cfg-path');
    const p = (el ? el.value : state.config.path || '').trim();
    if (!p) {
        setConfigMessage('请输入主机上的配置文件绝对路径', false);
        renderView();
        return;
    }
    selectConfigPath(p);
}

function newConfig() {
    guardConfigDirty(() => {
        resetConfigState();
        setConfigMessage('输入配置文件路径与内容，保存并下发后将在主机上创建或覆盖该文件', true);
        renderView();
    });
}

function readConfigFromNode() {
    if (state.config.busy) return;
    if (state.config.dirty) {
        guardConfigDirty(doReadConfigFromNode);
        return;
    }
    doReadConfigFromNode();
}

async function autoReadConfigFromNode(nid, path) {
    if (state.selectedNodeId !== nid || state.config.path !== path || state.config.busy) return;
    state.config.busy = true;
    setConfigMessage('正在读取主机上的实际文件…', true);
    renderView();
    const r = await api('POST', '/api/v1/nodes/' + enc(nid) + '/configs/read', { path: path }, { silent: true });
    if (state.selectedNodeId !== nid || state.config.path !== path) return;
    if (r.code !== 202) {
        state.config.busy = false;
        setConfigMessage((r.data && r.data.message) || '读取请求失败', false);
        renderView();
        return;
    }
    setConfigMessage('已请求读取主机现状（任务 #' + r.data.task_id + '）…', true);
    renderView();
    pollTask(r.data.task_id, 'read', nid, path);
}

async function doReadConfigFromNode() {
    const el = document.getElementById('cfg-path');
    const p = (el ? el.value : state.config.path || '').trim();
    if (!state.selectedNodeId || !p) {
        setConfigMessage('请先选择主机并填写配置文件路径', false);
        renderView();
        return;
    }
    const nid = state.selectedNodeId;
    state.config.path = p;
    state.config.busy = true;
    setConfigMessage('正在请求 Agent 读取主机现状…', true);
    renderView();
    const r = await api('POST', '/api/v1/nodes/' + enc(nid) + '/configs/read', { path: p }, { silent: true });
    if (state.selectedNodeId !== nid) return;
    if (r.code !== 202) {
        state.config.busy = false;
        setConfigMessage((r.data && r.data.message) || '读取请求失败', false);
        renderView();
        return;
    }
    setConfigMessage('已请求 Agent 读取主机现状（任务 #' + r.data.task_id + '）…', true);
    renderView();
    pollTask(r.data.task_id, 'read', nid, p);
}

async function saveConfig() {
    if (state.config.busy) return;
    const ta = document.getElementById('cfg-editor');
    if (ta) state.config.content = ta.value;
    const pathEl = document.getElementById('cfg-path');
    const p = (pathEl ? pathEl.value : state.config.path || '').trim();
    if (!state.selectedNodeId || !p) {
        setConfigMessage('请先选择主机并填写配置文件路径', false);
        renderView();
        return;
    }
    const nid = state.selectedNodeId;
    const baseSha = (p === state.config.loadedPath) ? state.config.baseSha : '';
    state.config.path = p;
    state.config.busy = true;
    setConfigMessage('正在下发配置…', true);
    renderView();
    const r = await api('POST', '/api/v1/nodes/' + enc(nid) + '/configs', {
        path: p,
        content: state.config.content,
        base_sha256: baseSha,
        restart_service: state.config.restartService || '',
    }, { silent: true });
    if (state.selectedNodeId !== nid) return;
    if (r.code !== 202) {
        state.config.busy = false;
        setConfigMessage((r.data && r.data.message) || '配置下发失败', false);
        renderView();
        return;
    }
    state.config.loadedPath = p;
    state.config.baseSha = (r.data && r.data.sha256) || baseSha;
    state.config.dirty = false;
    setConfigMessage('已创建下发任务 #' + r.data.task_id + '（v' + r.data.version + '），等待 Agent 应用…', true);
    renderView();
    pollTask(r.data.task_id, 'apply', nid, p);
}

async function pollTask(taskId, kind, nid, path) {
    state.config.taskId = taskId;
    for (let tries = 0; tries < 30; tries++) {
        await sleep(700);
        if (state.config.taskId !== taskId) return;
        if (state.selectedNodeId !== nid || state.config.path !== path) {
            state.config.taskId = 0;
            state.config.busy = false;
            return;
        }
        const r = await api('GET', '/api/v1/tasks/' + enc(taskId), null, { silent: true });
        if (r.code !== 200 || !r.data || !r.data.task) continue;
        const t = r.data.task;
        if (t.status === 'pending' || t.status === 'dispatched') continue;
        state.config.taskId = 0;
        state.config.busy = false;
        if (t.status === 'succeeded') {
            if (kind === 'read') {
                let obj = t.result;
                if (typeof obj === 'string') {
                    try { obj = JSON.parse(obj); } catch (e) { obj = {}; }
                }
                if (obj && typeof obj.content === 'string') {
                    state.config.content = obj.content;
                    state.config.baseSha = obj.sha256 || '';
                    state.config.loadedPath = path;
                    state.config.dirty = false;
                    setConfigMessage('已读取主机现状，可编辑后保存并下发', true);
                } else {
                    const ob = await api('GET', '/api/v1/configs/observed?node_id=' + enc(nid) + '&path=' + enc(path), null, { silent: true });
                    if (ob.code === 200 && ob.data && ob.data.observed) {
                        state.config.content = ob.data.observed.content || '';
                        state.config.baseSha = ob.data.observed.sha256 || '';
                        state.config.loadedPath = path;
                        state.config.dirty = false;
                        setConfigMessage('已读取主机现状，可编辑后保存并下发', true);
                    } else {
                        setConfigMessage('读取成功但未返回文件内容', false);
                    }
                }
            } else {
                setConfigMessage('配置已下发并应用', true);
                toast('配置已下发并应用');
            }
            await refreshConfigsList();
        } else {
            const resText = typeof t.result === 'string' && t.result ? t.result : t.status;
            if (kind === 'read' && /不存在|not exist|no such file/i.test(resText)) {
                setConfigMessage('主机上尚无此文件，可直接填写内容后点击「保存并下发」创建', true);
            } else {
                setConfigMessage('任务失败：' + resText, false);
                toast('配置任务失败', true);
            }
            await refreshConfigsList();
        }
        renderView();
        return;
    }
    state.config.taskId = 0;
    state.config.busy = false;
    setConfigMessage('任务仍在处理中，请稍后点击「刷新」查看结果', true);
    renderView();
}

async function openConfigVersions() {
    const el = document.getElementById('cfg-path');
    const p = (el ? el.value : state.config.path || '').trim();
    if (!state.selectedNodeId || !p) { toast('请先选择配置文件', true); return; }
    const r = await api('GET', '/api/v1/configs/versions?node_id=' + enc(state.selectedNodeId) + '&path=' + enc(p), null, { silent: true });
    if (r.code !== 200) { toast((r.data && r.data.message) || '读取版本历史失败', true); return; }
    const vers = (r.data && r.data.versions) || [];
    state.config.versions = vers;
    const rows = vers.map(v => `<tr>
        <td class="mono">v${esc(v.version)}</td>
        <td class="mono">${esc(String(v.sha256 || '').slice(0, 12))}</td>
        <td>${esc(v.size != null ? v.size + ' B' : '-')}</td>
        <td>${esc(v.created_by || '-')}</td>
        <td class="mono">${esc(fmtDateTime(v.created_at))}</td>
        <td><div class="row-actions">
            <button class="btn small" data-action="cfg-load-version" data-path="${esc(p)}" data-version="${esc(v.version)}">载入编辑</button>
            <button class="btn small danger" data-action="cfg-rollback" data-path="${esc(p)}" data-version="${esc(v.version)}" ${can('config.write') ? '' : 'disabled'}>回滚</button>
        </div></td>
    </tr>`).join('');
    openModal({
        title: '版本历史 · ' + p,
        width: 760,
        body: vers.length
            ? `<div class="hint">载入历史版本仅填入编辑器，需点击「保存并下发」生效；回滚会重新下发该版本，Agent 保存前会备份主机现有文件。</div>
               <div class="table-wrap" tabindex="0" role="region" aria-label="数据表格区域"><table class="table">
                   <thead><tr><th scope="col">版本</th><th scope="col">摘要</th><th scope="col">大小</th><th scope="col">创建人</th><th scope="col">时间</th><th scope="col">操作</th></tr></thead>
                   <tbody>${rows}</tbody>
               </table></div>`
            : '<div class="empty">该配置文件尚无历史版本</div>',
        footer: '<button class="btn" data-action="modal-close">关闭</button>',
    });
}

function loadConfigVersion(path, version) {
    if (state.config.dirty) {
        guardConfigDirty(() => doLoadConfigVersion(path, version));
        return;
    }
    doLoadConfigVersion(path, version);
}

async function doLoadConfigVersion(path, version) {
    const r = await api('GET', '/api/v1/configs/versions/content?node_id=' + enc(state.selectedNodeId) + '&path=' + enc(path) + '&version=' + enc(version), null, { silent: true });
    if (r.code !== 200) { toast((r.data && r.data.message) || '载入版本失败', true); return; }
    state.config.path = path;
    state.config.loadedPath = path;
    state.config.content = (r.data && r.data.content) || '';
    state.config.baseSha = (r.data && r.data.sha256) || '';
    state.config.dirty = false;
    setConfigMessage('已载入历史版本 v' + version + '（尚未下发，点击「保存并下发」生效）', true);
    closeModal();
    renderView();
}

function rollbackConfig(path, version) {
    closeModal();
    confirmModal('回滚配置文件',
        '将把「' + path + '」回滚到 v' + version + ' 并重新下发；Agent 保存前会备份主机现有文件。',
        '确认回滚', async () => {
            if (state.config.busy) return;
            setConfigMessage('正在提交回滚…', true);
            state.config.busy = true;
            renderView();
            const r = await api('POST', '/api/v1/configs/rollback', {
                node_id: state.selectedNodeId, path: path, version: Number(version), restart_service: '',
            }, { silent: true });
            if (r.code === 200 || r.code === 202) {
                state.config.busy = false;
                setConfigMessage('已提交回滚：将重新下发 v' + version + '（任务 #' + (r.data && r.data.task_id) + '）', true);
                toast('已提交回滚');
                renderView();
                if (r.data && r.data.task_id) pollTask(r.data.task_id, 'apply', state.selectedNodeId, path);
                refreshConfigsList().then(renderView);
            } else {
                state.config.busy = false;
                setConfigMessage((r.data && r.data.message) || '回滚失败', false);
                toast(state.config.message, true);
                renderView();
            }
        });
}

// ===================== 挂载程序操作 =====================
function openProgramModal(prog) {
    const editing = !!prog;
    const p = prog || { name: '', label: '', exe: '', args: '', work_dir: '', config_path: '', desired: 'running', restart_policy: 'always' };
    const policy = ['always', 'on-failure', 'never'].indexOf(p.restart_policy) >= 0 ? p.restart_policy : 'always';
    openModal({
        title: editing ? '编辑挂载程序' : '添加挂载程序',
        width: 580,
        body: `<div class="form-grid">
            <label>程序标识<input class="field" id="prog-name" value="${esc(p.name)}" ${editing ? 'disabled' : ''} placeholder="如 vision（字母/数字/._@-，最长 64）"></label>
            <label>显示名（可选）<input class="field" id="prog-label" value="${esc(p.label || '')}" placeholder="留空则显示程序标识"></label>
            <label class="span2">可执行文件路径（.exe，须在主机允许根目录内）<input class="field mono" id="prog-exe" value="${esc(p.exe || '')}" placeholder="D:\\HWM\\apps\\vision.exe"></label>
            <label>启动参数（可选）<input class="field" id="prog-args" value="${esc(p.args || '')}" placeholder="--cam 0"></label>
            <label>工作目录（可选）<input class="field" id="prog-workdir" value="${esc(p.work_dir || '')}" placeholder="D:\\HWM\\apps"></label>
            <label class="span2">配置文件路径（可选，用于「配置文件」页快速打开与保存后重启）<input class="field mono" id="prog-config" value="${esc(p.config_path || '')}" placeholder="D:\\HWM\\apps\\vision\\config.ini"></label>
            <label>期望状态<select class="field" id="prog-desired">
                <option value="running" ${p.desired !== 'stopped' ? 'selected' : ''}>运行中</option>
                <option value="stopped" ${p.desired === 'stopped' ? 'selected' : ''}>已停止</option>
            </select></label>
            <label>重启策略<select class="field" id="prog-policy">
                <option value="always" ${policy === 'always' ? 'selected' : ''}>always 偏离即纠正</option>
                <option value="on-failure" ${policy === 'on-failure' ? 'selected' : ''}>on-failure 异常时拉起</option>
                <option value="never" ${policy === 'never' ? 'selected' : ''}>never 仅观察</option>
            </select></label>
            <label class="check span2"><input type="checkbox" id="prog-auto" ${state.programCfg.auto_reconcile !== false ? 'checked' : ''}> 自动纠正：偏离期望状态时自动启停（关闭则仅采集状态）</label>
            <div class="form-err span2" id="prog-err"></div>
        </div>`,
        footer: `${editing ? `<button class="btn danger" data-action="remove-program" data-name="${esc(p.name)}">移除</button>` : ''}
            <span class="spacer"></span>
            <button class="btn" data-action="modal-close">取消</button>
            <button class="btn primary" data-action="save-program" data-orig="${esc(editing ? p.name : '')}">保存</button>`,
    });
}

function modalVal(id) {
    const el = document.getElementById(id);
    return el ? String(el.value || '').trim() : '';
}

async function saveProgram(origName, btn) {
    const errEl = document.getElementById('prog-err');
    const fail = m => { if (errEl) errEl.textContent = m; };
    const name = origName || modalVal('prog-name');
    const exe = modalVal('prog-exe');
    const workDir = modalVal('prog-workdir');
    const configPath = modalVal('prog-config');
    if (!/^[A-Za-z0-9_.@-]{1,64}$/.test(name)) return fail('程序标识只能包含字母、数字、点、下划线、@ 与连字符（最长 64）');
    if (!/^[A-Za-z]:\\.+\.exe$/i.test(exe)) return fail('程序路径必须是 Windows .exe 绝对路径，例如 C:\\HWM\\apps\\vision.exe');
    if (workDir && !/^[A-Za-z]:\\/i.test(workDir)) return fail('工作目录必须是 Windows 绝对路径');
    if (configPath && !/^[A-Za-z]:\\/i.test(configPath)) return fail('配置文件路径必须是 Windows 绝对路径');
    const desiredEl = document.getElementById('prog-desired');
    const policyEl = document.getElementById('prog-policy');
    const autoEl = document.getElementById('prog-auto');
    const item = {
        name: name,
        label: modalVal('prog-label') || name,
        exe: exe,
        args: modalVal('prog-args'),
        work_dir: workDir,
        config_path: configPath,
        desired: desiredEl ? desiredEl.value : 'running',
        restart_policy: policyEl ? policyEl.value : 'always',
    };
    const manage = [];
    let replaced = false;
    for (const p of state.programs) {
        if (origName && p.name === origName) {
            manage.push(item);
            replaced = true;
            continue;
        }
        if (!origName && p.name === name) return fail('该程序已在挂载清单中');
        manage.push(serializeProgram(p));
    }
    if (!origName || !replaced) manage.push(item);
    const body = {
        auto_reconcile: autoEl ? autoEl.checked : true,
        interval_sec: state.programCfg.interval_sec || 10,
        manage: manage,
    };
    if (errEl) errEl.textContent = '';
    await withLock('program-save', async () => {
        setBtnBusy(btn, true, '保存中…');
        const r = await api('PUT', '/api/v1/nodes/' + enc(state.selectedNodeId) + '/programs', body, { silent: true });
        setBtnBusy(btn, false);
        if (r.code === 200) {
            closeModal();
            toast('挂载程序清单已保存');
            await loadPage('programs', false);
        } else {
            fail((r.data && r.data.message) || '保存失败');
        }
    });
}

function removeProgram(name) {
    closeModal();
    confirmModal('移除挂载程序',
        '将从当前主机移出挂载程序「' + name + '」，Agent 随即停止托管该程序。操作写入审计日志。',
        '确认移除', async () => {
            await withLock('remove-program', async () => {
                const manage = state.programs.filter(p => p.name !== name).map(serializeProgram);
                const r = await api('PUT', '/api/v1/nodes/' + enc(state.selectedNodeId) + '/programs', {
                    auto_reconcile: state.programCfg.auto_reconcile !== false,
                    interval_sec: state.programCfg.interval_sec || 10,
                    manage: manage,
                });
                if (r.code === 200) {
                    toast('已移除挂载程序：' + name);
                    await loadPage('programs', false);
                }
            });
        });
}

async function programAction(name, action) {
    if (!can('program.write')) return;
    await withLock('prog:' + name + ':' + action, async () => {
        const r = await api('POST', '/api/v1/nodes/' + enc(state.selectedNodeId) + '/programs/' + enc(name) + '/action', { action: action });
        if (r.code === 202) {
            toast('已下发：' + action + ' ' + name);
            await loadPage('programs', true);
            if (!isEditing()) renderView();
        }
    });
}

async function reconcilePrograms() {
    if (!can('program.write')) return;
    await withLock('reconcile', async () => {
        const r = await api('POST', '/api/v1/nodes/' + enc(state.selectedNodeId) + '/programs/reconcile', {});
        if (r.code === 202) {
            toast('已下发挂载程序巡检任务 #' + r.data.task_id);
            await loadPage('programs', true);
            if (!isEditing()) renderView();
        }
    });
}

function deriveProgramName(fileName) {
    const base = String(fileName || '').replace(/\.[^.]+$/, '');
    const clean = base.replace(/[^A-Za-z0-9_.@-]+/g, '_').replace(/^_+|_+$/g, '').slice(0, 64);
    return clean || 'app';
}

function applyUploadFileDefaults(input) {
    const file = input && input.files ? input.files[0] : null;
    if (!file) return;
    const nameEl = document.getElementById('up-name');
    const labelEl = document.getElementById('up-label');
    if (nameEl) {
        const prevAuto = nameEl.dataset.auto || '';
        if (nameEl.value.trim() === '' || nameEl.value.trim() === prevAuto) {
            const derived = deriveProgramName(file.name);
            nameEl.value = derived;
            nameEl.dataset.auto = derived;
        }
    }
    if (labelEl && labelEl.value.trim() === '') {
        labelEl.placeholder = file.name.replace(/\.exe$/i, '');
    }
}

function openUploadModal() {
    if (!state.selectedNodeId) { toast('请先选择目标主机', true); return; }
    if (!can('program.write')) { toast('当前账号无挂载程序权限', true); return; }
    const node = nodeForSelected();
    const nodeName = node ? node.name : state.selectedNodeId;
    openModal({
        title: '部署程序到主机',
        width: 580,
        body: `<div class="hint">目标主机：${esc(nodeName)}。选择本机 .exe 后点击「上传并部署」，程序会安装到主机默认程序目录并自动启动；配置文件默认为程序目录下的 config.ini，一般无需填写其他内容。</div>
        <div class="form-grid" id="upload-form">
            <label class="span2">选择本机 .exe 文件<input class="field" id="up-file" type="file" accept=".exe"></label>
            <label>程序标识（自动生成，可修改）<input class="field mono" id="up-name" placeholder="选择文件后自动填写"></label>
            <label>显示名（可选）<input class="field" id="up-label" placeholder="默认使用程序标识"></label>
            <details class="adv-options span2">
                <summary>高级选项（启动参数、工作目录、配置文件、启停策略）</summary>
                <div class="form-grid">
                    <label>启动参数（可选）<input class="field" id="up-args" placeholder="--cam 0"></label>
                    <label>工作目录（可选）<input class="field" id="up-workdir" placeholder="留空 = 程序所在目录"></label>
                    <label class="span2">配置文件路径（可选）<input class="field mono" id="up-config" placeholder="留空 = 程序目录\\config.ini"></label>
                    <label>部署后<select class="field" id="up-desired"><option value="running">自动启动（推荐）</option><option value="stopped">暂不启动</option></select></label>
                    <label>异常退出后<select class="field" id="up-policy"><option value="always">自动重启（推荐）</option><option value="on-failure">仅异常时重启</option><option value="never">不自动重启</option></select></label>
                </div>
            </details>
            <div class="form-err span2" id="upload-err"></div>
        </div>`,
        footer: `<button class="btn" type="button" data-action="modal-close">取消</button>
            <button class="btn primary" type="button" id="upload-submit" data-action="submit-upload">上传并部署</button>`,
    });
}

async function submitUpload(btn) {
    const errEl = document.getElementById('upload-err');
    const fail = m => { if (errEl) errEl.textContent = m; };
    const fileEl = document.getElementById('up-file');
    const file = fileEl && fileEl.files ? fileEl.files[0] : null;
    if (!file) return fail('请选择本机要部署的 .exe 文件');
    if (!/\.exe$/i.test(file.name)) return fail('只能上传 .exe 文件');
    const name = modalVal('up-name') || deriveProgramName(file.name);
    if (!/^[A-Za-z0-9_.@-]{1,64}$/.test(name)) return fail('程序标识只能包含字母、数字、点、下划线、@ 与连字符（最长 64），请修改「程序标识」');
    const desiredEl = document.getElementById('up-desired');
    const policyEl = document.getElementById('up-policy');
    const fd = new FormData();
    fd.append('name', name);
    fd.append('label', modalVal('up-label'));
    fd.append('args', modalVal('up-args'));
    fd.append('work_dir', modalVal('up-workdir'));
    fd.append('config_path', modalVal('up-config'));
    fd.append('desired', desiredEl ? desiredEl.value : 'running');
    fd.append('restart_policy', policyEl ? policyEl.value : 'always');
    fd.append('file', file, file.name);
    if (errEl) errEl.textContent = '';
    const nodeId = state.selectedNodeId;
    await withLock('program-upload', async () => {
        if (btn) { btn.disabled = true; btn.textContent = '正在上传…'; }
        const r = await api('POST', '/api/v1/nodes/' + enc(nodeId) + '/programs/upload', fd, { silent: true });
        if (btn) { btn.disabled = false; btn.textContent = '上传并部署'; }
        if (r.code === 200 || r.code === 201 || r.code === 202) {
            closeModal();
            state.deploying = { nodeId: nodeId, name: name, taskId: (r.data && r.data.task_id) || 0, status: 'pending', message: '' };
            toast('已开始部署：' + name + '，正在分发到主机…');
            await loadPage('programs', false);
            if (r.data && r.data.task_id) watchProgramInstall(r.data.task_id, name, nodeId);
        } else {
            fail((r.data && r.data.message) || ('上传失败（HTTP ' + r.code + '）'));
        }
    });
}

async function watchProgramInstall(taskId, name, nodeId) {
    for (let i = 0; i < 45; i++) {
        await sleep(700);
        if (state.selectedNodeId !== nodeId) return;
        const r = await api('GET', '/api/v1/tasks/' + enc(taskId), null, { silent: true });
        if (r.code !== 200 || !r.data || !r.data.task) continue;
        const t = r.data.task;
        if (t.status === 'pending' || t.status === 'dispatched') continue;
        if (state.selectedNodeId !== nodeId) return;
        if (t.status === 'succeeded') {
            state.deploying = { nodeId: nodeId, name: name, taskId: taskId, status: 'ok', message: '已部署到主机，正在启动' };
            toast('程序已部署：' + name + '，正在启动…');
            await api('POST', '/api/v1/nodes/' + enc(nodeId) + '/programs/reconcile', {}, { silent: true });
            await sleep(1200);
            await loadPage('programs', false);
            renderView();
        } else {
            const detail = typeof t.result === 'string' && t.result ? t.result : t.status;
            state.deploying = { nodeId: nodeId, name: name, taskId: taskId, status: 'err', message: '部署失败：' + detail };
            toast(state.deploying.message, true);
            await loadPage('programs', false);
            renderView();
        }
        return;
    }
    if (state.selectedNodeId === nodeId) {
        state.deploying = { nodeId: nodeId, name: name, taskId: taskId, status: 'pending', message: '部署任务仍在处理中，稍后刷新查看结果' };
        renderView();
    }
}

function openProgramConfig(name) {
    const p = state.programs.find(x => x.name === name);
    if (!p) return;
    const path = programConfigPath(p);
    if (!path) { toast('无法确定配置文件路径，请在配置文件页手动填写', true); return; }
    state.config.restartService = name;
    state.pendingSelectConfig = path;
    if (location.hash === '#/configs') {
        renderNav();
        updateTopbar();
        renderView();
        loadPage('configs', false);
    } else {
        location.hash = '#/configs';
    }
}

function programConfigPath(p) {
    let path = String((p && p.config_path) || '').trim();
    if (path) return path;
    const exe = String((p && p.exe) || '');
    const idx = Math.max(exe.lastIndexOf('\\'), exe.lastIndexOf('/'));
    return idx > 0 ? exe.slice(0, idx) + '\\config.ini' : '';
}

function uniqueProgramName(fileName) {
    const base = deriveProgramName(fileName);
    const used = new Set((state.programs || []).map(p => p.name));
    if (!used.has(base)) return base;
    for (let i = 2; i < 100; i++) {
        const suffix = '-' + i;
        const candidate = base.slice(0, 64 - suffix.length) + suffix;
        if (!used.has(candidate)) return candidate;
    }
    return base.slice(0, 56) + '-' + Date.now().toString().slice(-6);
}

// 一键部署：选择 .exe 后直接上传，全部使用服务端默认配置（默认启动、默认 config.ini）
async function quickDeployFile(file) {
    if (!file) return;
    if (!/\.exe$/i.test(file.name)) { toast('只能部署 .exe 文件', true); return; }
    if (!state.selectedNodeId) { toast('请先选择目标主机', true); return; }
    if (!can('program.write')) { toast('当前账号无挂载程序权限', true); return; }
    if (state.locks['program-upload']) { toast('正在上传，请稍候', true); return; }
    const nodeId = state.selectedNodeId;
    const name = uniqueProgramName(file.name);
    const label = file.name.replace(/\.exe$/i, '');
    const fd = new FormData();
    fd.append('name', name);
    fd.append('label', label);
    fd.append('file', file, file.name);
    state.deploying = { nodeId: nodeId, name: name, taskId: 0, status: 'pending', message: '' };
    renderView();
    toast('已开始一键部署：' + name);
    await withLock('program-upload', async () => {
        const r = await api('POST', '/api/v1/nodes/' + enc(nodeId) + '/programs/upload', fd, { silent: true });
        if (r.code === 200 || r.code === 201 || r.code === 202) {
            state.deploying.taskId = (r.data && r.data.task_id) || 0;
            if (r.data && r.data.task_id) watchProgramInstall(r.data.task_id, name, nodeId);
        } else {
            const msg = (r.data && r.data.message) || ('上传失败（HTTP ' + r.code + '）');
            state.deploying = { nodeId: nodeId, name: name, taskId: 0, status: 'err', message: '部署失败：' + msg };
            toast('部署失败：' + msg, true);
            renderView();
        }
    });
}

function dragHasFiles(e) {
    return !!(e.dataTransfer && Array.from(e.dataTransfer.types || []).includes('Files'));
}

function onFileDragOver(e) {
    if (!dragHasFiles(e) || state.page !== 'programs' || !can('program.write')) return;
    if (document.querySelector('.modal-backdrop')) return;
    const ov = document.getElementById('drop-overlay');
    if (!ov) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = 'copy';
    ov.hidden = false;
}

function onFileDragLeave(e) {
    const ov = document.getElementById('drop-overlay');
    if (!ov) return;
    if (!e.relatedTarget) ov.hidden = true;
}

function onFileDrop(e) {
    if (state.page !== 'programs' || !can('program.write')) return;
    const ov = document.getElementById('drop-overlay');
    if (ov) ov.hidden = true;
    if (!dragHasFiles(e) || document.querySelector('.modal-backdrop')) return;
    e.preventDefault();
    const files = e.dataTransfer.files ? Array.from(e.dataTransfer.files) : [];
    const exe = files.find(f => /\.exe$/i.test(f.name));
    if (!exe) { toast('请拖入 .exe 文件', true); return; }
    quickDeployFile(exe);
}

// ===================== 程序配置快速编辑 =====================
function quickConfigBodyHTML(q) {
    return `<div class="hint">配置文件：<span class="mono">${esc(q.path)}</span> <span class="badge warn" id="qcfg-dirty"${q.dirty ? '' : ' hidden'}>未保存</span></div>
        <textarea class="field mono cfg-editor" id="qcfg-editor" spellcheck="false" placeholder="配置文件内容（保存时将自动创建文件并重启程序）" ${q.busy ? 'readonly' : ''}>${esc(q.content)}</textarea>
        <div class="row-actions" style="margin-top:8px">
            <span class="msg ${q.msgOk ? 'ok' : 'err'}" role="status" aria-live="polite">${esc(q.msg)}</span>
        </div>`;
}

function quickConfigFooterHTML(q) {
    const canWrite = can('config.write');
    return `<button class="btn" type="button" data-action="open-config-page" data-name="${esc(q.program)}">完整配置页</button>
        <span class="spacer"></span>
        <button class="btn" type="button" data-action="modal-close">关闭</button>
        <button class="btn primary" type="button" id="qcfg-save" data-action="qcfg-save" ${canWrite && !q.busy && !q.saving ? '' : 'disabled'}>${q.saving ? '正在保存…' : '保存并重启'}</button>`;
}

function refreshQuickConfigModal(focusEditor) {
    const q = state.qcfg;
    if (!q) return;
    const body = document.querySelector('.modal-body');
    const foot = document.querySelector('.modal-foot');
    const title = document.querySelector('.modal-title');
    if (!body || !foot) return;
    if (title) title.textContent = '编辑配置 · ' + (q.label || q.program);
    body.innerHTML = quickConfigBodyHTML(q);
    foot.innerHTML = quickConfigFooterHTML(q);
    const ta = document.getElementById('qcfg-editor');
    if (focusEditor && ta && !q.busy) ta.focus({ preventScroll: true });
}

async function openQuickConfig(name) {
    const p = state.programs.find(x => x.name === name);
    if (!p) return;
    if (!state.selectedNodeId) { toast('请先选择主机', true); return; }
    if (!can('config.read')) { toast('当前账号无配置读取权限', true); return; }
    const path = programConfigPath(p);
    if (!path) { toast('无法确定配置文件路径，请在配置文件页手动填写', true); return; }
    state.qcfg = {
        nodeId: state.selectedNodeId, program: name, label: p.label || name, path: path,
        content: '', baseSha: '', loaded: false, busy: true, saving: false, dirty: false,
        msg: '正在读取配置…', msgOk: true,
    };
    openModal({
        title: '编辑配置 · ' + (p.label || name),
        width: 680,
        body: quickConfigBodyHTML(state.qcfg),
        footer: quickConfigFooterHTML(state.qcfg),
    });
    await loadQuickConfig();
}

async function loadQuickConfig() {
    const q = state.qcfg;
    if (!q) return;
    const nid = q.nodeId, path = q.path;
    q.busy = true; q.dirty = false; q.msg = '正在读取配置…'; q.msgOk = true;
    refreshQuickConfigModal();
    const vr = await api('GET', '/api/v1/configs/versions?node_id=' + enc(nid) + '&path=' + enc(path), null, { silent: true });
    if (state.qcfg !== q) return;
    const versions = (vr.code === 200 && vr.data && vr.data.versions) || [];
    if (versions.length > 0) {
        const cr = await api('GET', '/api/v1/configs/versions/content?node_id=' + enc(nid) + '&path=' + enc(path) + '&version=' + enc(versions[0].version), null, { silent: true });
        if (state.qcfg !== q) return;
        if (cr.code === 200) {
            q.content = (cr.data && cr.data.content) || '';
            q.baseSha = (cr.data && cr.data.sha256) || '';
            q.loaded = true; q.busy = false;
            q.msg = '已载入最新下发版本 v' + versions[0].version + '，修改后点击「保存并重启」';
            refreshQuickConfigModal(true);
            return;
        }
    }
    const ob = await api('GET', '/api/v1/configs/observed?node_id=' + enc(nid) + '&path=' + enc(path), null, { silent: true });
    if (state.qcfg !== q) return;
    if (ob.code === 200 && ob.data && ob.data.observed) {
        q.content = ob.data.observed.content || '';
        q.baseSha = ob.data.observed.sha256 || '';
        q.loaded = true; q.busy = false;
        q.msg = '已载入主机上的当前文件，修改后点击「保存并重启」';
        refreshQuickConfigModal(true);
        return;
    }
    const node = (state.nodes || []).find(n => n.id === nid);
    if (!can('node.write') || !node || node.status !== 'online') {
        q.busy = false; q.loaded = true;
        q.msg = '该路径尚无下发记录，主机不在线或权限不足，无法自动读取';
        refreshQuickConfigModal(true);
        return;
    }
    q.msg = '正在读取主机上的实际文件…';
    refreshQuickConfigModal();
    const rr = await api('POST', '/api/v1/nodes/' + enc(nid) + '/configs/read', { path: path }, { silent: true });
    if (state.qcfg !== q) return;
    if (rr.code !== 202) {
        q.busy = false; q.loaded = true;
        q.msg = (rr.data && rr.data.message) || '读取请求失败'; q.msgOk = false;
        refreshQuickConfigModal();
        return;
    }
    q.msg = '已请求读取主机现状，等待主机返回…';
    refreshQuickConfigModal();
    const t = await pollQuickTask(q, rr.data.task_id);
    if (!t || state.qcfg !== q) return;
    q.busy = false; q.loaded = true;
    if (t.status === 'succeeded') {
        let obj = t.result;
        if (typeof obj === 'string') { try { obj = JSON.parse(obj); } catch (e) { obj = {}; } }
        if (obj && typeof obj.content === 'string') {
            q.content = obj.content;
            q.baseSha = obj.sha256 || '';
            q.msg = '已读取主机现状，可编辑后保存并重启程序';
            q.msgOk = true;
        } else {
            q.content = '';
            q.baseSha = '';
            q.msg = '读取成功但未返回文件内容，可直接填写后保存';
            q.msgOk = true;
        }
    } else {
        const resText = typeof t.result === 'string' && t.result ? t.result : t.status;
        q.content = ''; q.baseSha = '';
        if (t.status !== 'timeout' && /不存在|not exist|no such file/i.test(resText)) {
            q.msg = '主机上尚无此文件，可直接填写内容后点击「保存并重启」创建';
            q.msgOk = true;
        } else if (t.status === 'timeout') {
            q.msg = '读取超时，可直接填写内容保存，或稍后重试';
            q.msgOk = true;
        } else {
            q.msg = '读取失败：' + resText;
            q.msgOk = false;
        }
    }
    refreshQuickConfigModal(true);
}

async function pollQuickTask(q, taskId) {
    for (let i = 0; i < 25; i++) {
        await sleep(700);
        if (state.qcfg !== q) return null;
        const r = await api('GET', '/api/v1/tasks/' + enc(taskId), null, { silent: true });
        if (r.code !== 200 || !r.data || !r.data.task) continue;
        const t = r.data.task;
        if (t.status === 'pending' || t.status === 'dispatched') continue;
        return t;
    }
    return { status: 'timeout' };
}

async function saveQuickConfig() {
    const q = state.qcfg;
    if (!q || q.busy || q.saving) return;
    if (!can('config.write')) { toast('当前账号无配置写入权限', true); return; }
    const ta = document.getElementById('qcfg-editor');
    if (ta) q.content = ta.value;
    q.saving = true; q.msg = '正在保存配置并重启程序…'; q.msgOk = true;
    refreshQuickConfigModal();
    const r = await api('POST', '/api/v1/nodes/' + enc(q.nodeId) + '/configs', {
        path: q.path,
        content: q.content,
        base_sha256: q.baseSha || '',
        restart_service: q.program || '',
    }, { silent: true });
    if (state.qcfg !== q) return;
    if (r.code !== 202) {
        q.saving = false;
        q.msg = (r.data && r.data.message) || '配置下发失败';
        q.msgOk = false;
        refreshQuickConfigModal();
        return;
    }
    q.baseSha = (r.data && r.data.sha256) || q.baseSha;
    q.dirty = false;
    q.msg = '已创建下发任务 #' + r.data.task_id + '，等待主机应用并重启程序…';
    refreshQuickConfigModal();
    const t = await pollQuickTask(q, r.data.task_id);
    if (state.qcfg !== q) return;
    q.saving = false;
    if (t && t.status === 'succeeded') {
        q.msg = '配置已保存并应用到主机，程序已重启';
        q.msgOk = true;
        q.loaded = true;
        toast('配置已保存，程序已重启');
        if (state.config.path === q.path) {
            state.config.content = q.content;
            state.config.baseSha = q.baseSha;
            state.config.loadedPath = q.path;
            state.config.dirty = false;
        }
        refreshQuickConfigModal();
        loadPage('programs', true);
    } else {
        const resText = t ? (typeof t.result === 'string' && t.result ? t.result : t.status) : '超时';
        q.msg = '保存失败：' + resText;
        q.msgOk = false;
        refreshQuickConfigModal();
        toast('配置保存失败', true);
    }
}

// ===================== 节点与电源操作 =====================
function openNodeEditModal() {
    if (!can('node.write')) return;
    const node = nodeForSelected();
    if (!node) return;
    openModal({
        title: '编辑主机信息',
        width: 480,
        body: `<div class="form-grid">
            <label class="span2">主机名称（字母/数字/._-，最长 64）<input class="field mono" id="node-name" value="${esc(node.name || '')}"></label>
            <label>分组<input class="field" id="node-group" value="${esc(node.group_name || '')}" placeholder="未分组"></label>
            <label>标签<input class="field" id="node-labels" value="${esc(node.labels || '')}" placeholder="role=ops;site=a"></label>
            <div class="form-err span2" id="node-edit-err"></div>
        </div>`,
        footer: `<button class="btn" type="button" data-action="modal-close">取消</button>
            <button class="btn primary" type="button" data-action="save-node-info">保存</button>`,
    });
}

async function saveNodeInfo() {
    const errEl = document.getElementById('node-edit-err');
    const fail = m => { if (errEl) errEl.textContent = m; };
    const name = modalVal('node-name');
    const group = modalVal('node-group');
    const labels = modalVal('node-labels');
    if (!/^[A-Za-z0-9_.-]{1,64}$/.test(name)) return fail('主机名需为 1–64 位字母、数字、点、下划线或连字符');
    const nodeId = state.selectedNodeId;
    const btn = document.querySelector('[data-action="save-node-info"]');
    await withLock('node-info', async () => {
        setBtnBusy(btn, true, '保存中…');
        const r = await api('PUT', '/api/v1/nodes/' + enc(nodeId), { name: name, group: group, labels: labels }, { silent: true });
        setBtnBusy(btn, false);
        if (r.code === 200) {
            closeModal();
            toast('主机信息已保存');
            await loadPage(state.page, false);
        } else {
            fail((r.data && r.data.message) || '保存失败');
        }
    });
}

async function nodeAction(id, action) {
    const node = state.nodes.find(n => n.id === id) || state.nodeDetail;
    const name = node ? node.name : id;
    if (action === 'delete') {
        confirmModal('删除节点',
            '将永久删除节点「' + name + '」及其监控记录与配置，此操作不可撤销，并写入审计日志。',
            '确认删除', async () => {
                await withLock('node-delete:' + id, async () => {
                    const r = await api('DELETE', '/api/v1/nodes/' + enc(id));
                    if (r.code === 200) {
                        toast('节点已删除');
                        if (state.selectedNodeId === id) {
                            state.selectedNodeId = '';
                            localStorage.removeItem(NODE_KEY);
                            state.nodeDetail = null;
                            resetConfigState();
                        }
                        await loadPage(state.page, false);
                    }
                });
            });
        return;
    }
    const label = { approve: '审批通过', reject: '拒绝', disable: '禁用', enable: '启用' }[action] || action;
    await withLock('node:' + action + ':' + id, async () => {
        const r = await api('POST', '/api/v1/nodes/' + enc(id) + '/' + action, {});
        if (r.code === 200) {
            toast('节点操作成功：' + label);
            await loadPage(state.page, false);
        }
    });
}

function powerAction(action) {
    if (!can('power.control')) { toast('电源控制需要管理员权限', true); return; }
    const node = nodeForSelected();
    if (!node) return;
    const name = node.name;
    const text = action === 'wol'
        ? '将向已配置 MAC 发送 Wake-on-LAN 广播包。是否成功开机以主机重新上线（心跳）为准。'
        : '指令下发后主机将在 10 秒后执行' + (action === 'shutdown' ? '关机' : '重启') + '，Agent 会随主机关机而离线；操作将写入审计日志。';
    confirmModal('确认' + actionText(action), '目标主机：' + name + '。' + text, '确认执行', async () => {
        await withLock('power:' + action, async () => {
            const r = await api('POST', '/api/v1/nodes/' + enc(state.selectedNodeId) + '/power', { action: action });
            if (r.code === 202) {
                toast((r.data && r.data.detail) || ('已下发' + actionText(action) + '指令'));
                await loadPage('nodes', false);
            }
        });
    }, action !== 'wol');
}

async function savePowerConfig() {
    if (!can('power.control')) return;
    const btn = document.querySelector('form[data-form="power-config"] button[type="submit"]');
    await withLock('power-config', async () => {
        const macEl = document.getElementById('pwr-mac');
        const wolEl = document.getElementById('pwr-wol');
        const mac = macEl ? macEl.value.trim() : '';
        const wol = wolEl ? wolEl.checked : false;
        setBtnBusy(btn, true, '保存中…');
        const r = await api('PUT', '/api/v1/nodes/' + enc(state.selectedNodeId) + '/power-config', { mac: mac, wol_enabled: wol }, { silent: true });
        setBtnBusy(btn, false);
        if (r.code === 200) {
            toast('主机电源配置已保存');
            await loadPage('nodes', false);
        } else {
            toast((r.data && r.data.message) || '保存电源配置失败', true);
        }
    });
}

// ===================== 告警 / 审计 / 纳管操作 =====================
async function ackAlert(id) {
    await withLock('ack:' + id, async () => {
        const r = await api('POST', '/api/v1/alerts/' + enc(id) + '/ack', {});
        if (r.code === 200) {
            toast('告警已确认');
            await loadPage(state.page, false);
        }
    });
}

async function verifyAudit() {
    await withLock('verify-audit', async () => {
        const r = await api('GET', '/api/v1/audit-logs/verify', null, { silent: true });
        if (r.code === 200) {
            state.auditVerify = r.data;
            toast(r.data && r.data.ok ? '审计链完整' : '审计链校验失败', !(r.data && r.data.ok));
            renderView();
        } else {
            toast((r.data && r.data.message) || '校验审计链失败', true);
        }
    });
}

async function exportAudit(format) {
    const headers = {};
    if (state.token) headers['Authorization'] = 'Bearer ' + state.token;
    try {
        const resp = await fetch('/api/v1/audit-logs/export?format=' + enc(format), { headers: headers });
        if (!resp.ok) { toast('导出失败（HTTP ' + resp.status + '）', true); return; }
        const blob = await resp.blob();
        const url = URL.createObjectURL(blob);
        const a = document.createElement('a');
        a.href = url;
        a.download = 'hwm-audit.' + format;
        document.body.appendChild(a);
        a.click();
        a.remove();
        setTimeout(() => URL.revokeObjectURL(url), 1000);
    } catch (e) {
        toast('导出失败：' + e.message, true);
    }
}

async function createToken(e) {
    if (e) e.preventDefault();
    const form = document.querySelector('form[data-form="enroll"]');
    const btn = form ? form.querySelector('button[type="submit"]') : null;
    await withLock('create-token', async () => {
        const groupEl = document.getElementById('tok-group');
        const typeEl = document.getElementById('tok-type');
        const ttlEl = document.getElementById('tok-ttl');
        const autoEl = document.getElementById('tok-auto');
        const noteEl = document.getElementById('tok-note');
        const group = (groupEl ? groupEl.value.trim() : '') || '未分组';
        const nodeType = typeEl ? typeEl.value : 'host';
        const ttl = parseInt(ttlEl ? ttlEl.value : '30', 10) || 30;
        const auto = autoEl ? autoEl.checked : false;
        const note = noteEl ? noteEl.value.trim() : '';
        setBtnBusy(btn, true, '生成中…');
        const r = await api('POST', '/api/v1/enrollment-tokens', {
            group: group, node_type: nodeType, ttl_minutes: ttl, auto_approve: auto, note: note,
        }, { silent: true });
        setBtnBusy(btn, false);
        if (r.code === 201) {
            state.newToken = r.data;
            toast('注册令牌已生成（仅显示一次）');
            await refreshTokens();
            renderView();
        } else {
            toast((r.data && r.data.message) || '生成注册令牌失败', true);
        }
    });
}

function revokeToken(id) {
    confirmModal('撤销注册令牌', '撤销后该令牌立即失效，无法再用于主机注册。操作写入审计日志。', '确认撤销', async () => {
        await withLock('revoke:' + id, async () => {
            const r = await api('DELETE', '/api/v1/enrollment-tokens/' + enc(id));
            if (r.code === 200) {
                toast('令牌已撤销');
                await refreshTokens();
                renderView();
            }
        });
    });
}

async function copyText(text) {
    try {
        await navigator.clipboard.writeText(text);
        toast('已复制到剪贴板');
    } catch (e) {
        window.prompt('自动复制失败，请手动复制以下令牌：', text);
    }
}

// ===================== 锁与弹层 =====================
async function withLock(key, fn) {
    if (state.locks.has(key)) return;
    state.locks.add(key);
    try { return await fn(); } finally { state.locks.delete(key); }
}

function setBtnBusy(btn, busy, busyText) {
    if (!btn) return;
    if (busy) {
        btn.dataset.origText = btn.textContent;
        btn.disabled = true;
        if (busyText) btn.textContent = busyText;
    } else {
        btn.disabled = false;
        if (btn.dataset.origText) btn.textContent = btn.dataset.origText;
    }
}

function openModal(opts) {
    state.modalOk = null;
    const root = document.getElementById('modal-root');
    if (!root.querySelector('.modal-backdrop')) {
        state.modalReturnFocus = document.activeElement;
    }
    const width = opts.width || 520;
    root.innerHTML = `<div class="modal-backdrop" data-action="modal-backdrop">
        <div class="modal" style="max-width:${width}px" role="dialog" aria-modal="true" aria-labelledby="modal-title" tabindex="-1">
            <div class="modal-head">
                <h2 class="modal-title" id="modal-title">${esc(opts.title || '对话框')}</h2>
                <button class="icon-btn" type="button" data-action="modal-close" aria-label="关闭">×</button>
            </div>
            <div class="modal-body">${opts.body || ''}</div>
            ${opts.footer ? `<div class="modal-foot">${opts.footer}</div>` : ''}
        </div>
    </div>`;
    const first = root.querySelector('.modal-body input:not([type=hidden]):not([disabled]), .modal-body select:not([disabled]), .modal-body textarea:not([disabled])');
    const target = first || root.querySelector('.modal-foot .btn.primary') || root.querySelector('.modal');
    if (target) target.focus({ preventScroll: true });
}
function closeModal() {
    state.modalOk = null;
    state.qcfg = null;
    const root = document.getElementById('modal-root');
    if (root) root.innerHTML = '';
    const back = state.modalReturnFocus;
    state.modalReturnFocus = null;
    if (back && back.isConnected && typeof back.focus === 'function') {
        back.focus({ preventScroll: true });
    }
}
function confirmModal(title, message, okText, onOk, danger) {
    openModal({
        title: title,
        width: 440,
        body: `<div class="confirm-text">${esc(message)}</div>`,
        footer: `<button class="btn" data-action="modal-close">取消</button>
            <button class="btn ${danger === false ? 'primary' : 'danger'}" data-action="confirm-ok">${esc(okText || '确认')}</button>`,
    });
    state.modalOk = onOk || null;
}

// ===================== 事件分发 =====================
function onClick(e) {
    const navEl = document.getElementById('nav');
    if (navEl && navEl.classList.contains('open')) {
        const inNav = e.target.closest && e.target.closest('#nav');
        const isToggle = e.target.closest && e.target.closest('[data-action="toggle-nav"]');
        if (!inNav && !isToggle) setNavOpen(false);
        if (inNav && e.target.closest('a')) setNavOpen(false);
    }
    const el = e.target.closest('[data-action]');
    if (!el) return;
    const action = el.dataset.action;
    if (action === 'modal-backdrop') {
        if (e.target === el) closeModal();
        return;
    }
    switch (action) {
        case 'modal-close': closeModal(); break;
        case 'toggle-nav': {
            const nav = document.getElementById('nav');
            setNavOpen(!(nav && nav.classList.contains('open')));
            break;
        }
        case 'confirm-ok': {
            const cb = state.modalOk;
            state.modalOk = null;
            closeModal();
            if (cb) cb();
            break;
        }
        case 'refresh': refreshCurrent(); break;
        case 'toggle-theme': toggleTheme(); break;
        case 'logout': logout(); break;
        case 'open-node': openNode(el.dataset.id); break;

        case 'node-action': nodeAction(el.dataset.id, el.dataset.act); break;
        case 'edit-node': openNodeEditModal(); break;
        case 'save-node-info': saveNodeInfo(); break;
        case 'power-action': powerAction(el.dataset.act); break;
        case 'save-power-config': savePowerConfig(); break;

        case 'open-add-program': openProgramModal(null); break;
        case 'open-edit-program': openProgramModal(state.programs.find(p => p.name === el.dataset.name)); break;
        case 'program-action': programAction(el.dataset.name, el.dataset.act); break;
        case 'remove-program': removeProgram(el.dataset.name); break;
        case 'reconcile': reconcilePrograms(); break;
        case 'quick-deploy': {
            const inp = document.getElementById('quick-deploy-file');
            if (inp) { inp.value = ''; inp.click(); }
            break;
        }
        case 'dismiss-deploy': state.deploying = null; renderView(); break;
        case 'open-upload': openUploadModal(); break;
        case 'save-program': saveProgram(el.dataset.orig || '', el); break;
        case 'submit-upload': submitUpload(el); break;
        case 'open-program-config': openProgramConfig(el.dataset.name); break;
        case 'open-quick-config': openQuickConfig(el.dataset.name); break;
        case 'qcfg-save': saveQuickConfig(); break;
        case 'open-config-page': {
            const pname = el.dataset.name;
            closeModal();
            openProgramConfig(pname);
            break;
        }

        case 'cfg-open': openConfigByPath(); break;
        case 'cfg-select': selectConfigPath(el.dataset.path); break;
        case 'cfg-new': newConfig(); break;
        case 'cfg-read': readConfigFromNode(); break;
        case 'cfg-save': saveConfig(); break;
        case 'cfg-versions': openConfigVersions(); break;
        case 'cfg-load-version': loadConfigVersion(el.dataset.path, el.dataset.version); break;
        case 'cfg-rollback': rollbackConfig(el.dataset.path, el.dataset.version); break;

        case 'alert-ack': ackAlert(el.dataset.id); break;
        case 'alert-filter': state.alertFilter = el.dataset.filter || 'all'; renderView(); break;
        case 'audit-verify': verifyAudit(); break;
        case 'audit-export': exportAudit(el.dataset.format); break;
        case 'create-token': createToken(); break;
        case 'token-revoke': revokeToken(el.dataset.id); break;
        case 'copy-token': copyText(el.dataset.token); break;
        case 'dismiss-token': state.newToken = null; renderView(); break;
        default: break;
    }
}

function onChange(e) {
    const t = e.target;
    if (!t) return;
    if (t.id === 'node-select') {
        onNodeSelect(t.value);
    } else if (t.id === 'cfg-program-select') {
        if (t.value) {
            const matched = state.programs.find(p => p.config_path === t.value);
            if (matched) state.config.restartService = matched.name;
            const sel = document.getElementById('cfg-restart');
            if (sel && matched) sel.value = matched.name;
            selectConfigPath(t.value);
        }
    } else if (t.id === 'cfg-restart') {
        state.config.restartService = t.value;
    } else if (t.id === 'up-file') {
        applyUploadFileDefaults(t);
    } else if (t.id === 'quick-deploy-file') {
        const f = t.files && t.files[0];
        if (f) quickDeployFile(f);
    }
}

function onInput(e) {
    const t = e.target;
    if (!t) return;
    if (t.id === 'cfg-editor') {
        state.config.content = t.value;
        if (!state.config.dirty) {
            state.config.dirty = true;
            const badge = document.getElementById('cfg-dirty');
            if (badge) badge.hidden = false;
        }
        updateConfigMeta();
    } else if (t.id === 'cfg-path') {
        state.config.path = t.value;
    } else if (t.id === 'qcfg-editor' && state.qcfg) {
        state.qcfg.content = t.value;
        if (!state.qcfg.dirty) {
            state.qcfg.dirty = true;
            const badge = document.getElementById('qcfg-dirty');
            if (badge) badge.hidden = false;
        }
    } else if (t.id === 'audit-search') {
        state.auditQuery = t.value;
        applyAuditFilter();
    }
}

function onSubmit(e) {
    const form = e.target;
    if (!form || !form.dataset) return;
    const kind = form.dataset.form;
    if (!kind) return;
    e.preventDefault();
    if (kind === 'login') handleLogin();
    else if (kind === 'enroll') createToken();
    else if (kind === 'power-config') savePowerConfig();
}

// ===================== 启动 =====================
window.addEventListener('DOMContentLoaded', () => {
    applyTheme();
    document.addEventListener('click', onClick);
    document.addEventListener('change', onChange);
    document.addEventListener('input', onInput);
    document.addEventListener('submit', onSubmit);
    document.addEventListener('mousemove', onChartHover);
    document.documentElement.addEventListener('mouseleave', hideChartHover);
    document.addEventListener('focusin', onChartFocusIn);
    document.addEventListener('focusout', onChartFocusOut);
    document.addEventListener('keydown', onChartKeydown);
    document.addEventListener('dragover', onFileDragOver);
    document.addEventListener('dragleave', onFileDragLeave);
    document.addEventListener('drop', onFileDrop);
    document.addEventListener('keydown', e => {
        const backdrop = document.querySelector('.modal-backdrop');
        if (backdrop) {
            if ((e.ctrlKey || e.metaKey) && (e.key === 's' || e.key === 'S') && e.target && e.target.id === 'qcfg-editor') {
                e.preventDefault();
                saveQuickConfig();
                return;
            }
            if (e.key === 'Escape') { closeModal(); return; }
            if (e.key === 'Tab') {
                const items = Array.from(backdrop.querySelectorAll('button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [href], [tabindex]:not([tabindex="-1"])'))
                    .filter(el => el.offsetParent !== null);
                if (items.length > 0) {
                    const idx = items.indexOf(document.activeElement);
                    if (e.shiftKey && idx <= 0) {
                        e.preventDefault();
                        items[items.length - 1].focus();
                    } else if (!e.shiftKey && (idx === -1 || idx === items.length - 1)) {
                        e.preventDefault();
                        items[0].focus();
                    }
                }
            } else if (e.key === 'Enter' && e.target && e.target.tagName === 'INPUT' && e.target.type !== 'file' && e.target.type !== 'checkbox') {
                const primary = backdrop.querySelector('.modal-foot .btn.primary:not([disabled])');
                if (primary) { e.preventDefault(); primary.click(); }
            }
            return;
        }
        if ((e.ctrlKey || e.metaKey) && (e.key === 's' || e.key === 'S')) {
            if (state.page === 'configs' && can('config.write')) {
                e.preventDefault();
                if (!state.config.busy) saveConfig();
            }
            return;
        }
        if ((e.key === 'Enter' || e.key === ' ') && e.target && e.target.matches && e.target.matches('.cfg-row[data-action]')) {
            e.preventDefault();
            e.target.click();
        }
    });
    window.addEventListener('hashchange', onHashChange);
    boot();
});
