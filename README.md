# vpnmanager

Painel VPN + proxy CloudJF (WebSocket), BHTTP, TLS/SSL e SSH XHTTP.

## Instalação / Atualização

[**Baixar o instalador mais recente**](https://raw.githubusercontent.com/jeanfraga95/vpnmanager/main/install.sh)

Para instalar ou atualizar uma VPS já existente em um único passo:

```bash
curl -fsSL https://raw.githubusercontent.com/jeanfraga95/vpnmanager/main/install.sh -o /root/install.sh
bash /root/install.sh
```

O `install.sh` baixa automaticamente o repositório completo (módulos, binários
e units) quando executado sozinho e pode ser rodado sobre uma instalação
existente para atualizar. Para testar outra branch:

```bash
VPNMANAGER_BRANCH=nome-da-branch bash /root/install.sh
```

## SlowDNS HC multi-tipo

O menu SlowDNS usa o pacote HC-only fornecido em 20/12/2026. Em instalações
existentes, selecione **4) Atualizar para SlowDNS HC (mantém chaves)**.
O domínio, destino SSH e par de chaves são preservados. Novas instalações e
reconfigurações também usam esse backend. No HTTP Custom atualizado, selecione
**Automatic** ou TXT, NULL, ST, FT, RX ou VX. Segundo o fornecedor, usuários da
build 934 precisam atualizar o app; não há garantia de compatibilidade com
clientes dnstt genéricos.

O executável incluído é Linux AMD64: execução nativa em x86_64 e emulação
com `qemu-user-static` em ARM64, com custo adicional de CPU. O módulo valida
SHA-256 e testa a inicialização antes da troca. Backups ficam em
`/root/vpnmanager_backups/slowdns-hc.*`; falhas na ativação restauram a instalação
anterior. O serviço mantém UDP 53 → 5300 e reaplica a regra NAT ao iniciar.

Origem: https://tmpfiles.org/wxAehMfNPJe3/slowdns-linux-amd64.tar.gz
(link temporário; o binário está incluído em `modules/slowdns-hc-amd64`).
SHA-256 do executável:
`4a455c89e219cc7d045beaf425f3870a023056bbe593aeb9be55f2f2948f98b7`.
Documentação original: `docs/slowdns-hc-upstream.md`.

### ARM64: binário nativo (gancho para quando existir)

O pacote oficial do SlowDNS HC só existe para **AMD64**. Em **ARM64/aarch64** o
módulo roda o amd64 via `qemu-user-static` (emulação, com custo de CPU). Quando o
fornecedor lançar um build **arm64 nativo**, o VPNManager já está preparado para
usá-lo **sem emulador** — não é preciso alterar código:

1. Adicione o binário em `modules/slowdns-hc-arm64` no repositório (executável,
   mesmo formato de `modules/slowdns-hc-amd64`). O `install.sh` o copia
   automaticamente em novas instalações (cópia opcional, não obrigatória).
2. (Opcional, recomendado) Em `modules/slowdns_hc.sh`, defina o checksum para
   validar a integridade como faz com o amd64:
   `SDNS_HC_ARM64_SHA256="<sha256-do-binario-arm64>"`.
3. Em instalação já existente, copie o binário para
   `/etc/VPNManager/modules/slowdns-hc-arm64` (`chmod +x`) e reaplique pelo menu
   **SlowDNS → 4) Atualizar para SlowDNS HC (mantém chaves)**.

Na reaplicação, `_sdns_hc_apply` detecta `uname -m`:
- `x86_64|amd64` → usa `slowdns-hc-amd64` nativo;
- `aarch64|arm64` → se existir `slowdns-hc-arm64`, usa **nativo (sem qemu)**;
  senão cai no qemu com o amd64 (comportamento atual).

Chaves, domínio NS e upstream são preservados; o wrapper
`/usr/local/bin/slowdns-server` passa a apontar para o payload arm64.

> **Nota:** o binário amd64 atual é Go, empacotado com UPX e *stripped* (sem
> símbolos/build info), portanto **não é viável descompilar/recompilar** um arm64
> idêntico a partir dele. O caminho correto é obter o build arm64 oficial com o
> fornecedor do pacote HC.

## Instalação rápida (pacote tar)

tar xzf vpnmanager-lite_tar.gz <br>
cd vpnmanager-lite<br>
./install.sh<br>
menuvpn<br>

Também é possível baixar **somente** o `install.sh` (por exemplo em `/root`) e
executá-lo: se `modules/`, `bin/<arch>/` ou `systemd/` estiverem ausentes, o
próprio instalador baixa o repositório completo (`git clone`, com fallback para
o tarball do GitHub) e reinicia a instalação automaticamente. Para testar uma
branch específica, use `VPNMANAGER_BRANCH=<branch> ./install.sh`.

## Interface do menu (25/11/2026)

O `menuvpn` segue o padrão visual do VTProxy/SSHPlus:

- caixas ASCII `+----+` com bordas azuis, barra de título azul cheia e
  `MENU INICIAL` centralizado;
- opções `[n]` com status `ON/OFF/PARADO`; desinstalar e sair em vermelho;
- o fundo do terminal permanece o padrão — a cor só é aplicada aos elementos
  do menu (`modules/theme.sh`);
- `CPU/RAM` é reescrito no mesmo lugar a cada 2s, sem `clear` e sem duplicar
  linhas; enquanto uma opção está sendo digitada, a atualização é suspensa;
