#!/usr/bin/env python3
"""Sniff adaptativo + protecao das lanes BHP pre-abertas.

Problema confirmado com captura passiva em producao (134:80):
  - o cliente BHP abre varias conexoes e algumas ficam ociosas ~10s antes do
    primeiro frame (download/upload). O servidor, no modo --silent-ws,
    respondia HTTP/1.1 101 apos 200ms e a lane era perdida ("invalid BHP
    response length"). Na captura, 72 de 92 respostas 101 eram seguidas por
    um frame BHP; nenhum cliente enviou GET depois do 101.
  - frames BHP fragmentados (1o byte 0..5) tambem podiam ser mandados ao WS.

Correcao:
  1) espera pelo 1o byte adaptativa ao RTT (TCP_INFO), com piso/teto;
  2) assim que QUALQUER frame BHP e lido de um IP, marca o IP por 1h;
     conexoes silenciosas desse IP NUNCA recebem 101 antecipado: entram no
     motor BHP e esperam o frame (lane pre-aberta continua valida);
  3) IPs sem historico BHP mantem o fallback 101 (clientes server-first),
     porem com a janela adaptativa;
  4) 1o byte 0..frameResume nunca vai para o wsproxy, mesmo fragmentado.

Aplicado depois de apply_sniff_wait.py.
"""
import sys

OLD_FLAG = (
    '\tflagSilentWS = flag.Bool("silent-ws", false, "conexao sem dados iniciais recebe 101 (como o C) em vez de virar BHTTP")\n'
)
NEW_FLAG = OLD_FLAG + (
    '\tflagSniffGraceMS = flag.Int("sniff-grace-ms", 0, "forca a janela de sniff em ms (0 = adaptativo por RTT)")\n'
)

OLD_IMPORT = '\t"github.com/quic-go/quic-go"\n)'
NEW_IMPORT = '\t"github.com/quic-go/quic-go"\n\t"golang.org/x/sys/unix"\n)'

OLD_SNIFF = (
    '\t\tsniffWait := 200 * time.Millisecond\n'
    '\t\tif *flagSilentWS {\n'
    '\t\t\t// App BHTTP reporta rtt=81ms: com 50ms o 1o frame chegava depois\n'
    '\t\t\t// do 101 e o stream SSH era corrompido na autenticacao.\n'
    '\t\t\tsniffWait = 200 * time.Millisecond\n'
    '\t\t}\n'
    '\t\tc.SetReadDeadline(time.Now().Add(sniffWait))\n'
)
NEW_SNIFF = (
    '\t\tsniffWait := 200 * time.Millisecond\n'
    '\t\tif *flagSilentWS {\n'
    '\t\t\t// Em 4G/CGNAT o 1o frame BHP pode chegar bem depois do accept.\n'
    '\t\t\t// Janela adaptativa ao RTT medido (TCP_INFO), com piso e teto.\n'
    '\t\t\t// 200ms fixos faziam o servidor mandar 101 e o cliente falhar\n'
    '\t\t\t// com "invalid BHP response length".\n'
    '\t\t\tsniffWait = sniffGrace(c)\n'
    '\t\t}\n'
    '\t\tif *flagSniffGraceMS > 0 {\n'
    '\t\t\tsniffWait = time.Duration(*flagSniffGraceMS) * time.Millisecond\n'
    '\t\t}\n'
    '\t\tc.SetReadDeadline(time.Now().Add(sniffWait))\n'
)

OLD_FRAG = (
    '\t\t\t\tif *flagSilentWS {\n'
    '\t\t\t\t\tlog.Printf("CONN %s: frame fragmentado %dB no modo silent-ws -> WS", c.RemoteAddr(), len(pfx))\n'
    '\t\t\t\t\trouteWS(c, pfx)\n'
    '\t\t\t\t\treturn\n'
    '\t\t\t\t}\n'
    '\t\t\t\tc = &prefixConn{Conn: c, prefix: pfx}\n'
)
NEW_FRAG = (
    '\t\t\t\t// 1o byte 0..frameResume = frame BHP (probe/upload/download/\n'
    '\t\t\t\t// ack/resume). Mesmo com o cabecalho incompleto, NAO mandar\n'
    '\t\t\t\t// para WS: marca o IP e deixa o loop BHP ler o resto.\n'
    '\t\t\t\tmarkBHP(peerIP(c.RemoteAddr()))\n'
    '\t\t\t\tthrottledLog(fmt.Sprintf("sniff-frag-%d", pfx[0]),\n'
    '\t\t\t\t\t"CONN %s: frame BHP fragmentado %dB, segue BHP", c.RemoteAddr(), len(pfx))\n'
    '\t\t\t\tc = &prefixConn{Conn: c, prefix: pfx}\n'
)

