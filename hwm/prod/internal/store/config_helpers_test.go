package store

import (
	"os"
	"strings"
	"testing"
)

func TestServiceProfilesServiceNamesAndCoverage(t *testing.T) {
	profiles := ServiceProfiles()
	byID := map[string]ServiceProfile{}
	for _, p := range profiles {
		byID[p.ID] = p
	}
	vision, ok := byID["vision"]
	if !ok {
		t.Fatal("missing vision profile")
	}
	if vision.Service != "vision" {
		t.Fatalf("vision profile service should be vision, got %q", vision.Service)
	}
	if strings.Contains(vision.Note, "vision_service") {
		t.Fatalf("vision note should reference vision.service, got %q", vision.Note)
	}
	for _, id := range []string{"srt-relay", "mavlink-router", "mediamtx", "vision-unit", "logrotate-vision", "vision-calib", "hwm-agent-unit", "hwm-agent-env"} {
		if _, ok := byID[id]; !ok {
			t.Fatalf("missing profile %s", id)
		}
	}
	if !byID["vision-unit"].AdminOnly {
		t.Fatal("systemd unit profile should be admin-only")
	}
	if !byID["hwm-agent-env"].ReadOnly {
		t.Fatal("hwm-agent env profile should be read-only")
	}
	// 关联字段元数据必须存在
	hasLink := false
	for _, f := range vision.Fields {
		if f.Key == "UAV_A_PORT" && f.LinkProfile == "srt-relay" && f.LinkKey == "SRT_SRC_PORT" {
			hasLink = true
		}
	}
	if !hasLink {
		t.Fatal("vision.UAV_A_PORT should link to srt-relay.SRT_SRC_PORT")
	}
	if ProfileByPath("/etc/default/srt-relay") == nil || ProfileByPath("/etc/default/srt-relay/") == nil {
		t.Fatal("ProfileByPath should normalize trailing slash")
	}
}

func TestExternalServiceProfilesFile(t *testing.T) {
	dir := t.TempDir()
	file := dir + "/profiles.json"
	data := `[{"id":"custom","service":"custom","name":"自定义模板","path":"/etc/custom.conf","format":"env","fields":[{"key":"A","label":"A","type":"text","group":"基础"}]}]`
	if err := os.WriteFile(file, []byte(data), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("HWM_SERVICE_PROFILES_FILE", file)
	list := ServiceProfiles()
	if len(list) != 1 || list[0].ID != "custom" || list[0].Path != "/etc/custom.conf" {
		t.Fatalf("external profiles not loaded: %+v", list)
	}
	if ProfileByID("vision") != nil {
		t.Fatal("external profiles should replace builtin list")
	}
	// 非法 JSON 时回退内置档案
	if err := os.WriteFile(file, []byte("{bad"), 0o600); err != nil {
		t.Fatal(err)
	}
	if len(ServiceProfiles()) < 4 {
		t.Fatal("invalid external file should fall back to builtin profiles")
	}
}

func TestDangerousAndSystemdPaths(t *testing.T) {
	for _, p := range []string{
		"/etc/systemd/system/vision.service",
		"/etc/systemd/system/vision.service.d/override.conf",
		"/etc/sudoers.d/ops",
		"/etc/cron.d/backdoor",
		"/root/.ssh/authorized_keys",
	} {
		if !IsDangerousConfigPath(p) {
			t.Fatalf("%s should be dangerous", p)
		}
	}
	for _, p := range []string{
		"/etc/default/vision",
		"/etc/mavlink-router/main.conf",
		"/home/zf/mediamtx.yml",
		"/etc/systemd/systemd-backup/x",
	} {
		if IsDangerousConfigPath(p) {
			t.Fatalf("%s should not be dangerous", p)
		}
	}
	if !IsSystemdUnitPath("/etc/systemd/system/vision.service") {
		t.Fatal("unit path should be detected")
	}
	if IsSystemdUnitPath("/etc/default/vision") {
		t.Fatal("env file should not be a systemd unit path")
	}
}

func TestParseConfigValuesAndLinkWarnings(t *testing.T) {
	env := parseConfigValues("# c\nUAV_A_GROUP=239.255.42.22\nUAV_A_PORT=57008\nUAV_CTRL_ALLOW=\"192.168.1.0/24\"\n", "env")
	if env["UAV_A_GROUP"] != "239.255.42.22" || env["UAV_A_PORT"] != "57008" || env["UAV_CTRL_ALLOW"] != "192.168.1.0/24" {
		t.Fatalf("unexpected env parse: %v", env)
	}
	ini := parseConfigValues("[UdpEndpoint gcs-radio]\nPort=14550\n", "ini")
	if ini["UdpEndpoint gcs-radio.Port"] != "14550" {
		t.Fatalf("unexpected ini parse: %v", ini)
	}
	yaml := parseConfigValues("logLevel: info\nsrtAddress: :8890\npaths:\n  all_others:\n", "yaml")
	if yaml["srtAddress"] != ":8890" || yaml["logLevel"] != "info" {
		t.Fatalf("unexpected yaml parse: %v", yaml)
	}
	if extractPort("srt://127.0.0.1:8890?streamid=x") != "8890" || extractPort(":8890") != "8890" ||
		extractPort("0.0.0.0:8554") != "8554" || extractPort("no-port") != "" {
		t.Fatalf("extractPort mismatch")
	}
	if !linkValuesEqual("57008", "57008") || linkValuesEqual("57008", "57009") {
		t.Fatal("linkValuesEqual mismatch")
	}
}
