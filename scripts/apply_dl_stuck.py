#!/usr/bin/env python3
"""PATCH11: reset de download preso (commit 848f7d1) no pipeline.

O commit 848f7d1 alterou apenas src/vpnproxy/main.go (gerado); este patch
torna a mudanca reproduzivel a partir de src/bhttpssh/main.go.
"""
import io
import sys


def apply(path):
    with io.open(path, 'r', encoding='utf-8') as f:
        src = f.read()
    if 'dlStuck' in src:
        print('PATCH11 ja aplicado:', path)
        return

    def rep(old, new, tag):
        nonlocal src
        if old not in src:
            raise SystemExit('PATCH11 failed: %s' % tag)
        src = src.replace(old, new, 1)

    rep(
        '\t\tvar stale, gapStuck, dlFrozen []*Session\n',
        '\t\tvar stale, gapStuck, dlFrozen, dlStuck []*Session\n',
        'declare-dlStuck')

    rep(
        '\t\t\t\tdlFrozen = append(dlFrozen, s)\n'
        '\t\t\t}\n'
        '\t\t\tif !s.dead && len(s.served) > 0 && len(s.dlBuf) > 0 {\n',
        '\t\t\t\tdlFrozen = append(dlFrozen, s)\n'
        '\t\t\t}\n'
        '\n'
        '\t\t\t// cleanup estilo dtproto (client_inactive_timeout=120s): o app\n'
        '\t\t\t// continua mandando ACK/upload com o download ja morto, entao\n'
        '\t\t\t// lastAct e lastUpWrite ficam "recentes" e os detectores acima\n'
        '\t\t\t// nunca disparam. Aqui o upload é ignorado de proposito: 120s\n'
        '\t\t\t// sem nenhum byte real de download + buffer preso grande =\n'
        '\t\t\t// sessao presa. Faz reset limpo (reancora o banner).\n'
        '\t\t\tif !s.dead && s.everData && !s.lastDLAdvance.IsZero() &&\n'
        '\t\t\t\ttime.Since(s.lastDLAdvance) >= *flagIdle &&\n'
        '\t\t\t\tlen(s.dlBuf) >= 32<<20 {\n'
        '\t\t\t\tdlStuck = append(dlStuck, s)\n'
        '\t\t\t}\n'
        '\t\t\tif !s.dead && len(s.served) > 0 && len(s.dlBuf) > 0 {\n',
        'collect-dlStuck')

    rep(
        '\t\t\tlog.Printf("sessao %x: CONGELAMENTO de download (obs=%d empty=%d dlBuf=%dKB parado ha %.0fs) -> reset p/ reconexao limpa",\n'
        '\t\t\t\ts.key[:4], s.dlObsoleteCnt, s.dlEmptyHits, len(s.dlBuf)/1024, time.Since(s.lastDLAdvance).Seconds())\n'
        '\t\t\ts.resetLocked()\n'
        '\t\t\ts.mu.Unlock()\n'
        '\t\t}\n'
        '\n'
        '\t\t// limpeza de dlBuf:',
        '\t\t\tlog.Printf("sessao %x: CONGELAMENTO de download (obs=%d empty=%d dlBuf=%dKB parado ha %.0fs) -> reset p/ reconexao limpa",\n'
        '\t\t\t\ts.key[:4], s.dlObsoleteCnt, s.dlEmptyHits, len(s.dlBuf)/1024, time.Since(s.lastDLAdvance).Seconds())\n'
        '\t\t\ts.resetLocked()\n'
        '\t\t\ts.mu.Unlock()\n'
        '\t\t}\n'
        '\n'
        '\t\tfor _, s := range dlStuck {\n'
        '\t\t\ts.mu.Lock()\n'
        '\t\t\tstuckFor := time.Since(s.lastDLAdvance).Seconds()\n'
        '\t\t\tbufKB := len(s.dlBuf) / 1024\n'
        '\t\t\tempty := s.dlEmptyHits\n'
        '\t\t\tlog.Printf("sessao %x: DOWNLOAD PRESO ha %.0fs (dlBuf=%dKB empty=%d) -> reset p/ reconexao limpa",\n'
        '\t\t\t\ts.key[:4], stuckFor, bufKB, empty)\n'
        '\t\t\ts.resetLocked()\n'
        '\t\t\ts.mu.Unlock()\n'
        '\t\t}\n'
        '\n'
        '\t\t// limpeza de dlBuf:',
        'reset-dlStuck')

    with io.open(path, 'w', encoding='utf-8') as f:
        f.write(src)
    print('PATCH11 download-preso aplicado:', path)


if __name__ == '__main__':
    apply(sys.argv[1] if len(sys.argv) > 1 else '/tmp/vpnfull/src/vpnproxy/main.go')
