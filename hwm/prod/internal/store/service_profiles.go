package store

import (
	"encoding/json"
	"os"
	"path"
	"strings"
)

// 服务配置档案：把常见服务的配置文件路径与关键字段描述固化下来，
// 管理端据此渲染专用表单并做保存前校验，避免每次都手输路径和盲填字段。

// ProfileField 描述配置文件中的一个字段。
// Key 与解析结果中的 path 对齐：环境变量/键值对为键名，INI 为 "section.key"，YAML 为顶层键或 "parent.key"。
type ProfileField struct {
	Key          string   `json:"key"`
	Label        string   `json:"label"`
	Type         string   `json:"type"` // text / int / enum
	Group        string   `json:"group"`
	Help         string   `json:"help,omitempty"`
	Default      string   `json:"default,omitempty"`
	Min          *int     `json:"min,omitempty"`
	Max          *int     `json:"max,omitempty"`
	Options      []string `json:"options,omitempty"`
	OptionLabels []string `json:"option_labels,omitempty"`
	Required     bool     `json:"required,omitempty"`
	// 关联字段：提示并与同节点另一个档案的键值做一致性校验
	LinkProfile string `json:"link_profile,omitempty"`
	LinkKey     string `json:"link_key,omitempty"`
	LinkKind    string `json:"link_kind,omitempty"` // eq / port
	LinkTip     string `json:"link_tip,omitempty"`
}

// ServiceProfile 是一个服务的配置档案。
type ServiceProfile struct {
	ID             string         `json:"id"`
	Service        string         `json:"service"`
	Name           string         `json:"name"`
	NodeType       string         `json:"node_type"`
	Path           string         `json:"path"`
	Format         string         `json:"format"` // env / ini / yaml / json / text
	Note           string         `json:"note,omitempty"`
	ReadOnly       bool           `json:"read_only,omitempty"`
	ReadOnlyReason string         `json:"read_only_reason,omitempty"`
	AdminOnly      bool           `json:"admin_only,omitempty"`
	Fields         []ProfileField `json:"fields"`
}

func intPtr(v int) *int { return &v }

// ServiceProfiles 返回当前生效的服务配置档案。
// 若设置环境变量 HWM_SERVICE_PROFILES_FILE 指向合法 JSON 档案文件，则优先使用外部档案，
// 修改文件后下次请求立即生效（无需重新编译/重启服务端）(INT-05)。
func ServiceProfiles() []ServiceProfile {
	if list, ok := loadExternalProfiles(); ok {
		return list
	}
	return builtinServiceProfiles()
}

func loadExternalProfiles() ([]ServiceProfile, bool) {
	file := strings.TrimSpace(os.Getenv("HWM_SERVICE_PROFILES_FILE"))
	if file == "" {
		return nil, false
	}
	data, err := os.ReadFile(file)
	if err != nil {
		return nil, false
	}
	var raw []ServiceProfile
	if err := json.Unmarshal(data, &raw); err != nil || len(raw) == 0 {
		return nil, false
	}
	valid := make([]ServiceProfile, 0, len(raw))
	seen := map[string]bool{}
	for _, p := range raw {
		p.ID = strings.TrimSpace(p.ID)
		p.Path = strings.TrimSpace(p.Path)
		if p.ID == "" || p.Path == "" || seen[p.ID] {
			continue
		}
		if p.Format == "" {
			p.Format = "env"
		}
		if p.NodeType == "" {
			p.NodeType = "host"
		}
		if p.Name == "" {
			p.Name = p.ID
		}
		seen[p.ID] = true
		valid = append(valid, p)
	}
	if len(valid) == 0 {
		return nil, false
	}
	return valid, true
}

