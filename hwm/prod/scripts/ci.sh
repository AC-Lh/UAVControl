#!/usr/bin/env bash
set -euo pipefail
# 本地/CI 通用检查脚本（Linux）。Go 测试使用临时 SQLite 库，无需外部数据库服务。
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
go vet ./...
go test ./... -count=1
# 需求收敛：管理端仅纳管 Windows 主机，Agent 只交付 Windows amd64 版本
CGO_ENABLED=0 GOOS=linux   GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o bin/hwm-server-linux-amd64 ./cmd/hwm-server
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o bin/hwm-agent-windows-amd64.exe ./cmd/hwm-agent
echo "CI checks passed"