- os status são derivados do `exit status` das funções
  (`slowdns_is_installed`, `badvpn_is_installed`, `bhttp_is_installed`,
  `auto_menu_is_enabled`, etc.), pois elas retornam `0` sem imprimir nada;
- a contagem `Online:` do painel inicial soma usuários SSH + Xray/VLESS.

### Usuários online no Xray

A opção **2) Usuários Online** mostra usuário, IP(s) e quantidade de sessões
do Xray. Para isso, `/usr/local/etc/xray/config.json` expõe a API local:

```json
{
  "api": {
    "tag": "api",
    "listen": "127.0.0.1:8099",
    "services": ["StatsService", "HandlerService", "LoggerService"]
  },
  "stats": {},
  "policy": {
    "levels": { "0": { "statsUserOnline": true } }
  }
}
```

Sem `policy.levels.0.statsUserOnline`, `statsgetallonlineusers` retorna `{}`
mesmo com conexões ativas. Consultas usadas pelo menu:

```
xray api statsgetallonlineusers --server=127.0.0.1:8099
xray api statsonline --server=127.0.0.1:8099 -email <usuario>
xray api statsonlineiplist --server=127.0.0.1:8099 -email <usuario>
```

O V2Ray não está instalado nesta VPS; se for instalado, basta expor a API
equivalente e estender `_xray_online_count` / `_xray_online_list` em
`modules/online_users.sh`.

Arquivos da UI: `menu.sh`, `modules/theme.sh`, `modules/online_users.sh`,
`modules/common.sh`.

Rollbacks no VPS: `/root/rollback_vpnmanager_ui_v5.sh`,
`/root/rollback_online_users_xray.sh`, `/root/rollback_xray_online.sh`,
`/root/rollback_xray_api.sh`.

## Estado atual — 24/11/2026 (stack limpa, sem nginx)

O proxy em produção é o binário **patched/híbrido**:

- `/etc/VPNManager/bin/proxy` — md5 `6321c4873f1b8f3bec756ab164b19271`
- serviço systemd: `vpnproxy-ws-8080`
- fonte: `src/proxycloudjf/main_http_new.c`
- restore de emergência no VPS: `/root/restore_rawfix_20261123.sh`
- backup do binário corrigido: `/root/proxy_rawfix_20261123.bak`

### Correções incluídas (após o commit `4953530`)

- **`raw_tunnel`**: `CONNECT`, SOCKS4/5 e TLS ClientHello não passam mais pelo
  filtro de banner SSH. Antes o `ClientHello`/payload SOCKS era descartado por
  não conter `SSH-`, o que quebrava `proxy` e `ssl_proxy`. Esses túneis também
  não recebem fragmentação anti-DPI.
- **Handshake híbrido (padrão)**: o `200` só é enviado depois que o app manda
  `npv-x` (header HTTP ou payload legado) ou o banner `SSH-`. Isso mantém o
  timing do hsproxy sem perder filtro de decoys, DPI, keepalive e timeout 24h.
  `--auto-200` volta ao modo antigo (responde `200` imediatamente).
- Produção 25/11/2026: WS 8080 substituído pelo `vpnproxy-unified-8080` (`101` → `200` imediato); XHTTP real em `8443` (público e backend); fallback `19080` removido.
- **HCR na 80**: o sniff do BHTTP reconhece o cabeçalho HCR plain
  (`Operation 1-6` + `Version 0x01`, 62 bytes) e roteia internamente para
  `127.0.0.1:18082`. Validado: `HCR plain op=1` → `18082`.
- **`healthcheck.sh`** não religa mais `vpnproxy-hcr-tcp`/`quic` nem nginx;
  pelo contrário, força essas unidades paradas para manter as portas avulsas
  fechadas.
- **`npv-x` é opcional**: se aparecer, é descartado; se não aparecer, o banner
  `SSH-` também dispara o `200`.
- **Filtro completo de decoys**: `GET, POST, PUT, PATCH, PATH, ACL, UNLOCK,
  MKCOL, DELETE, PROPPATCH, POLL, SEARCH` (e outros), inclusive cabeçalhos
  parcelados ou sem linha final — nada disso chega ao sshd como
  `invalid protocol identifier`.
- **Sem queda por ociosidade**: timeout do proxy e do BHTTP (`connIdleTO`) em
  `24h`. **Não usar `--idle 0`** — BHTTP usa `--idle 24h`.
- **BHTTP/QUIC**: sniff fragmentado com `prefixConn`, `MaxIdleTimeout 300s` e
  `KeepAlivePeriod 30s`.
- **`ssl_proxy` corrigido**: `443` → xray `400`. TLS puro na `80` dá `EOF`
  porque a 80 é BHTTP (comportamento esperado). **nginx não faz parte da
  stack**: a 80 sozinha serve BHTTP, WebSocket, XHTTP e HCR.

### Portas em produção

| Porta | Serviço |
|---|---|
| 80/tcp + 80/udp | entrada pública unificada (`vpnproxy-unified`): BHTTP/HCR/WS/XHTTP/SSH |
| 8080/tcp + 8080/udp | entrada pública unificada (`vpnproxy-unified-8080`): BHTTP/HCR/WS/XHTTP/SSH |
| 19080 | removido; o fallback lógico do menu é `127.0.0.1:8080` (ver abaixo) |
| 18082 | backend loopback de HCR |
| 8443 | XHTTP público (também backend dos proxies 80/8080) |
| 443 | Xray VLESS xhttp/tls (certificado com o IP da VPS), fallback → 8080 |
| 18082 | hcr-server (loopback) |
| 2223 | sshd-bhttp (loopback) |
| 22 | sshd |

