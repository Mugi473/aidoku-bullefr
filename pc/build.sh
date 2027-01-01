#!/bin/bash
# Version PC
set -e; cd "$(dirname "$0")"; bash dist.sh
go build -o yomibulle-linux . ; GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags "-s -w -H windowsgui" -o Yomibulle.exe .
ls -la yomibulle-linux Yomibulle.exe
