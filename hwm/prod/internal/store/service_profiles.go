package store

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
}

// ServiceProfile 是一个服务的配置档案。
type ServiceProfile struct {
	ID       string         `json:"id"`
	Service  string         `json:"service"`
	Name     string         `json:"name"`
	NodeType string         `json:"node_type"`
	Path     string         `json:"path"`
	Format   string         `json:"format"` // env / ini / yaml / json
	Note     string         `json:"note,omitempty"`
	Fields   []ProfileField `json:"fields"`
}

func intPtr(v int) *int { return &v }

// ServiceProfiles 返回内置的服务配置档案。
// 路径按部署默认值给出，管理端允许按实际环境修改；字段需与对应服务的配置文件一致。
func ServiceProfiles() []ServiceProfile {
	return []ServiceProfile{
		{
			ID: "vision_service", Service: "vision_service", Name: "视觉服务", NodeType: "host",
			Path: "/etc/default/vision", Format: "env",
			Note: "树莓派视觉服务环境变量文件，修改后需重启 vision_service",
			Fields: []ProfileField{
				{Key: "UAV_IFACE", Label: "采集网卡", Type: "text", Group: "网络与图传", Default: "eth0", Help: "视觉采集与图传使用的网卡名"},
				{Key: "UAV_A_GROUP", Label: "组播地址", Type: "text", Group: "网络与图传", Default: "239.255.42.22"},
				{Key: "UAV_A_PORT", Label: "组播端口", Type: "int", Group: "网络与图传", Default: "57008", Min: intPtr(1), Max: intPtr(65535)},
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
				{Key: "UAV_CTRL_ALLOW", Label: "允许来源", Type: "text", Group: "控制与安全", Help: "允许访问控制通道的来源，留空表示不限制"},
				{Key: "UAV_CTRL_TOKEN", Label: "控制令牌", Type: "text", Group: "控制与安全", Help: "控制通道鉴权令牌，建议定期更换"},
				{Key: "UAV_REQUIRE_AUTH", Label: "要求鉴权", Type: "enum", Group: "控制与安全", Default: "1", Options: []string{"0", "1"}, OptionLabels: []string{"关闭", "开启"}},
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
				{Key: "SRT_SRC_GROUP", Label: "组播源地址", Type: "text", Group: "源端", Default: "239.255.42.22"},
				{Key: "SRT_SRC_PORT", Label: "组播源端口", Type: "int", Group: "源端", Default: "57008", Min: intPtr(1), Max: intPtr(65535)},
				{Key: "SRT_SRC_LOCALADDR", Label: "接收网卡地址", Type: "text", Group: "源端", Default: "192.168.1.20"},
				{Key: "SRT_DST_URL", Label: "推流目标 URL", Type: "text", Group: "目标端", Default: "srt://127.0.0.1:8890"},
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
				{Key: "UdpEndpoint gcs-radio.Address", Label: "地面站地址", Type: "text", Group: "地面站电台", Default: "192.168.1.255"},
				{Key: "UdpEndpoint gcs-radio.Port", Label: "地面站端口", Type: "int", Group: "地面站电台", Default: "14550", Min: intPtr(1), Max: intPtr(65535)},
				{Key: "UdpEndpoint local_probe.Mode", Label: "本地探测模式", Type: "enum", Group: "本地探测", Default: "Normal", Options: []string{"Normal", "Server", "Client"}},
				{Key: "UdpEndpoint local_probe.Address", Label: "本地探测地址", Type: "text", Group: "本地探测", Default: "127.0.0.1"},
				{Key: "UdpEndpoint local_probe.Port", Label: "本地探测端口", Type: "int", Group: "本地探测", Default: "14560", Min: intPtr(1), Max: intPtr(65535)},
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
				{Key: "rtspAddress", Label: "RTSP 监听", Type: "text", Group: "协议地址", Default: ":8554"},
				{Key: "rtmpAddress", Label: "RTMP 监听", Type: "text", Group: "协议地址", Default: ":1935"},
				{Key: "hlsAddress", Label: "HLS 监听", Type: "text", Group: "协议地址", Default: ":8888"},
				{Key: "webrtcAddress", Label: "WebRTC 监听", Type: "text", Group: "协议地址", Default: ":8889"},
				{Key: "srtAddress", Label: "SRT 监听", Type: "text", Group: "协议地址", Default: ":8890"},
				{Key: "api", Label: "启用 API", Type: "enum", Group: "管理接口", Default: "false", Options: []string{"false", "true"}, OptionLabels: []string{"关闭", "开启"}},
				{Key: "apiAddress", Label: "API 监听", Type: "text", Group: "管理接口", Default: ":9997"},
				{Key: "metrics", Label: "启用指标", Type: "enum", Group: "管理接口", Default: "false", Options: []string{"false", "true"}, OptionLabels: []string{"关闭", "开启"}},
				{Key: "metricsAddress", Label: "指标监听", Type: "text", Group: "管理接口", Default: ":9998"},
			},
		},
	}
}
