package store

import (
	"strings"
	"testing"
)

func TestValidatePolicyDownlinkVideoData(t *testing.T) {
	cfg := DeepMerge(DefaultPolicy, nil)
	if err := ValidatePolicy(cfg); err != nil {
		t.Fatalf("default policy invalid: %v", err)
	}
	bad := DeepMerge(DefaultPolicy, map[string]any{"downlink": map[string]any{"video": map[string]any{"protocol": "srt"}}})
	if err := ValidatePolicy(bad); err == nil || !strings.Contains(err.Error(), "protocol") {
		t.Fatalf("expected protocol error, got %v", err)
	}
	bad = DeepMerge(DefaultPolicy, map[string]any{"downlink": map[string]any{"data": map[string]any{"port": float64(70000)}}})
	if err := ValidatePolicy(bad); err == nil || !strings.Contains(err.Error(), "port") {
		t.Fatalf("expected port error, got %v", err)
	}
	bad = DeepMerge(DefaultPolicy, map[string]any{"downlink": map[string]any{"video": map[string]any{"start_command": strings.Repeat("x", 513)}}})
	if err := ValidatePolicy(bad); err == nil || !strings.Contains(err.Error(), "start_command") {
		t.Fatalf("expected start_command length error, got %v", err)
	}
	bad = DeepMerge(DefaultPolicy, map[string]any{"downlink": map[string]any{"data": map[string]any{"bogus": 1}}})
	if err := ValidatePolicy(bad); err == nil || !strings.Contains(err.Error(), "bogus") {
		t.Fatalf("expected unknown key error, got %v", err)
	}
}

func TestDownlinkCommands(t *testing.T) {
	cfg := DeepMerge(DefaultPolicy, nil)
	cmds := DownlinkCommands(cfg)
	video := cmds["video"].(map[string]any)
	start := video["start"].(string)
	if !strings.Contains(start, "hwm-downlink video start") ||
		!strings.Contains(start, "--port 5600") ||
		!strings.Contains(start, "--fps 30") {
		t.Fatalf("unexpected video start: %v", start)
	}
	data := cmds["data"].(map[string]any)
	dataStart := data["start"].(string)
	if !strings.Contains(dataStart, "hwm-downlink data start") ||
		!strings.Contains(dataStart, "--port 5700") ||
		!strings.Contains(dataStart, "--interval 1000") {
		t.Fatalf("unexpected data start: %v", dataStart)
	}
	custom := DeepMerge(DefaultPolicy, map[string]any{"downlink": map[string]any{
		"video": map[string]any{"start_command": "/opt/uav/start_video.sh"},
		"data":  map[string]any{"stop_command": "/opt/uav/stop_data.sh"},
	}})
	cmds = DownlinkCommands(custom)
	if cmds["video"].(map[string]any)["start"].(string) != "/opt/uav/start_video.sh" {
		t.Fatalf("custom video start not used: %v", cmds["video"])
	}
	if cmds["data"].(map[string]any)["stop"].(string) != "/opt/uav/stop_data.sh" {
		t.Fatalf("custom data stop not used: %v", cmds["data"])
	}
}
