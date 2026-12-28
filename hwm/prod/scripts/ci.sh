#!/usr/bin/env bash
set -euo pipefail
# 本地/CI 通用检查脚本（Linux）。Go 测试使用临时 SQLite 库，无需外部数据库服务。
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
go vet ./...
go test ./... -count=1
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o bin/hwm-server-linux-amd64 ./cmd/hwm-server
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags "-s -w" -o bin/hwm-agent-linux-arm64 ./cmd/hwm-agent
CGO_ENABLED=0 GOOS=linux GOARCH=arm   go build -trimpath -ldflags "-s -w" -o bin/hwm-agent-linux-armv7 ./cmd/hwm-agent
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o bin/hwm-downlink-linux-amd64 ./cmd/hwm-downlink
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags "-s -w" -o bin/hwm-downlink-linux-arm64 ./cmd/hwm-downlink
echo "CI checks passed"