// builtinServiceProfiles 返回编译内置的服务配置档案。
// 路径按部署默认值给出，管理端允许按实际环境修改；字段需与对应服务的配置文件一致。
func builtinServiceProfiles() []ServiceProfile {
	return []ServiceProfile{
		{
			ID: "vision", Service: "vision", Name: "视觉服务", NodeType: "host",
			Path: "/etc/default/vision", Format: "env",
			Note: "树莓派视觉服务环境变量文件（vision.service），修改后需重启 vision.service",
			Fields: []ProfileField{
				{Key: "UAV_IFACE", Label: "采集网卡", Type: "text", Group: "网络与图传", Default: "eth0", Help: "视觉采集与图传使用的网卡名"},
				{Key: "UAV_A_GROUP", Label: "组播地址", Type: "text", Group: "网络与图传", Default: "239.255.42.22",
					LinkProfile: "srt-relay", LinkKey: "SRT_SRC_GROUP", LinkKind: "eq", LinkTip: "需与「SRT 中继」的组播源地址 SRT_SRC_GROUP 一致"},
				{Key: "UAV_A_PORT", Label: "组播端口", Type: "int", Group: "网络与图传", Default: "57008", Min: intPtr(1), Max: intPtr(65535),
					LinkProfile: "srt-relay", LinkKey: "SRT_SRC_PORT", LinkKind: "eq", LinkTip: "需与「SRT 中继」的组播源端口 SRT_SRC_PORT 一致"},
				{Key: "UAV_A_BITRATE", Label: "视频码率(bps)", Type: "int", Group: "网络与图传", Default: "512000", Min: intPtr(1000), Max: intPtr(50000000)},
				{Key: "UAV_A_FPS", Label: "视频帧率", Type: "int", Group: "网络与图传", Default: "51", Min: intPtr(1), Max: intPtr(240)},
				{Key: "UAV_ENABLE_A", Label: "启用视频发送", Type: "enum", Group: "网络与图传", Default: "1", Options: []string{"0", "1"}, OptionLabels: []string{"关闭", "开启"}},
				{Key: "UAV_SEI_TS", Label: "SEI 时间戳", Type: "enum", Group: "网络与图传", Default: "1", Options: []string{"0", "1"}, OptionLabels: []string{"关闭", "开启"}},

				{Key: "UAV_HTTP_PORT", Label: "HTTP 端口", Type: "int", Group: "HTTP 预览", Default: "8000", Min: intPtr(1), Max: intPtr(65535)},
				{Key: "UAV_STALE_S", Label: "画面过期秒数", Type: "text", Group: "HTTP 预览", Default: "0.5"},
				{Key: "UAV_JPEG_FPS", Label: "JPEG 帧率", Type: "int", Group: "HTTP 预览", Default: "10", Min: intPtr(1), Max: intPtr(120)},
				{Key: "UAV_JPEG_QUALITY", Label: "JPEG 质量", Type: "int", Group: "HTTP 预览", Default: "60", Min: intPtr(1), Max: intPtr(100)},

				{Key: "UAV_DETECT_HZ_IDLE", Label: "空闲检测频率", Type: "int", Group: "目标检测", Default: "20", Min: intPtr(5), Max: intPtr(120)},
				{Key: "UAV_DETECT_HZ_TAG", Label: "标签检测频率", Type: "int", Group: "目标检测", Default: "30", Min: intPtr(5), Max: intPtr(120)},
				{Key: "UAV_THERMAL_LIMIT_C", Label: "热保护阈值(°C)", Type: "int", Group: "目标检测", Default: "75", Min: intPtr(30), Max: intPtr(100)},

				{Key: "UAV_TAG_SIZE", Label: "标签边长(m)", Type: "text", Group: "标签与标定", Default: "0.18925"},
				{Key: "UAV_TAG_ID", Label: "目标标签 ID", Type: "int", Group: "标签与标定", Default: "-1", Min: intPtr(-1), Max: intPtr(10000), Help: "-1 表示自动识别"},
				{Key: "UAV_TAG_BIG_SIZE", Label: "大标签边长(m)", Type: "text", Group: "标签与标定", Default: "0.750"},
				{Key: "UAV_TAG_SMALL_SIZE", Label: "小标签边长(m)", Type: "text", Group: "标签与标定", Default: "0.100"},
				{Key: "UAV_TAG_BIG_ID", Label: "大标签 ID", Type: "int", Group: "标签与标定", Default: "0", Min: intPtr(0), Max: intPtr(1023)},
				{Key: "UAV_TAG_SMALL_ID", Label: "小标签 ID", Type: "int", Group: "标签与标定", Default: "1", Min: intPtr(0), Max: intPtr(1023)},
				{Key: "UAV_NESTED", Label: "双码嵌套检测", Type: "enum", Group: "标签与标定", Default: "1", Options: []string{"0", "1"}, OptionLabels: []string{"关闭", "开启"}, Help: "大码套小码嵌套检测开关"},
				{Key: "UAV_REPROJ_MAX", Label: "重投影误差上限(px)", Type: "text", Group: "标签与标定", Default: "3.0", Help: "0 表示关闭门禁"},
				{Key: "UAV_TAG_SWITCH_ALT", Label: "标签切换高度(m)", Type: "text", Group: "标签与标定", Default: "5.0"},
				{Key: "UAV_CALIB_FILE", Label: "标定文件", Type: "text", Group: "标签与标定", Default: "~/vision/calib.yaml"},
				{Key: "UAV_FX_CORRECT", Label: "焦距修正系数", Type: "text", Group: "标签与标定", Default: "1.0"},

				{Key: "UAV_CTRL_PORT", Label: "控制端口", Type: "int", Group: "控制与安全", Default: "8765", Min: intPtr(1), Max: intPtr(65535)},
				{Key: "UAV_ENABLE_CTRL", Label: "启用控制通道", Type: "enum", Group: "控制与安全", Default: "1", Options: []string{"0", "1"}, OptionLabels: []string{"关闭", "开启"}},
				{Key: "UAV_MAV_CONN", Label: "MAVLink 连接", Type: "text", Group: "控制与安全", Default: "udp:127.0.0.1:14560"},
				{Key: "UAV_TIME_PORT", Label: "时间同步端口", Type: "int", Group: "控制与安全", Default: "8770", Min: intPtr(0), Max: intPtr(65535)},
				{Key: "UAV_CTRL_ALLOW", Label: "允许来源", Type: "text", Group: "控制与安全", Help: "允许访问控制通道的来源；UAV_REQUIRE_AUTH=1 时若与令牌均为空则 8765 不监听"},
				{Key: "UAV_CTRL_TOKEN", Label: "控制令牌", Type: "text", Group: "控制与安全", Help: "控制通道鉴权令牌，建议定期更换"},
				{Key: "UAV_REQUIRE_AUTH", Label: "要求鉴权", Type: "enum", Group: "控制与安全", Default: "1", Options: []string{"0", "1"}, OptionLabels: []string{"关闭", "开启"}, Help: "为 1 时必须同时配置允许来源或控制令牌"},
				{Key: "UAV_RESTART_GUARD", Label: "重启保护", Type: "enum", Group: "控制与安全", Default: "1", Options: []string{"0", "1"}, OptionLabels: []string{"关闭", "开启"}},
				{Key: "UAV_RC_TAKEOVER", Label: "遥控接管", Type: "enum", Group: "控制与安全", Default: "1", Options: []string{"0", "1"}, OptionLabels: []string{"关闭", "开启"}},
				{Key: "UAV_WATCHDOG", Label: "看门狗", Type: "enum", Group: "控制与安全", Default: "1", Options: []string{"0", "1"}, OptionLabels: []string{"关闭", "开启"}},
			},
		},
		{
			ID: "srt-relay", Service: "srt-relay", Name: "SRT 中继", NodeType: "host",
			Path: "/etc/default/srt-relay", Format: "env",
			Note: "组播转 SRT 中继环境变量文件，修改后需重启 srt-relay",
			Fields: []ProfileField{
				{Key: "SRT_SRC_GROUP", Label: "组播源地址", Type: "text", Group: "源端", Default: "239.255.42.22",
					LinkProfile: "vision", LinkKey: "UAV_A_GROUP", LinkKind: "eq", LinkTip: "需与「视觉服务」的组播地址 UAV_A_GROUP 一致"},
				{Key: "SRT_SRC_PORT", Label: "组播源端口", Type: "int", Group: "源端", Default: "57008", Min: intPtr(1), Max: intPtr(65535),
					LinkProfile: "vision", LinkKey: "UAV_A_PORT", LinkKind: "eq", LinkTip: "需与「视觉服务」的组播端口 UAV_A_PORT 一致"},
				{Key: "SRT_SRC_LOCALADDR", Label: "接收网卡地址", Type: "text", Group: "源端", Default: "192.168.1.20"},
				{Key: "SRT_DST_URL", Label: "推流目标 URL", Type: "text", Group: "目标端", Default: "srt://127.0.0.1:8890",
					LinkProfile: "mediamtx", LinkKey: "srtAddress", LinkKind: "port", LinkTip: "端口需与「流媒体服务」的 SRT 监听 srtAddress 一致"},
				{Key: "SRT_STREAMID", Label: "Stream ID", Type: "text", Group: "目标端", Default: "publish:stream"},
				{Key: "SRT_LATENCY", Label: "SRT 延迟(ms)", Type: "int", Group: "目标端", Default: "80", Min: intPtr(20), Max: intPtr(5000)},
			},
		},
		{
			ID: "mavlink-router", Service: "mavlink-router", Name: "MAVLink 路由", NodeType: "host",
			Path: "/etc/mavlink-router/main.conf", Format: "ini",
			Note: "MAVLink 路由配置文件，修改后需重启 mavlink-router",
			Fields: []ProfileField{
				{Key: "General.TcpServerPort", Label: "TCP 服务端口", Type: "int", Group: "通用", Default: "0", Min: intPtr(0), Max: intPtr(65535), Help: "0 表示关闭 TCP 服务"},
				{Key: "UartEndpoint fc.Device", Label: "飞控串口设备", Type: "text", Group: "飞控串口", Default: "/dev/serial0"},
				{Key: "UartEndpoint fc.Baud", Label: "飞控波特率", Type: "enum", Group: "飞控串口", Default: "57600", Options: []string{"57600", "115200", "921600"}},
				{Key: "UdpEndpoint gcs-radio.Mode", Label: "地面站模式", Type: "enum", Group: "地面站电台", Default: "Normal", Options: []string{"Normal", "Server", "Client"}},
				{Key: "UdpEndpoint gcs-radio.Address", Label: "地面站地址", Type: "text", Group: "地面站电台", Default: "192.168.1.100", Help: "地面站固定 IP（2026-12-24 起固定单播，广播不可达已弃用）"},
				{Key: "UdpEndpoint gcs-radio.Port", Label: "地面站端口", Type: "int", Group: "地面站电台", Default: "14550", Min: intPtr(1), Max: intPtr(65535), Help: "需与地面站（PlanMap）监听的 MAVLink 端口一致，默认 14550"},
				{Key: "UdpEndpoint local_probe.Mode", Label: "本地探测模式", Type: "enum", Group: "本地探测", Default: "Normal", Options: []string{"Normal", "Server", "Client"}},
				{Key: "UdpEndpoint local_probe.Address", Label: "本地探测地址", Type: "text", Group: "本地探测", Default: "127.0.0.1"},
				{Key: "UdpEndpoint local_probe.Port", Label: "本地探测端口", Type: "int", Group: "本地探测", Default: "14560", Min: intPtr(1), Max: intPtr(65535), Help: "需与视觉服务 UAV_MAV_CONN 的端口一致（默认 14560）"},
			},
		},
		{
			ID: "mediamtx", Service: "mediamtx", Name: "流媒体服务", NodeType: "host",
			Path: "/home/zf/mediamtx.yml", Format: "yaml",
			Note: "mediamtx 配置文件，paths 等复杂段请切到文本编辑",
			Fields: []ProfileField{
				{Key: "logLevel", Label: "日志级别", Type: "enum", Group: "日志", Default: "info", Options: []string{"error", "warn", "info", "debug"}},
				{Key: "logDestinations", Label: "日志输出", Type: "text", Group: "日志", Default: "[stdout]"},
				{Key: "readTimeout", Label: "读超时", Type: "text", Group: "通用", Default: "10s"},
				{Key: "writeTimeout", Label: "写超时", Type: "text", Group: "通用", Default: "10s"},
				{Key: "writeQueueSize", Label: "写队列大小", Type: "int", Group: "通用", Default: "512", Min: intPtr(1), Max: intPtr(100000)},
				{Key: "udpMaxPayloadSize", Label: "UDP 最大载荷", Type: "int", Group: "通用", Default: "1452", Min: intPtr(576), Max: intPtr(65507)},
				{Key: "rtsp", Label: "启用 RTSP", Type: "enum", Group: "协议开关", Default: "true", Options: []string{"true", "false"}, OptionLabels: []string{"开启", "关闭"}},
				{Key: "srt", Label: "启用 SRT", Type: "enum", Group: "协议开关", Default: "true", Options: []string{"true", "false"}, OptionLabels: []string{"开启", "关闭"}},
				{Key: "rtspAddress", Label: "RTSP 监听", Type: "text", Group: "协议地址", Default: ":8554"},
				{Key: "rtmpAddress", Label: "RTMP 监听", Type: "text", Group: "协议地址", Default: ":1935"},
				{Key: "hlsAddress", Label: "HLS 监听", Type: "text", Group: "协议地址", Default: ":8888"},
				{Key: "webrtcAddress", Label: "WebRTC 监听", Type: "text", Group: "协议地址", Default: ":8889"},
				{Key: "srtAddress", Label: "SRT 监听", Type: "text", Group: "协议地址", Default: ":8890",
					LinkProfile: "srt-relay", LinkKey: "SRT_DST_URL", LinkKind: "port", LinkTip: "端口需与「SRT 中继」的推流目标 SRT_DST_URL 一致"},
				{Key: "pathDefaults.source", Label: "默认路径来源", Type: "text", Group: "路径默认", Default: "publisher"},
				{Key: "pathDefaults.record", Label: "默认路径录像", Type: "enum", Group: "路径默认", Default: "false", Options: []string{"false", "true"}, OptionLabels: []string{"关闭", "开启"}, Help: "Pi 侧不录像，录像只在地面侧开启"},
				{Key: "api", Label: "启用 API", Type: "enum", Group: "管理接口", Default: "false", Options: []string{"false", "true"}, OptionLabels: []string{"关闭", "开启"}},
				{Key: "apiAddress", Label: "API 监听", Type: "text", Group: "管理接口", Default: ":9997"},
				{Key: "metrics", Label: "启用指标", Type: "enum", Group: "管理接口", Default: "false", Options: []string{"false", "true"}, OptionLabels: []string{"关闭", "开启"}},
				{Key: "metricsAddress", Label: "指标监听", Type: "text", Group: "管理接口", Default: ":9998"},
			},
		},
		{
			ID: "vision-unit", Service: "vision", Name: "视觉服务单元（systemd）", NodeType: "host",
			Path: "/etc/systemd/system/vision.service", Format: "ini", AdminOnly: true,
			Note: "vision.service 单元定义；系统敏感路径仅管理员可保存，写入后 Agent 自动 daemon-reload 并重启 vision.service",
			Fields: []ProfileField{
				{Key: "Unit.Description", Label: "单元描述", Type: "text", Group: "Unit"},
				{Key: "Service.User", Label: "运行用户", Type: "text", Group: "Service", Default: "zf"},
				{Key: "Service.WorkingDirectory", Label: "工作目录", Type: "text", Group: "Service", Default: "/home/zf/uavcontrol/pi"},
				{Key: "Service.Restart", Label: "重启策略", Type: "enum", Group: "Service", Default: "on-failure", Options: []string{"on-failure", "always", "no"}},
				{Key: "Service.RestartSec", Label: "重启间隔(秒)", Type: "int", Group: "Service", Default: "2", Min: intPtr(0), Max: intPtr(300)},
				{Key: "Service.EnvironmentFile", Label: "环境文件", Type: "text", Group: "Service", Default: "-/etc/default/vision"},
			},
		},
		{
			ID: "logrotate-vision", Service: "", Name: "视觉日志轮转", NodeType: "host",
			Path: "/etc/logrotate.d/vision", Format: "text",
			Note:   "logrotate 规则（copytruncate），保存后无需重启服务；建议在节点上执行 logrotate -d 校验",
			Fields: []ProfileField{},
		},
		{
			ID: "vision-calib", Service: "vision", Name: "相机标定", NodeType: "host",
			Path: "/home/zf/vision/calib.yaml", Format: "yaml",
			Note:   "OpenCV 标定参数（K/dist）；结构较复杂，建议在文本模式修改，改后需重启 vision.service",
			Fields: []ProfileField{},
		},
		{
			ID: "hwm-agent-unit", Service: "", Name: "Agent 单元（systemd）", NodeType: "host",
			Path: "/etc/systemd/system/hwm-agent.service", Format: "ini", AdminOnly: true,
			Note: "Agent 自身单元文件：仅管理员可查看/修改；禁止通过配置页重启 hwm-agent，改动需上机手工 systemctl restart hwm-agent",
			Fields: []ProfileField{
				{Key: "Unit.Description", Label: "单元描述", Type: "text", Group: "Unit"},
				{Key: "Service.Restart", Label: "重启策略", Type: "enum", Group: "Service", Default: "always", Options: []string{"always", "on-failure", "no"}},
				{Key: "Service.RestartSec", Label: "重启间隔(秒)", Type: "int", Group: "Service", Default: "3", Min: intPtr(0), Max: intPtr(300)},
				{Key: "Service.LimitNOFILE", Label: "文件句柄上限", Type: "int", Group: "Service", Default: "65536", Min: intPtr(1024), Max: intPtr(1048576)},
			},
		},
		{
			ID: "hwm-agent-env", Service: "", Name: "Agent 运行参数（只读）", NodeType: "host",
			Path: "/etc/hwm/hwm-agent.env", Format: "env", ReadOnly: true,
			ReadOnlyReason: "Agent 自身凭据/参数文件受保护，禁止通过配置通道读取或修改，请登录目标机手工编辑",
			Note:           "仅作路径与字段说明，不支持通过配置页读取/保存",
			Fields: []ProfileField{
				{Key: "HWM_SERVER", Label: "服务端地址", Type: "text", Group: "基础"},
				{Key: "HWM_AGENT_NAME", Label: "节点名称", Type: "text", Group: "基础"},
				{Key: "HWM_AGENT_TYPE", Label: "节点类型", Type: "text", Group: "基础"},
				{Key: "HWM_AGENT_GROUP", Label: "节点分组", Type: "text", Group: "基础"},
				{Key: "HWM_AGENT_DATA_DIR", Label: "数据目录", Type: "text", Group: "路径"},
				{Key: "HWM_ALLOWED_ROOTS", Label: "允许根目录", Type: "text", Group: "路径", Help: "配置下发可读写的根目录，以路径分隔符分隔"},
				{Key: "HWM_CA_CERT", Label: "CA 证书路径", Type: "text", Group: "路径"},
				{Key: "HWM_AGENT_LOG", Label: "日志文件", Type: "text", Group: "路径"},
			},
		},
	}
}