**Fechadas / não usadas:** `8787`, `8788`, `9090`, `9443`, `18083`. O HCR não tem porta pública: chega pela 80 via BHTTP e o
dispatcher interno encaminha para `127.0.0.1:18082`. O comando
`vpnmanager-stack` mostra o estado da stack; a stack publica atual deve ser
reaplicada pelos serviços `vpnproxy-unified` / `vpnproxy-unified-8080` (o
antigo `port80_stack.sh` é legado e não deve ser usado em produção).

### Opção 10 do menu (BHTTP)

A opção **10) BHTTP** abre portas com o mesmo binário unificado da 80/8080:
BHTTP, HCR, XHTTP, WebSocket, CONNECT/SOCKS e TLS na **mesma porta**.

- **Não pede mais porta de fallback.** O destino é escolhido em background e
  gravado em `/etc/VPNManager/conf/bhttp_fallback.conf`.
- Na primeira execução, reutiliza um `--fallback-target` já existente em
  serviços BHTTP/unificados; se não houver, usa `127.0.0.1:8080` e garante
  que `vpnproxy-unified-8080` esteja ativo.
- Esse valor é sempre reutilizado nas próximas portas abertas.
- Abrir `80` ou `8080` **nunca** chama o `port80_stack.sh` legado: essas
  portas usam `vpnproxy-unified.service` e `vpnproxy-unified-8080.service`.
- **`--silent-ws` em todas as portas**, inclusive a `80`. Cliente que abre a
  conexão e não envia dados recebe `101` imediato; BHTTP, HCR, XHTTP, WS com
  dados, CONNECT/SOCKS e decoys continuam no roteamento normal.

### Opção 9 do menu (`Abrir Porta`)

A opção 9 chama `proxy_menu` e apenas cria
`/etc/systemd/system/vpnproxy-<tipo>-<porta>.service` com
`ExecStart=<bin> --port <porta> --to <destino>`:

- subopção **1) WebSocket** → `/etc/VPNManager/bin/proxy` (**proxy novo patched**)
- subopção **2) TLS/SSL** → `/etc/VPNManager/bin/sslproxy`
- subopção **3) SSH XHTTP** → `/etc/VPNManager/bin/xhttpssh`
- subopção **5) XHTTP (em Teste)** → `/etc/VPNManager/bin/xhttp2-tls` na frente
  do `xhttp2` (HTTP puro ou TLS com ALPN HTTP/2)

O WebSocket manual já responde `101` para cliente silencioso em ~50ms
(comportamento equivalente ao `--silent-ws`); as portas criadas aqui nunca
usam `--no-immediate-101`. TLS/SSL não têm esse conceito.

No **SSH XHTTP** (subopção 3) o instalador pergunta o formato do app cliente:

- **1) App novo (v4.6.5+) [padrão]** → adiciona `--new-app` ao `xhttpssh`
  (fluxo em frames/SSE esperado pelo app atual);
- **2) App antigo (SSH cru)** → mantém o modo antigo.

No **XHTTP (em Teste)** (subopção 5), o painel sobe o backend `xhttp2` em
`127.0.0.1:<porta interna 39000-39999>` e usa o `xhttp2-tls` como frente, em
TLS com ALPN `h2` ou HTTP puro. Além de traduzir HTTP/2 → HTTP/1.1 no modo
TLS (sem isso o app falhava com `xhttp requires HTTP/2: http/1.1`), o helper
reordena os POSTs de upload pelo `X-Http-Seq` de cada `X-Http-Sid`. O app
novo manda vários POSTs em paralelo; sem essa ordenação o `xhttp2` escrevia
o KEXINIT antes do banner SSH e o app falhava com
`invalid protocol(kex): 3`. O autoteste da porta exige HTTP/2 real no modo
TLS.

Ela não configura o app nem o BHTTP automaticamente e recusa uma porta já
aberta/em uso (não dá para reabrir a 8080). Para a porta 80, use a opção 10
(BHTTP).

### Protecao SSH (24/11/2026)

Todos os caminhos (BHTTP, XHTTP, WebSocket e HCR) autenticam no sshd da
porta 22. Com `LoginGraceTime 0`, conexoes abandonadas pelos proxies ficavam
abertas para sempre, esgotavam `MaxStartups` e causavam o sintoma
`101 -> 200` sem banner SSH.

- `LoginGraceTime 60`, `MaxStartups 300:30:600`, `MaxSessions 100`.
- `modules/sshd_auth_guard.sh` roda a cada 2 min pelo healthcheck: remove
  somente conexoes **pre-auth** abandonadas (>70s) e filhos `[priv]` orfaos,
  nunca sessoes autenticadas; alerta se `startups >= 250`.
- `vpnmanager-stack` mostra a carga do sshd e a quantidade de pre-auth.
- Validado: conexao abandonada removida em 60s; `101 -> 200 -> SSH` voltou
  a funcionar no IP direto e no CDN.

### Comparacao com a VPS sshplus (24/11/2026)

