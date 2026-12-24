FROM golang:1.24-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags "-s -w" -o /out/hwm-server ./cmd/hwm-server

FROM alpine:3.20
RUN apk add --no-cache ca-certificates tzdata wget && adduser -D -H -u 10001 hwm
COPY --from=build /out/hwm-server /usr/local/bin/hwm-server
USER hwm
EXPOSE 18443
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD sh -c 'if [ -n "$HWM_TLS_CERT" ]; then wget -qO- --no-check-certificate https://127.0.0.1:18443/healthz; else wget -qO- http://127.0.0.1:18443/healthz; fi || exit 1'
ENTRYPOINT ["/usr/local/bin/hwm-server"]