// ProfileByID 按 ID 查找内置档案。
func ProfileByID(id string) *ServiceProfile {
	profiles := ServiceProfiles()
	for i := range profiles {
		if profiles[i].ID == id {
			return &profiles[i]
		}
	}
	return nil
}

// ProfileByPath 按规范化路径查找内置档案。
func ProfileByPath(p string) *ServiceProfile {
	cleaned := cleanSlashPath(p)
	profiles := ServiceProfiles()
	for i := range profiles {
		if cleanSlashPath(profiles[i].Path) == cleaned {
			return &profiles[i]
		}
	}
	return nil
}

func cleanSlashPath(p string) string {
	p = strings.ReplaceAll(strings.TrimSpace(p), "\\", "/")
	if p == "" {
		return ""
	}
	return path.Clean(p)
}

// IsDangerousConfigPath 判断路径是否属于系统敏感目录（systemd 单元、sudoers、cron、ssh 等）。
// 这些路径可被用来在目标机上持久化或提权，配置下发仅允许管理员操作，且 Agent 侧默认拒绝写入。
func IsDangerousConfigPath(p string) bool {
	cleaned := cleanSlashPath(p)
	if cleaned == "" {
		return false
	}
	for _, prefix := range dangerousConfigPrefixes {
		if cleaned == prefix || strings.HasPrefix(cleaned, prefix+"/") {
			return true
		}
	}
	return false
}