A VPS sshplus (167.126.9.217) usa configuracoes **mais fracas** nos pontos
criticos: `LoginGraceTime 120`, `MaxStartups 10:30:100`, sem `MaxSessions`
e sem watchdog de pre-auth. Nao foi copiado nada que enfraquece o vpnmanager.

Alem disso, foi encontrado o **mesmo vazamento de conexoes pre-auth no sshd
interno do BHTTP (2223)**: 4 processos `[accepted]` presos por ate 107
minutos, com apenas 10 slots. O guard foi estendido para os DOIS listeners:

- `sshd 22` e `sshd 2223` com `LoginGraceTime 60`, `MaxStartups 300:30:600`,
  `MaxSessions 100`.
- `sshd_auth_guard.sh` limpa pre-auth em ambos e recarrega via SIGHUP sem
  derrubar sessoes autenticadas.
- Template de reinstallacao (`port80_stack.sh`) corrigido para nao reintroduzir
  `LoginGraceTime 0` no sshd do BHTTP.
- `vpnmanager-stack` mostra a carga dos dois listeners.
- Unico ajuste adotado da sshplus: `net.core.netdev_max_backlog=100000`
  (era 65536), para absorber rajadas de pacotes.

### Validação

- Payload real rotacionado: 54 blocos em `18091/18092/18093` → 0 problemas.
- Matriz de modos: `direct` e `ssl_direct` idênticos; `proxy` (CONNECT) e
  `ssl_proxy` funcionam somente no patched corrigido.
- Produção: `101` → silêncio → `POLL` → `npv-x` → `200` + banner, usuários reais
  autenticando, nenhum `invalid protocol identifier`.
- Porta 80 via BHTTP: `AUTENTICADO_PORTA_80`, vivo `700s`, `RC=0`
  (`/tmp/test80_final_result.txt`).
- Validação 24/11/2026: HCR via 80 respondeu cabeçalho de status e o log do
  fallback registrou `HCR plain op=1` → `127.0.0.1:18082`; HTTP/XHTTP e
  WebSocket pela 80 retornaram banner SSH; `101 → 200 → SSH` confirmado na
  8080 (local e CDN); XHTTP em `8443`; portas `8787/8788/9090/9443/18082` fechadas
  externamente.

Detalhes do proxy: [`src/proxycloudjf/README.md`](src/proxycloudjf/README.md).

### Estabilidade sem watchdog destrutivo (25/11/2026)

A queda das portas **80/8080** foi rastreada até o cron
`*/2 * * * * /usr/local/bin/ramwatch.sh`: ao atingir 97% de RAM ele entrava em
modo "forçado" e reiniciava `ssh`, `sshd`, `squid`, `xray`, `x-ui` e os proxies.
Isso derrubava as sessões dos usuários mesmo com a stack systemd intacta.
O log mostrou `RAM=97% >= 90% (forçado)` às 12:04 UTC e o `vpnproxy-bhttp-80`
reiniciado às 12:12:17 UTC.

- `modules/ram_clean.sh` agora é **100% não destrutivo**: libera apenas page
  cache e registra alerta; nunca reinicia serviços nem mata proxies.
- `memwatch.sh` (legado, fora do repo) também passou a apenas alertar.
- O healthcheck continua supervisionando os serviços críticos, mas não há mais
  watchdog que derrube conexões autenticadas por causa de RAM.

### Correção do vazamento de memória do BHTTP (25/11/2026)

O `dlBuf` parecia estável em `6144KB`, mas `s.dlBuf = s.dlBuf[cut:]` reduzia
apenas `len` e mantinha o `cap` do array grande alocado durante speedtests.
Com isso o RSS ficava em ~1,2–1,3 GB enquanto o log reportava só ~47 MB de
`dlBuf_total`.

- Novo `compactDLBufLocked()` copia os bytes vivos para um array novo quando
  `cap-len >= 4MB`, chamado pelo reaper sob `s.mu`.
- `logRAM()` agora reporta também `dlBuf_cap`, para medir a memória realmente
  retida.
- Nenhuma regra de replay/ACK/janela foi alterada; testes Go passaram e o
  binário aarch64 foi reconstruído.

### Proxy unificado na porta 80 (25/11/2026)

O `fallback-proxy` (19080) foi eliminado. O binário
`bin/aarch64/vpnproxy-unified` (fonte em `src/vpnproxy/`) faz o sniff na própria
porta pública e roteia sem redial externo:

- **BHTTP** TCP/TLS/QUIC → motor `bhttpssh` inalterado → `127.0.0.1:2223`.
- **HCR plain** → `127.0.0.1:18082` (módulo loopback interno).
- **XHTTP** (`x-http-sid` / `x-session-id`) → `8443` (público e backend dos proxies).
- **WebSocket CloudJF, CONNECT, SOCKS4/5, TLS/SNI e decoys** → dentro do próprio
  processo (`src/vpnproxy/internal/wsproxy/`), com `101` em 50ms e `--auto-200`.
- **Zero bytes iniciais** continua indo para BHTTP; SSH direto permanece atrás de
  CONNECT/SOCKS/WS (sem probe ativo, para não quebrar CGNAT/4G).

O mesmo número de porta atende TCP e UDP; o QUIC é separado por ALPN
(`bhttp-ssh`). O motor BHTTP não foi alterado: apenas o ponto de decisão
`pipeFallback` virou dispatcher interno e o sniff passou a ser incondicional em
TCP. O replay dos bytes parciais do sniff também foi corrigido (SOCKS4/5 antes
perdiam os bytes lidos antes do timeout).