OLD_OK = (
    '\t\t\t\tthrottledLog(fmt.Sprintf("sniff-%d", hdr[0]), "CONN %s: sniff OK %dB, type=%d", c.RemoteAddr(), len(hdr), hdr[0])\n'
    '\t\t\t\tc = &prefixConn{Conn: c, prefix: append([]byte(nil), hdr...)}\n'
)
NEW_OK = (
    '\t\t\t\tmarkBHP(peerIP(c.RemoteAddr()))\n'
    '\t\t\t\tthrottledLog(fmt.Sprintf("sniff-%d", hdr[0]), "CONN %s: sniff OK %dB, type=%d", c.RemoteAddr(), len(hdr), hdr[0])\n'
    '\t\t\t\tc = &prefixConn{Conn: c, prefix: append([]byte(nil), hdr...)}\n'
)

OLD_ZERO = (
    '\t\t} else {\n'
    '\t\t\tif *flagSilentWS {\n'
    '\t\t\t\t// Comportamento do proxy C na 8080: o app abre a TCP e espera\n'
    '\t\t\t\t// o 101. No 4G/CGNAT o 1o pacote pode demorar; sem isso a\n'
    '\t\t\t\t// conexao cairia no motor BHTTP e nunca responderia.\n'
    '\t\t\t\tlog.Printf("CONN %s: sniff nil no modo silent-ws -> 101 imediato", c.RemoteAddr())\n'
    '\t\t\t\trouteWS(c, nil)\n'
    '\t\t\t\treturn\n'
    '\t\t\t}\n'
    '\t\t\t// timeout sem dados — assume BHTTP\n'
    '\t\t\tlog.Printf("CONN %s: sniff nil (timeout sem dados), assume BHTTP", c.RemoteAddr())\n'
    '\t\t}\n'
)
NEW_ZERO = (
    '\t\t} else {\n'
    '\t\t\tne, isTimeout := err.(net.Error)\n'
    '\t\t\tif *flagSilentWS && isTimeout && ne.Timeout() {\n'
    '\t\t\t\t// Lane pre-aberta de um cliente BHP fica ociosa por varios\n'
    '\t\t\t\t// segundos antes do 1o frame. NUNCA mandar 101 para um IP\n'
    '\t\t\t\t// que ja falou BHP: segue para o loop BHP e espera o frame.\n'
    '\t\t\t\tif isBHPIP(peerIP(c.RemoteAddr())) {\n'
    '\t\t\t\t\tlog.Printf("CONN %s: sniff nil, IP com BHP recente -> aguarda frame BHP", c.RemoteAddr())\n'
    '\t\t\t\t} else {\n'
    '\t\t\t\t\t// Cliente realmente silencioso: comportamento do proxy C\n'
    '\t\t\t\t\t// na 8080, envia o 101 (janela adaptativa).\n'
    '\t\t\t\t\tlog.Printf("CONN %s: sniff nil no modo silent-ws -> 101 (espera %v)", c.RemoteAddr(), sniffWait)\n'
    '\t\t\t\t\trouteWS(c, nil)\n'
    '\t\t\t\t\treturn\n'
    '\t\t\t\t}\n'
    '\t\t\t} else {\n'
    '\t\t\t\t// timeout/erro sem dados — assume BHTTP (o loop abaixo decide)\n'
    '\t\t\t\tlog.Printf("CONN %s: sniff nil (%v), assume BHTTP", c.RemoteAddr(), err)\n'
    '\t\t\t}\n'
    '\t\t}\n'
)

OLD_SESS = (
    '\t\tif sess == nil {\n'
    '\t\t\tra := c.RemoteAddr().String()\n'
    '\t\t\tif h, _, err := net.SplitHostPort(ra); err == nil {\n'
    '\t\t\t\tra = h\n'
    '\t\t\t}\n'
    '\t\t\tsess = getOrCreateSession(key, dest, ra)\n'
    '\t\t\tsessForDrop = sess\n'
    '\t\t}\n'
)
NEW_SESS = (
    '\t\tif sess == nil {\n'
    '\t\t\tra := c.RemoteAddr().String()\n'
    '\t\t\tif h, _, err := net.SplitHostPort(ra); err == nil {\n'
    '\t\t\t\tra = h\n'
    '\t\t\t}\n'
    '\t\t\tmarkBHP(ra)\n'
    '\t\t\tsess = getOrCreateSession(key, dest, ra)\n'
    '\t\t\tsessForDrop = sess\n'
    '\t\t}\n'
)