// IsSystemdUnitPath 判断路径是否位于 systemd 单元目录（写入后需要 daemon-reload）。
func IsSystemdUnitPath(p string) bool {
	cleaned := cleanSlashPath(p)
	for _, prefix := range systemdUnitPrefixes {
		if cleaned == prefix || strings.HasPrefix(cleaned, prefix+"/") {
			return true
		}
	}
	return false
}

var dangerousConfigPrefixes = []string{
	"/etc/systemd/system",
	"/lib/systemd/system",
	"/usr/lib/systemd/system",
	"/run/systemd/system",
	"/etc/sudoers",
	"/etc/sudoers.d",
	"/etc/cron.d",
	"/etc/cron.daily",
	"/etc/cron.hourly",
	"/etc/cron.weekly",
	"/etc/cron.monthly",
	"/etc/crontab",
	"/var/spool/cron",
	"/etc/ssh",
	"/root/.ssh",
	"/etc/ld.so.preload",
	"/etc/profile.d",
	"/etc/bash.bashrc",
	"/etc/rc.local",
	"/etc/pam.d",
	"/etc/security",
}

var systemdUnitPrefixes = []string{
	"/etc/systemd/system",
	"/lib/systemd/system",
	"/usr/lib/systemd/system",
	"/run/systemd/system",
}