Rollback: `/root/rollback_unified.sh`. Backup completo:
`/root/backup_unified_cutover_20261125_140620.tar.gz`.
A unit `vpnproxy-unified-8080.service` foi habilitada em 25/11/2026; as units
`vpnproxy-ws-8080`, `vpnproxy-bhttp-80` e `vpnproxy-fallback` estão inativas e
desabilitadas. O `healthcheck.sh` agora monitora apenas `vpnproxy-unified`,
`vpnproxy-unified-8080`, `vpnproxy-xhttp-8443`, `hcr-server`, `sshd-bhttp` e
`checkuser`, evitando restart-loop e conflito de bind.

Validação: `101 → 200 → banner SSH`, CONNECT e SOCKS5 idênticos ao baseline da
80 e 8080; XHTTP e HCR roteados corretamente; TLS 1.3 com ALPN `bhttp-ssh`; ~98
conexões reais na 80 com `WRITE->SSHD` no log; RSS ~55MB, 138 FDs, 6 threads;
portas `8787/8788/9090/9443/18082` fechadas externamente; `8443` é o XHTTP.

### `--silent-ws` na 8080 (25/11/2026)

O app CloudJF abre a conexão TCP e **espera o `101` antes de enviar qualquer payload**.
No WiFi o primeiro pacote chegava dentro do sniff de 200ms e a conexão virava
WebSocket; no 4G/CGNAT o pacote demorava e o sniff caía no motor BHTTP
(`sniff nil (timeout sem dados), assume BHTTP`), que não responde nada. O proxy C
enviava `101` em 50ms nesse caso.

- Nova flag `--silent-ws`, inicialmente usada **apenas** em
  `vpnproxy-unified-8080.service` (estendida para todas as portas abaixo).
- Com a flag o sniff cai de 200ms para 50ms. Zero bytes, frame incompleto ou
  qualquer prefixo não identificado vão para o `wsproxy`, que responde
  `HTTP/1.1 101 OK` em ~50ms; o payload seguinte recebe `200 OK` + banner SSH.
- Regra de roteamento: **BHTTP, HCR e XHTTP** continuam nos seus motores;
  **todo o resto** (WebSocket, CONNECT, SOCKS4/5, TLS bruto, decoys e payloads
  arbitrários) é tratado como WebSocket/SOCKS pelo dispatcher interno.
- Naquele momento a porta 80 **não** usava a flag: zero bytes ia para BHTTP.
- Tradeoff: na 8080, um cliente BHTTP que demore >50ms para enviar o primeiro
  frame receberá o 101 e não falará BHTTP nessa conexão. O app BHTTP normal envia
  imediatamente e segue no motor BHTTP; o app VPN no 4G envia nada e recebe o 101.
- Fontes geradas por `scripts/build_unified.py`, que reaplica
  `scripts/apply_silent_ws.py` e roda `gofmt` — rebuilds são reproduzíveis.
- Validação: 11/11 no teste silencioso + 13/13 no QA de cada porta.
- Rollback específico: `/root/rollback_silent_ws.sh`
  (backup `/root/backup_silent_ws_20261125_150120`).

### 101 completo no `--silent-ws` (25/11/2026, 15:19 UTC)

A primeira versão do `--silent-ws` enviava `HTTP/1.1 101 OK\r\n\r\n` cru. O app
reconhecia a status line (logava "101 OK") mas, em clientes WebSocket estritos,
rejeitava a resposta por não haver `Upgrade: websocket` / `Connection: Upgrade`
e abortava logo depois, ou expirava a leitura.

Agora o ramo `cfg.Silent` usa o mesmo formato do `send_ws_101("")` do proxy C:

```
HTTP/1.1 101 OK
Upgrade: websocket
Connection: Upgrade
Server: nginx
X-Request-Id: <hex>
```

O `200 OK` + banner SSH continua sendo enviado somente após o payload seguinte
do cliente. O `101` com `Sec-WebSocket-Key` (GET legítimo) permanece com
`101 Switching Protocols` + `Sec-WebSocket-Accept`.

- Build reproduzível: `scripts/build_unified.py` reaplica
  `scripts/apply_silent_ws.py` (com o `sendWS101("")` no ramo silent) e roda
  `gofmt`.
- Validação: 11/11 silent + 13/13 em cada porta; cliente externo recebeu o
  `101` completo em 14ms e o `200` + banner em seguida.
- Deploy naquele momento: só a unit da 8080 foi reiniciada. A 80 continuou com
  zero bytes → BHTTP até a atualização registrada mais abaixo.
- Rollback: `/root/rollback_ws101hdr.sh`
  (backup `/root/backup_ws101hdr_20261125_151859`).

### Caminho silent sem `200` extra (25/11/2026, 15:31 UTC)

O `proxyjf` (C) funciona bem no app porque, no caminho silencioso, ele faz apenas
três coisas: envia o `101` completo, consome o request inicial do cliente e entra
direto na ponte TCP — sem enviar um `200 OK` extra. Não foi aproveitada a
simplicidade dele de não filtrar decoys/múltiplos métodos: esse filtro continua
no `wsproxy` Go.

Agora o ramo `--silent-ws` segue exatamente esse fluxo (na época, só na 8080):

