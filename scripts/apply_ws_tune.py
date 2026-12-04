#!/usr/bin/env python3
# PATCH13: otimizações seguras do caminho WS (BHTTP) herdadas do BHP.
# Aplicado no wsproxy.go GERADO (apos build_unified).
import os, sys

def apply(dst):
    ws = os.path.join(dst, 'internal/wsproxy/wsproxy.go')
    s = open(ws, encoding='utf-8').read()
    if 'wsBufPool8K' in s:
        print('  ja aplicado:', ws)
        return 0

    def rep(src, old, new, label):
        if new in src and old not in src:
            return src
        if old not in src:
            raise SystemExit('ERRO ws-bhttp-tune [%s]: padrao nao encontrado' % label)
        return src.replace(old, new, 1)

    s = rep(s,
        "import (\n\t\"bytes\"\n\t\"crypto/rand\"\n\t\"crypto/sha1\"\n\t\"encoding/base64\"\n\t\"encoding/hex\"\n\t\"fmt\"\n\t\"log\"\n\t\"net\"\n\t\"strconv\"\n\t\"strings\"\n\t\"sync\"\n\t\"syscall\"\n\t\"time\"\n)",
        """import (
	"bytes"
	"crypto/rand"
	"crypto/sha1"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"log"
	"net"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)""",
        'imports')

    s = rep(s,
        "type State uint8",
        """var (
	wsBufPool8K  = sync.Pool{New: func() any { b := make([]byte, 8192); return &b }}
	wsBufPool32K = sync.Pool{New: func() any { b := make([]byte, 32768); return &b }}
)

func getBuf8K() *[]byte   { return wsBufPool8K.Get().(*[]byte) }
func putBuf8K(p *[]byte)  { if p != nil { wsBufPool8K.Put(p) } }
func getBuf32K() *[]byte  { return wsBufPool32K.Get().(*[]byte) }
func putBuf32K(p *[]byte) { if p != nil { wsBufPool32K.Put(p) } }

func tcpRTT(c net.Conn) time.Duration {
	tcp, ok := c.(*net.TCPConn)
	if !ok {
		return 0
	}
	raw, err := tcp.SyscallConn()
	if err != nil {
		return 0
	}
	var rtt time.Duration
	var gerr error
	_ = raw.Control(func(fd uintptr) {
		info, err := unix.GetsockoptTCPInfo(int(fd), unix.IPPROTO_TCP, unix.TCP_INFO)
		gerr = err
		if err == nil && info != nil && info.Rtt > 0 {
			rtt = time.Duration(info.Rtt) * time.Microsecond
		}
	})
	if gerr != nil {
		return 0
	}
	return rtt
}

func firstReadGrace(c net.Conn) time.Duration {
	grace := 200 * time.Millisecond
	if rtt := tcpRTT(c); rtt > 0 {
		if g := 3 * rtt; g > grace {
			grace = g
		}
	}
	if grace > 1200*time.Millisecond {
		grace = 1200 * time.Millisecond
	}
	return grace
}

type State uint8""",
        'pool+helpers')

    s = rep(s,
        """func setSockOpts(c net.Conn, keepalive bool) {
	tcp, ok := c.(*net.TCPConn)
	if !ok {
		return
	}
	tcp.SetNoDelay(true)""",
        """func setSockOpts(c net.Conn, keepalive bool) {
	tcp, ok := c.(*net.TCPConn)
	if !ok {
		return
	}
	tcp.SetNoDelay(true)
	_ = tcp.SetReadBuffer(256 * 1024)
	_ = tcp.SetWriteBuffer(256 * 1024)""",
        'sockbufs')

    s = rep(s,
        """\tsetSockOpts(c, cfg.Keepalive)

\tbuf := make([]byte, 8192)
\tvar n int
\tvar err error
\tif cfg.Silent {
\t\t// Cliente silencioso: 101 completo (Upgrade/Connection), equivalente
\t\t// ao send_ws_101("") do proxy C. Clients WebSocket estritos rejeitam
\t\t// a resposta sem headers e abortam logo apos a status line 101 OK.
\t\tp.sendWS101("")
\t\tp.sent101 = true
\t\tp.silent101 = true
\t\tp.state = stWSMagic
\t\tp.armMagicTimer()
\t} else {
\t\tc.SetReadDeadline(time.Now().Add(50 * time.Millisecond))
\t\tn, err = c.Read(buf)""",
        """\tsetSockOpts(c, cfg.Keepalive)

\tbp := getBuf8K()
\tdefer putBuf8K(bp)
\tbuf := *bp
\tvar n int
\tvar err error
\tif cfg.Silent {
\t\t// Cliente silencioso: 101 completo (Upgrade/Connection), equivalente
\t\t// ao send_ws_101("") do proxy C. Clients WebSocket estritos rejeitam
\t\t// a resposta sem headers e abortam logo apos a status line 101 OK.
\t\tp.sendWS101("")
\t\tp.sent101 = true
\t\tp.silent101 = true
\t\tp.state = stWSMagic
\t\tp.armMagicTimer()
\t} else {
\t\tc.SetReadDeadline(time.Now().Add(firstReadGrace(c)))
\t\tn, err = c.Read(buf)""",
        'handleConn read')

    s = rep(s,
        """\t\t\t} else {
\t\t\t\tp.clientBuf = append(p.clientBuf, buf[:n]...)
\t\t\t\tif !p.processPreRelay() {
\t\t\t\t\treturn
\t\t\t\t}
\t\t\t}""",
        """\t\t\t} else {
\t\t\t\tp.clientBuf = append(p.clientBuf, buf[:n]...)
\t\t\t\tif len(p.clientBuf) > 64*1024 {
\t\t\t\t\treturn
\t\t\t\t}
\t\t\t\tif !p.processPreRelay() {
\t\t\t\t\treturn
\t\t\t\t}
\t\t\t}""",
        'clientBuf cap')

    s = rep(s,
        """func (p *proxyConn) remoteLoop() {
\tdefer p.close()
\tbuf := make([]byte, 32768)
\tfor {
\t\tn, err := p.rmt.Read(buf)""",
        """func (p *proxyConn) remoteLoop() {
\tdefer p.close()
\tbp := getBuf32K()
\tdefer putBuf32K(bp)
\tbuf := *bp
\tfor {
\t\tn, err := p.rmt.Read(buf)""",
        'remoteLoop pool')

    open(ws, 'w', encoding='utf-8', newline='\n').write(s)
    print('  patch ws-bhttp-tune aplicado:', ws)
    return 0

if __name__ == '__main__':
    dst = sys.argv[1] if len(sys.argv) > 1 else '/tmp/vpnfull/src/vpnproxy'
    raise SystemExit(apply(dst))
