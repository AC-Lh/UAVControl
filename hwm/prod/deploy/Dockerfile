FROM golang:1.26-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags "-s -w" -o /out/hwm-server ./cmd/hwm-server

FROM alpine:3.20
RUN apk add --no-cache ca-certificates tzdata wget && adduser -D -H -u 10001 hwm \
    && mkdir -p /data /var/log/hwm && chown -R hwm:hwm /data /var/log/hwm
COPY --from=build /out/hwm-server /usr/local/bin/hwm-server
USER hwm
# SQLite 单文件默认放 /data/hwm.db；管理口在容器内绑定 0.0.0.0 时由 compose 注入 HWM_MGMT_TOKEN。
ENV HWM_DATABASE_URL=/data/hwm.db HWM_MGMT_PORT=18444 HWM_PORT=18443
EXPOSE 18443 18444
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD sh -c 'if [ -n "$HWM_TLS_CERT" ]; then wget -qO- --no-check-certificate "https://127.0.0.1:${HWM_MGMT_PORT:-18444}/healthz"; else wget -qO- "http://127.0.0.1:${HWM_MGMT_PORT:-18444}/healthz"; fi || exit 1'
ENTRYPOINT ["/usr/local/bin/hwm-server"]