```
TCP sem payload -> 101 completo em ~50ms
payload seguinte (npv-x, decoy ou múltiplos métodos) -> ponte direta, sem 200
GET legítimo com Sec-WebSocket-Key -> 101 Switching Protocols + Accept + 200
```

O `200 OK` continua presente em todos os outros caminhos (GET-first, CONNECT,
SOCKS, XHTTP e BHTTP). Naquele momento a porta 80 não usava `--silent-ws`.

- Build reproduzível: `scripts/build_unified.py` reaplica
  `scripts/apply_silent_ws.py` e `scripts/apply_nomagic200.py`, roda `gofmt` e
  o binário é gerado com `CGO_ENABLED=1 /usr/local/go/bin/go build -o
  bin/aarch64/vpnproxy-unified .` (sem `-trimpath`/`-ldflags`).
- Hash do binário: `f38283eeab05410fdaa5cbfd0abd3b8e4bf9e3f75e17cc4d94384d5baec471ef`.
- Validação: 8/8 no QA específico do silent e 13/13 no QA completo em cada
  porta temporária (18098 sem a flag, 18099 com a flag) e em produção (80 e
  8080). O `ActiveEnterTimestamp` da unit da 80 não mudou no deploy.
- Deploy naquele momento: só `vpnproxy-unified-8080.service` foi reiniciado.
- Rollback: `/root/rollback_nomagic200.sh`
  (backup `/root/backup_nomagic200_20261125_153144`).

### `--silent-ws` em todas as portas (25/11/2026, 18:xx UTC)

A pedido, a flag passou a ser aplicada a **todas** as entradas unificadas
criadas pelo módulo BHTTP, inclusive a porta `80`:

- `vpnproxy-unified.service` (80) recebeu `--silent-ws`;
- `vpnproxy-unified-8080.service` já tinha a flag;
- toda porta nova criada pelo menu BHTTP recebe a flag automaticamente.

Comportamento mantido: BHTTP, HCR, XHTTP, WebSocket com payload, CONNECT/SOCKS,
TLS e filtros de decoys continuam no roteamento normal. A única mudança é o
cliente que abre TCP e **não envia nenhum byte**: antes na 80 caía no motor
BHTTP e não respondia; agora recebe o `101` completo em ~50ms.

O proxy manual (opção 9) permanece com `/etc/VPNManager/bin/proxy`: o WebSocket
já responde `101` para cliente silencioso por padrão e nenhuma unidade criada
por ali usa `--no-immediate-101`. TLS/SSL e XHTTP não são afetados.

A unit da 80 foi reiniciada para aplicar a flag (queda de alguns segundos nas
conexões da 80). Rollback específico: `/root/rollback_silent_all.sh`.

### Rollback temporário para o C e restauração do Go (25/11/2026)

Às 15:40 UTC a stack pré-Go foi restaurada (`/root/rollback_unified.sh`:
BHTTP 80 + fallback 19080 + `vpnproxy-ws-8080` com o binário C
`cd67643c…`). O app em dados móveis apresentou o mesmo sintoma após o `101`,
então às 15:59 UTC a stack Go foi restabelecida com o binário `f38283ee…` e
todas as validações passaram novamente (8/8 silent + 13/13 em cada porta).
As units Go estão enabled/active; as units antigas permanecem disabled.

### Instalador, menu e bot na VPS com dtproto (26/11/2026)

- `install.sh` agora valida a origem antes de copiar (o instalador rodado de
  `/root` copiava arquivos inexistentes e deixava só diretórios vazios), copia
  **todos** os módulos — incluindo `theme.sh`, `ram_clean.sh` e as units do
  healthcheck — e verifica ao final se `menuvpn` aponta para o menu instalado.
- `menu.sh`: desinstalação remove somente artefatos do VPNManager, pergunta se
  os usuários também devem ser removidos (padrão: preservar) e confirma que
  nada sobrou. Sistemas de terceiros (`proto-server`/dtproto, SSH do sistema,
  `badvpn@.service`) não são tocados.
- `bhttp.sh`: se a porta `80` pertence a outro sistema, o VPNManager não a
  toca e usa a `8080` como porta principal (com `--silent-ws`). Nenhum prompt
  de fallback: o destino é gravado em `conf/bhttp_fallback.conf`.
- `port80_stack.sh`: HCR passa a usar `$INSTALL_DIR/bin/hcr-server` (o antigo
  `/usr/local/bin/hcr-server` era removido no uninstall e deixava a unit em
  `203/EXEC`). Com `VPNMANAGER_SKIP_PUBLIC=1` cria só os backends internos.
- `theme.sh` ausente deixava o menu sem cor; o menu agora tem fallback de cores
  caso o tema não tenha sido copiado.
- Regra de loopback movida para o topo do `INPUT` (antes de `recent --hitcount`
  da porta 22), eliminando `packet corrupt` nos proxies locais.
- Bot Telegram: backup passou a **não incluir binários** (antes passava de
  20 MB e a Bot API recusava o download), passou a incluir os dados da loja
  `pm_users.db`, `usuarios.db`, `mercadopago.conf`, `planos.conf`,
  `msg_entrega.txt`, `clientes.txt`, `test_*.txt`, `test_stats.txt`,
  `vpnbot_compras.db` e `/tmp/vpnbot_ultimo_teste`) e guarda o documento
  recebido em `/root/vpnmanager_backups/incoming_restore.tar.gz`, fora do
  `/tmp`. Download com retry/validação gzip e log em
  `/var/log/vpnbot_restore.log`.