HELPER = '''
// peerIP extrai o IP do peer sem a porta.
func peerIP(a net.Addr) string {
\tif a == nil {
\t\treturn ""
\t}
\ts := a.String()
\tif h, _, err := net.SplitHostPort(s); err == nil {
\t\treturn h
\t}
\treturn s
}

// BHP recente por IP: uma lane pre-aberta pode ficar ociosa por varios
// segundos antes do 1o frame. Se o IP ja falou BHP, nao podemos responder
// 101 (o cliente interpretaria o HTTP como resposta BHP). TTL conservador.
const bhpIPTTL = time.Hour

var (
\tbhpIPMu   sync.Mutex
\tbhpIPLast = make(map[string]time.Time)
)

func markBHP(ip string) {
\tif ip == "" {
\t\treturn
\t}
\tnow := time.Now()
\tbhpIPMu.Lock()
\tbhpIPLast[ip] = now
\tif len(bhpIPLast) > 4096 {
\t\tcut := now.Add(-bhpIPTTL)
\t\tfor k, t := range bhpIPLast {
\t\t\tif t.Before(cut) {
\t\t\t\tdelete(bhpIPLast, k)
\t\t\t}
\t\t}
\t}
\tbhpIPMu.Unlock()
}

func isBHPIP(ip string) bool {
\tif ip == "" {
\t\treturn false
\t}
\tbhpIPMu.Lock()
\tt, ok := bhpIPLast[ip]
\tbhpIPMu.Unlock()
\treturn ok && time.Since(t) < bhpIPTTL
}

// tcpRTT estima o RTT da conexao via TCP_INFO (Linux). Retorna 0 quando
// indisponivel (socket nao-TCP, QUIC, ou sistema sem TCP_INFO).
func tcpRTT(c net.Conn) time.Duration {
\ttcp, ok := c.(*net.TCPConn)
\tif !ok {
\t\treturn 0
\t}
\traw, err := tcp.SyscallConn()
\tif err != nil {
\t\treturn 0
\t}
\tvar rtt time.Duration
\tvar gerr error
\tif cerr := raw.Control(func(fd uintptr) {
\t\tvar info *unix.TCPInfo
\t\tinfo, gerr = unix.GetsockoptTCPInfo(int(fd), unix.IPPROTO_TCP, unix.TCP_INFO)
\t\tif gerr == nil && info != nil && info.Rtt > 0 {
\t\t\trtt = time.Duration(info.Rtt) * time.Microsecond
\t\t}
\t}); cerr != nil || gerr != nil {
\t\treturn 0
\t}
\treturn rtt
}

// sniffGrace calcula a janela de espera pelo 1o byte antes de decidir entre
// BHP e o caminho silencioso (101). Em 4G/CGNAT o primeiro frame BHP pode
// chegar bem depois do accept; um valor fixo de 200ms fazia o servidor
// responder 101 e o cliente falhar com "invalid BHP response length".
// Escala com o RTT medido, com piso (jitter do app) e teto (orcamento de
// dial do app ~3s, que tambem inclui TCP+WS+SSH).
func sniffGrace(c net.Conn) time.Duration {
\trtt := tcpRTT(c)
\tgrace := 1200 * time.Millisecond // piso
\tif rtt > 0 {
\t\tif g := 3 * rtt; g > grace {
\t\t\tgrace = g
\t\t}
\t}
\tif grace > 3000*time.Millisecond {
\t\tgrace = 3000 * time.Millisecond // teto
\t}
\tif *flagVerbose {
\t\tvlog("sniff grace=%v rtt=%v", grace, rtt)
\t}
\treturn grace
}

'''

ANCHOR = 'func handleConn(c net.Conn, dest string, fallback string) {'


def rep(src, old, new, label):
    if new in src and old not in src:
        return src
    if old not in src:
        raise SystemExit('ERRO sniff-adaptive [%s]: padrao nao encontrado' % label)
    return src.replace(old, new, 1)


def apply(path):
    with open(path, 'r', encoding='utf-8') as fh:
        s = fh.read()
    if 'func sniffGrace(' in s and 'flagSniffGraceMS' in s:
        print('  ja aplicado:', path)
        return 0
    s = rep(s, OLD_IMPORT, NEW_IMPORT, 'import')
    s = rep(s, OLD_FLAG, NEW_FLAG, 'flag')
    s = rep(s, ANCHOR, HELPER.lstrip('\n') + ANCHOR, 'helper')
    s = rep(s, OLD_SNIFF, NEW_SNIFF, 'sniffWait')
    s = rep(s, OLD_FRAG, NEW_FRAG, 'fragmentado')
    s = rep(s, OLD_OK, NEW_OK, 'sniff-ok')
    s = rep(s, OLD_ZERO, NEW_ZERO, 'zero-byte')
    s = rep(s, OLD_SESS, NEW_SESS, 'sess-mark')
    with open(path, 'w', encoding='utf-8') as fh:
        fh.write(s)
    print('  patch adaptive aplicado:', path)
    return 0


if __name__ == '__main__':
    rc = 0
    for p in sys.argv[1:]:
        rc |= apply(p)
    sys.exit(rc)