- O restore recria os usuários com **o mesmo login, senha e validade** mesmo
  em máquina sem VPNManager prévio (`/etc/passwd`, `/etc/shadow`, `/etc/group`,
  `/etc/SSHPlus/senha/<user>` e `chage -E`). Antes de sobrescrever, salva
  `pre_restore_<ts>.tar.gz` com esses mesmos arquivos. O restore não
  sobrescreve `etc/VPNManager/bin` (binários reinstaláveis) e só reinicia as
  units do proxy que já estavam ativas, para não religar units antigas em
  portas de terceiros (ex.: `proto-server` na 80/443).
- Toda interação com o bot (mensagem, clique ou documento) registra o chat em
  `clientes.txt`; antes de gerar o backup, a lista é completada com quem já
  testou, comprou ou está em fluxo pendente, ficando completa para
  *divulgação/transmissão*.

Validação na VPS `167.126.9.217`: `menuvpn` abre colorido, `hcr-server` e o
timer ativos, QA `13/13` + `8/8` na `8080`, `proto-server` ativo com
`sha256` inalterado, uninstall sem deixar artefatos e backup novo com ~30 KB.


### PATCH13: tuning de buffers e janela adaptativa (04/12/2026)

Objetivo: estabilizar BHTTP e o transporte **bhp** do HTTP Injector 7 em dados
moveis, sem alterar o roteamento nem os protocolos ja suportados.

O que mudou (`scripts/apply_ws_tune.py`, aplicado por
`scripts/build_unified.py` em `src/vpnproxy/internal/wsproxy/wsproxy.go`):

- buffers de copia de 256 KB;
- pool de buffers de 8 KB (pequenos) e 32 KB (medios);
- teto de 64 KB para `clientBuf`;
- janela inicial adaptativa por RTT, com piso de 200 ms e teto de 1,2 s.

O `mode 4` (probe de capacidade do HTTP Injector 7) responde exatamente o echo
de 10 bytes; o lote legado `N x 1399` foi removido.

Binarios publicados (e o que o instalador entrega/reinstala):

- `bin/aarch64/vpnproxy-unified`:
  `f2fc0603c4801b6cf14f6172215fa63eba8bd80d149dd3551ab7e76370f52ab0`
- `bin/x86_64/vpnproxy-unified`:
  `bbd585deb80fb72bc79ff2e889e2514a71b90fe0d7041bfffb80a48a6ab0f151`

Build reproduzivel: `python3 scripts/build_unified.py` e, em
`src/vpnproxy`, `GOTOOLCHAIN=local <go> build -o ... .` (arm64 com cgo, como em
producao; amd64 estatico com `CGO_ENABLED=0`).

Correcoes de reinstalacao/atualizacao (04/12/2026):

- unit **mascarada** (`symlink -> /dev/null`, caso da porta 80 em servidores
  com `proto-server`/dtproto) e preservada; antes o `cp` escrevia no
  `/dev/null` e a verificacao final falhava;
- `checkuser` em execucao: troca atomica com `mv` + `systemctl restart` (antes
  o `cp` falhava com `Text file busy` e o binario antigo continuava em uso);
- `local` com expansao de variavel separado, para nao quebrar sob `set -u`.

Validacao:

- **134:80** (producao): binario `f2fc0603...`, servico ativo,
  `NRestarts=0`, `qa_mode4` 9/9, `qa_proxy` 13/13 e `test_adaptive` 8/8.
- **167:8080** (reinstalacao sobre instalacao existente): atualizou
  `288e4e81... -> f2fc0603...`, `install rc=0` em duas execucoes idempotentes,
  mask da 80 preservado, `proto-server` (80/443) com PID e `sha256`
  inalterados, `checkuser` reiniciado; QA 9/9 + 13/13 + 8/8.
- **Instalacao limpa** em container LXD Ubuntu 22.04 aarch64: `INSTALL_RC=0`,
  binario `f2fc0603...`, `menuvpn -> /etc/VPNManager/menu.sh`, servicos
  `vpnproxy-unified` (80), `vpnproxy-unified-8080`, `vpnproxy-xhttp-8443`,
  `hcr-server`, `sshd-bhttp`, `checkuser` e `xray` ativos, portas
  80/8080/443/8443/18082/2223/2052 escutando; QA 9/9 + 13/13 em 80 e 8080,
  `test_adaptive` 8/8.

Rollback: `/root/vpnmanager_prod_backup/wstune_20261204125340/ROLLBACK.txt`
(134) e `/root/vpnmanager_prod_backup/reinstall_v2_20261204130637/ROLLBACK.txt`
(167).

### PATCH14: auto-bootstrap do instalador e XHTTP HTTP/2 (04/12/2026)

Problema 1 — `./install.sh` copiado sozinho para `/root` abortava em
`Validando origem do instalador` porque `modules/`, `bin/<arch>/` e
`systemd/` não existiam ao lado dele.

- `install.sh`: nova função `bootstrap_if_incomplete` executada antes das
  etapas. Se faltar qualquer arquivo obrigatório, baixa o repositório
  (`git clone --depth=1`, fallback para tarball) e reexecuta o instalador
  baixado (`VPNMANAGER_BOOTSTRAPPED=1` evita loop).
- URLs configuráveis: `VPNMANAGER_REPO_URL`, `VPNMANAGER_BRANCH`,
  `VPNMANAGER_ARCHIVE_URL`. O fallback de tarball é derivado do
  `VPNMANAGER_REPO_URL` (funciona em fork/espelho GitHub) e não baixa o
  upstream errado se o repositório for local/privado.
- `vpnmanager-lite_tar.gz` regenerado com `install.sh`, módulos, units,
  `conf/`, `scripts/` e `src/`; os binários continuam vindo do repositório
  (o bootstrap resolve a arquitetura automaticamente).

Problema 2 — opção **9 → 3 (SSH XHTTP)** não conectava no app novo.

- `xhttpssh` agora pergunta o formato do app e usa `--new-app` por padrão
  (frames/SSE do app v4.6.5+). A unit pública `vpnproxy-xhttp-8443`
  (backend de 80/8080) também passou a usar `--new-app`.

Problema 3 — opção **9 → 5 (XHTTP em Teste)** com TLS falhava no app com
`xhttp requires HTTP/2: http/1.1`.

- novo binário `bin/<arch>/xhttp2-tls` (`src/xhttp2tls`): sobe o `xhttp2`
  em loopback (HTTP/1.1) e expõe TLS com ALPN `h2` na porta pública,
  proxeando HTTP/2 → HTTP/1.1 com streaming imediato.
- `modules/proxy.sh`: modo TLS escolhe porta interna livre em
  `39000-39999`, grava a unit `vpnproxy-xhttp2-<porta>` com `xhttp2-tls`,
  lista o modo como `TLS-H2` e o autoteste exige `HTTP/2`.
- o filho `xhttp2` é encerrado junto do `xhttp2-tls` (SIGTERM/Pdeathsig),
  evitando porta interna presa em restart.

Validação local (aarch64): `xhttp2-tls` responde HTTP/2 com
`400 missing X-Session-ID header`, streaming com `X-Session-ID`/`X-Http-Sid`
funciona, e o backend loopback é liberado ao parar o serviço. Bootstrap
testado com clone local, fallback por tarball HTTP e cenário sem download
(erro claro, sem instalar o upstream errado).

### PATCH15: reordenação do upload no XHTTP (em Teste) (04/12/2026)

Problema — opção **9 → 5 (XHTTP em Teste)** conectava mas o app caía com
`invalid protocol(kex): 3` e ficava sem ping.

- captura no loopback `xhttp2-tls -> xhttp2` mostrou o app novo enviando o
  banner SSH em `X-Http-Seq: 0` e o KEXINIT em `X-Http-Seq: 1` em POSTs
  paralelos (HTTP/2).
- o `xhttp2` escrevia no SSH na ordem de chegada; quando o seq 1 chegava
  antes do 0, o `sshd` recebia binário antes do banner
  (`banner line contains invalid characters`, `Bad packet length`) e o KEX
  falhava. Uma sessão podia autenticar e as outras paralelas corrompiam.
- `src/xhttp2tls/reorder.go`: middleware que bufferiza os uploads do app
  (`X-Http-Sid` + `X-Http-Mode: upload` + `X-Http-Seq`), espera o próximo
  seq por sessão e só então repassa ao `xhttp2`. Download/SSE e o protocolo
  de referência (`X-Session-ID`) passam direto.
- `xhttp2-tls` ganhou `--plain-port` (HTTP puro) além de `--tls-port`
  (TLS-H2); nos dois modos o `xhttp2` roda em loopback e o helper faz a
  frente. `modules/proxy.sh` passou a usar o helper também no modo sem TLS,
  escolhe porta interna em `39000-39999` e lista o modo como `HTTP`.
- `--reorder-uploads` (padrão `true`) permite desligar para diagnóstico.

Validação local (aarch64): com `seq 1` chegando antes do `seq 0`, o backend
recebeu `seq 0` e depois `seq 1`; sem o reorder recebeu na ordem invertida.
TLS 1.3 + ALPN `h2` e HTTP puro validados. No VPS `134.65.24.126` a porta
`9443` foi testada com o app e o ping subiu.

### PATCH16: usuários online do Xray/V2Ray via API (11/12/2026)

Problema — a lista de online do menu mostrava SSH, mas a seção
**Xray/VLESS** ficava sempre em zero, mesmo com clientes conectados.

- `modules/online_users.sh` consulta a API local em `127.0.0.1:8099`
  (`xray api statsgetallonlineusers`, `statsonline`, `statsonlineiplist`).
- o `config.json` gerado por `modules/xray.sh` não tinha `api`, `stats`,
  `policy` nem o inbound da API, então a consulta falhava com
  `failed to dial 127.0.0.1:8099`.
- `modules/xray.sh` agora gera:
  - `api` com `HandlerService`, `LoggerService` e `StatsService`;
  - `stats: {}` e `policy.levels["0"]` com `statsUserUplink`,
    `statsUserDownlink` e `statsUserOnline`;
  - inbound `dokodemo-door` em `127.0.0.1:8099`, tag `api`;
  - regra de roteamento `inboundTag: ["api"] -> outboundTag: "api"`
    **antes** de `geoip:private`, para o loopback não cair no bloqueio.
- no VPS a correção também foi aplicada no `config.json` existente
  (backup antes), preservando os 131 clientes VLESS, e o Xray foi
  reiniciado. `xray -test`, a API e as funções `_xray_online_count` /
  `_xray_online_list` foram validados com usuários reais online.
