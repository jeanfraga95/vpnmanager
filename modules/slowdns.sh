#!/bin/bash
#============================================================
# slowdns.sh - SlowDNS (dnstt) para tunelamento via DNS
#
# Fluxo: App (porta 53 UDP) → dnstt-server (5300) → sshd/VPN
# Compatível com HTTP Custom 8.1.22+ (modo "public dnstt").
# - Usa dnstt oficial (bamsoftware) por padrão (v1.20220208.0)
# - Aplica patch de compatibilidade de handshake (clientes HC)
#============================================================
source "$INSTALL_DIR/modules/common.sh"

SDNS_DIR="/etc/slowdns"
SDNS_SERVICE="/etc/systemd/system/slowdns.service"
SDNS_CONF="$SDNS_DIR/slowdns.conf"
SDNS_LOG="/var/log/slowdns.log"
DNSTT_BIN="/usr/local/bin/dnstt-server"
DNSTT_GIT="https://www.bamsoftware.com/git/dnstt.git"
DNSTT_VERSION_DEFAULT="v1.20220208.0"   # versão comprovada com HTTP Custom
DNSTT_VERSION="${DNSTT_VERSION:-$DNSTT_VERSION_DEFAULT}"

# ── Helpers ──────────────────────────────────────────────────

slowdns_is_installed(){
    [[ -x "$DNSTT_BIN" ]] && [[ -f "$SDNS_SERVICE" ]]
}

slowdns_is_active(){
    systemctl is-active --quiet slowdns 2>/dev/null
}

_sdns_load_conf(){
    [[ -f "$SDNS_CONF" ]] && source "$SDNS_CONF" 2>/dev/null
}

_sdns_go_bin(){
    local go_bin=""
    if command -v go &>/dev/null; then
        local cur_minor; cur_minor=$(go version 2>/dev/null | grep -oP 'go1\.\K[0-9]+')
        [[ "${cur_minor:-0}" -ge 21 ]] && go_bin=$(command -v go)
    fi
    if [[ -z "$go_bin" && -x /usr/local/go/bin/go ]]; then
        local cur_minor; cur_minor=$(/usr/local/go/bin/go version 2>/dev/null | grep -oP 'go1\.\K[0-9]+')
        [[ "${cur_minor:-0}" -ge 21 ]] && go_bin="/usr/local/go/bin/go"
    fi
    echo "$go_bin"
}

_sdns_install_go(){
    local go_bin; go_bin=$(_sdns_go_bin)
    [[ -n "$go_bin" ]] && { echo "$go_bin"; return 0; }

    msg "Instalando Go atualizado (1.21+) para compilar dnstt..."
    local go_latest="1.22.4"
    local go_arch
    case "$(uname -m)" in
        x86_64)  go_arch="amd64" ;;
        aarch64) go_arch="arm64" ;;
        armv7l)  go_arch="armv6l" ;;
        *)       go_arch="amd64" ;;
    esac
    local go_url="https://go.dev/dl/go${go_latest}.linux-${go_arch}.tar.gz"
    rm -rf /usr/local/go
    curl -fsSL --max-time 180 "$go_url" -o /tmp/go_install.tar.gz 2>/tmp/go_dl.log || {
        fail "Falha ao baixar Go. Verifique a conexão."; cat /tmp/go_dl.log; return 1; }
    tar -C /usr/local -xzf /tmp/go_install.tar.gz 2>/dev/null || {
        fail "Falha ao extrair Go."; return 1; }
    rm -f /tmp/go_install.tar.gz
    echo "/usr/local/go/bin/go"
}

# Patch de compatibilidade: HTTP Custom/novos clientes podem enviar payload
# no handshake Noise; dnstt >= 1.20260501 rejeita por padrão. Remover a
# rejeição mantém compatibilidade sem quebrar clientes antigos.
_patch_dnstt_compat(){
    local src="$1"
    python3 - "$src" <<'PY2' 2>/dev/null || return 0
import sys, pathlib
src = pathlib.Path(sys.argv[1])
main = src / 'dnstt-server' / 'main.go'
if not main.exists():
    sys.exit(0)
t = main.read_text(errors='ignore')
old = """\t\t// Reject clients that send a handshake payload (which is a protocol
\t\t// violation; see section 5.1 of the Noise spec, and the \"n\" token
\t\t// in the Noise pattern). libudns incorrectly sends such a payload
\t\t// (\"\\x00\\x00\\x00\\x00\"); https://bugs.torproject.org/tpo/anti-censorship/pluggable-transports/snowflake/40572#note_2934709
\t\tif len(payload) != 0 {
\t\t\treturn 0, fmt.Errorf("unexpected client payload")
\t\t}"""
if old in t:
    main.write_text(t.replace(old, """\t\t// Compatibilidade: alguns clientes SlowDNS (incl. HTTP Custom)
\t\t// enviam payload no handshake. Aceitar para não quebrar conexão.
\t\t_ = payload"""))
    print('compat-ok')
else:
    print('compat-skip')
PY2
}

_build_dnstt(){
    local go_bin="$1"
    local src="/tmp/dnstt-src-build"
    rm -rf "$src"
    mkdir -p "$src"

    msg "Baixando código fonte do dnstt (${DNSTT_VERSION})..."
    if command -v git &>/dev/null; then
        local branch_args=()
        [[ "$DNSTT_VERSION" != "latest" && -n "$DNSTT_VERSION" ]] && branch_args=(--branch "$DNSTT_VERSION")
        if git clone -q --depth 1 "${branch_args[@]}" "$DNSTT_GIT" "$src/dnstt" 2>/tmp/dnstt_dl.log; then
            ok "Fonte oficial dnstt baixada."
        else
            rm -rf "$src/dnstt"
        fi
    fi

    if [[ ! -d "$src/dnstt/dnstt-server" ]]; then
        # fallback: tarball do repositório dnstt-xyz (compatível)
        msg "Fallback: baixando tarball dnstt-xyz..."
        local tarball="$src/dnstt.tar.gz"
        curl -fsSL --max-time 90 "https://github.com/dnstt-xyz/dnstt_xyz_app/archive/refs/heads/main.tar.gz" -o "$tarball" 2>/tmp/dnstt_dl.log || {
            fail "Falha ao baixar código fonte do dnstt."; cat /tmp/dnstt_dl.log; rm -rf "$src"; return 1; }
        tar -xzf "$tarball" -C "$src" --strip-components=1 "dnstt_xyz_app-main/go_src" 2>/tmp/dnstt_extract.log || {
            fail "Falha ao extrair fonte dnstt."; cat /tmp/dnstt_extract.log; rm -rf "$src"; return 1; }
        local go_src="$src/go_src"
        [[ -d "$go_src/dnstt-server" ]] || { fail "Fonte dnstt inválida."; rm -rf "$src"; return 1; }
        mkdir -p "$src/dnstt"
        cp -a "$go_src"/* "$src/dnstt/" 2>/dev/null || cp -a "$go_src"/. "$src/dnstt/"
    fi

    local dsrc="$src/dnstt"
    [[ -d "$dsrc/dnstt-server" ]] || { fail "Fonte dnstt não encontrada."; rm -rf "$src"; return 1; }

    local compat
    compat=$(_patch_dnstt_compat "$dsrc" 2>/dev/null || true)
    [[ "$compat" == *compat-ok* ]] && ok "Patch de compatibilidade HTTP Custom aplicado." || true

    msg "Compilando dnstt-server (pode levar 1-2 minutos)..."
    (
        cd "$dsrc"
        export GOPATH=/tmp/dnstt_gopath
        export PATH="$PATH:/usr/local/go/bin"
        "$go_bin" build -trimpath -ldflags "-s -w" -o "$DNSTT_BIN" ./dnstt-server/
    ) > /tmp/dnstt_build.log 2>&1
    local rc=$?
    rm -rf /tmp/dnstt_gopath "$src"
    if [[ $rc -ne 0 || ! -x "$DNSTT_BIN" ]]; then
        fail "Falha ao compilar dnstt-server. Detalhes:"
        tail -20 /tmp/dnstt_build.log
        return 1
    fi
    chmod +x "$DNSTT_BIN"
    ok "dnstt-server instalado (${DNSTT_VERSION})."
    return 0
}

# ── Instalação do binário dnstt ───────────────────────────────

_install_dnstt(){
    if [[ -x "$DNSTT_BIN" ]]; then
        ok "dnstt-server já instalado."
        return 0
    fi

    msg "Instalando dnstt-server (compatível com HTTP Custom 8.1.22+ / public dnstt)..."
    apt-get update -qq 2>/dev/null

    # 1) pacote do sistema (se existir) — rápido
    if apt-get install -y dnstt >/tmp/dnstt_apt.log 2>&1; then
        local bin_path
        bin_path=$(command -v dnstt-server 2>/dev/null || find /usr -name "dnstt-server" -type f 2>/dev/null | head -1)
        if [[ -n "$bin_path" ]]; then
            [[ "$bin_path" != "$DNSTT_BIN" ]] && cp -f "$bin_path" "$DNSTT_BIN"
            chmod +x "$DNSTT_BIN" 2>/dev/null || true
            ok "dnstt-server instalado via apt."
            return 0
        fi
    fi

    # 2) build oficial (recomendado para HTTP Custom novo)
    local go_bin
    go_bin=$(_sdns_install_go) || return 1
    _build_dnstt "$go_bin"
}

# ── Geração de chaves ─────────────────────────────────────────

_generate_keys(){
    mkdir -p "$SDNS_DIR"
    if [[ -f "$SDNS_DIR/server.key" && -f "$SDNS_DIR/server.pub" ]]; then
        ok "Chaves existentes reaproveitadas."
        return 0
    fi
    msg "Gerando par de chaves dnstt..."
    "$DNSTT_BIN" -gen-key \
        -privkey-file "$SDNS_DIR/server.key" \
        -pubkey-file  "$SDNS_DIR/server.pub" \
        > /tmp/dnstt_keygen.log 2>&1 || {
        fail "Falha ao gerar chaves:"
        cat /tmp/dnstt_keygen.log
        return 1
    }
    chmod 600 "$SDNS_DIR/server.key"
    chmod 644 "$SDNS_DIR/server.pub"
    ok "Chaves geradas em $SDNS_DIR/"
}

# ── Redirecionamento de porta via iptables ────────────────────
# UDP 53 → 5300 (dnstt escuta na 5300, clientes enviam para 53)

_setup_iptables(){
    local internal_port="$1"

    # adiciona regra se não existir
    if ! iptables -t nat -C PREROUTING -p udp --dport 53 \
            -j REDIRECT --to-port "$internal_port" 2>/dev/null; then
        iptables -t nat -A PREROUTING -p udp --dport 53 \
            -j REDIRECT --to-port "$internal_port"
        ok "iptables: UDP 53 → $internal_port"
    else
        ok "Regra iptables já existe."
    fi

    # se UFW estiver ativo, libera UDP/53 publicamente
    if command -v ufw &>/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
        ufw allow 53/udp >/dev/null 2>&1 || true
        ok "UFW: UDP 53 liberado"
    fi

    # persiste com iptables-persistent se disponível
    if command -v netfilter-persistent &>/dev/null; then
        netfilter-persistent save >/dev/null 2>&1
    elif command -v iptables-save &>/dev/null; then
        iptables-save > /etc/iptables/rules.v4 2>/dev/null || \
        iptables-save > /etc/iptables.rules 2>/dev/null || true
    fi
}

_remove_iptables(){
    local internal_port="${1:-5300}"
    iptables -t nat -D PREROUTING -p udp --dport 53 \
        -j REDIRECT --to-port "$internal_port" 2>/dev/null || true
    if command -v netfilter-persistent &>/dev/null; then
        netfilter-persistent save >/dev/null 2>&1
    fi
}

# ── Serviço systemd ───────────────────────────────────────────

_write_slowdns_service(){
    local ns_domain="$1" internal_port="$2" upstream_addr="$3"
    cat > "$SDNS_SERVICE" << SVC
[Unit]
Description=SlowDNS (dnstt) Server
After=network.target

[Service]
User=root
ExecStartPre=/bin/bash -c 'iptables -t nat -C PREROUTING -p udp --dport 53 -j REDIRECT --to-port ${internal_port} 2>/dev/null || iptables -t nat -A PREROUTING -p udp --dport 53 -j REDIRECT --to-port ${internal_port}'
ExecStart=$DNSTT_BIN \
    -udp :${internal_port} \
    -privkey-file ${SDNS_DIR}/server.key \
    ${ns_domain} ${upstream_addr}
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
SVC
    systemctl daemon-reload
}

# ── Instalação principal ──────────────────────────────────────

slowdns_install(){
    clear
    echo -e "${C_CYAN}== Configurar SlowDNS (dnstt) ==${C_NC}"
    echo
    echo " O SlowDNS tunela tráfego via DNS UDP."
    echo " Fluxo: App (UDP 53) → iptables → dnstt (5300) → SSH/VPN"
    echo
    echo " Pré-requisito: você precisa ter um domínio com registro NS"
    echo " apontando para o IP desta VPS. Exemplo:"
    echo -e "   ${C_GREEN}ns1.seudominio.com${C_NC} → A record → IP desta VPS"
    echo -e "   ${C_GREEN}tunnel.seudominio.com${C_NC} → NS → ns1.seudominio.com"
    echo
    read -p " Domínio NS para o túnel (ex: tunnel.seudominio.com): " ns_domain
    [[ -z "$ns_domain" ]] && { fail "Domínio não pode ser vazio."; pause; return; }

    # porta interna fixa em 5300 (UDP 53 → 5300)
    local internal_port=5300

    # destino final fixo: SSH local (porta 22 ou configurada no sshd)
    local sshd_port
    sshd_port=$(grep -E "^Port " /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' | head -1)
    sshd_port="${sshd_port:-22}"
    local upstream_addr="127.0.0.1:${sshd_port}"

    _install_dnstt || { pause; return; }
    _generate_keys || { pause; return; }
    _write_slowdns_service "$ns_domain" "$internal_port" "$upstream_addr"
    _setup_iptables "$internal_port"

    systemctl enable slowdns 2>/dev/null
    systemctl restart slowdns
    sleep 2

    # salva configuração
    mkdir -p "$SDNS_DIR"
    cat > "$SDNS_CONF" << CONF
SDNS_NS_DOMAIN="$ns_domain"
SDNS_INT_PORT="$internal_port"
SDNS_UPSTREAM="$upstream_addr"
DNSTT_VERSION="${DNSTT_VERSION:-$DNSTT_VERSION_DEFAULT}"
CONF

    if systemctl is-active --quiet slowdns; then
        ok "SlowDNS ativo na porta $internal_port (UDP 53 → $internal_port)."
    else
        fail "SlowDNS não iniciou."
        journalctl -u slowdns -n 20 --no-pager 2>/dev/null
        pause; return
    fi

    ufw allow 53/udp >/dev/null 2>&1

    echo
    echo -e "${C_CYAN}════════════════════════════════════════════════════${C_NC}"
    echo -e "${C_WHITE} CONFIGURAÇÃO DO APP (HTTP Custom 8.1.22+ / SlowDNS)${C_NC}"
    echo -e "${C_CYAN}════════════════════════════════════════════════════${C_NC}"
    echo " Domínio NS  : $ns_domain"
    echo " Porta DNS   : 53 (UDP)"
    echo " Tipo        : DNSTT / TXT (public dnstt)"
    echo -e " Chave pública (Public Key):"
    echo
    if [[ -f "$SDNS_DIR/server.pub" ]]; then
        echo -e "  ${C_GREEN}$(cat "$SDNS_DIR/server.pub")${C_NC}"
    else
        echo -e "  ${C_YELLOW}(arquivo não encontrado: $SDNS_DIR/server.pub)${C_NC}"
    fi
    echo
    echo " No HTTP Custom 8.1.22+: SlowDNS -> Tipo DNSTT (ou TXT), cole o NS e a chave."
    echo " O modo 'Automatic' exige servidor multi-tipo da ePro; este usa dnstt clássico."
    echo -e "${C_CYAN}════════════════════════════════════════════════════${C_NC}"
    pause
}

# ── Ver chave pública ─────────────────────────────────────────

slowdns_show_key(){
    clear
    echo -e "${C_CYAN}== Chave Pública SlowDNS ==${C_NC}"
    echo
    _sdns_load_conf
    echo " Domínio NS : ${SDNS_NS_DOMAIN:-(não configurado)}"
    echo " Porta      : ${SDNS_INT_PORT:-5300}"
    echo " Versão     : ${DNSTT_VERSION:-$DNSTT_VERSION_DEFAULT}"
    echo
    if [[ -f "$SDNS_DIR/server.pub" ]]; then
        echo -e " ${C_WHITE}Chave pública (cole no app):${C_NC}"
        echo
        echo -e "  ${C_GREEN}$(cat "$SDNS_DIR/server.pub")${C_NC}"
    else
        echo -e " ${C_YELLOW}Chave não encontrada. Configure o SlowDNS primeiro.${C_NC}"
    fi
    echo
    pause
}

# ── Recompilar / atualizar binário (mantém chaves) ───────────

slowdns_rebuild(){
    clear
    echo -e "${C_CYAN}== Atualizar dnstt-server (mantém chaves/config) ==${C_NC}"
    echo
    echo " Isso recompila o dnstt para a versão compatível com HTTP Custom novo."
    echo " As chaves e o domínio NS serão mantidos."
    echo
    read -p " Continuar? [s/N]: " conf
    [[ "$conf" =~ ^[sS]$ ]] || return
    local go_bin
    go_bin=$(_sdns_install_go) || { pause; return; }
    # força rebuild
    rm -f "$DNSTT_BIN"
    _build_dnstt "$go_bin" || { pause; return; }
    systemctl restart slowdns 2>/dev/null || true
    ok "dnstt atualizado."
    pause
}

# ── Desinstalar ───────────────────────────────────────────────

slowdns_uninstall(){
    clear
    echo -e "${C_RED}== Desinstalar SlowDNS ==${C_NC}"
    read -p "Confirma remoção completa? [s/N]: " conf
    [[ "$conf" =~ ^[sS]$ ]] || return
    _sdns_load_conf
    systemctl disable --now slowdns 2>/dev/null
    rm -f "$SDNS_SERVICE"
    rm -f "$DNSTT_BIN"
    rm -rf "$SDNS_DIR"
    _remove_iptables "${SDNS_INT_PORT:-5300}"
    systemctl daemon-reload
    ok "SlowDNS removido."
    pause
}

# ── Menu ──────────────────────────────────────────────────────

slowdns_menu(){
    while true; do
        clear
        echo -e "${C_CYAN}╔══════════════════════════════════════════════════════════╗${C_NC}"
        echo -e "${C_CYAN}║${C_WHITE}                       SLOWDNS (dnstt)                     ${C_CYAN}║${C_NC}"
        echo -e "${C_CYAN}╚══════════════════════════════════════════════════════════╝${C_NC}"
        echo

        _sdns_load_conf
        if slowdns_is_installed; then
            local badge
            slowdns_is_active \
                && badge="${C_GREEN}● ATIVO${C_NC}" \
                || badge="${C_RED}● PARADO${C_NC}"
            echo -e " Status  : $badge"
            echo -e " Domínio : ${C_GREEN}${SDNS_NS_DOMAIN:-(não configurado)}${C_NC}"
            echo -e " Porta   : ${C_GREEN}${SDNS_INT_PORT:-5300}${C_NC} (UDP 53 → ${SDNS_INT_PORT:-5300})"
            echo -e " Destino : ${C_GREEN}${SDNS_UPSTREAM:-127.0.0.1:22}${C_NC}"
            echo -e " Versão  : ${C_GREEN}${DNSTT_VERSION:-$DNSTT_VERSION_DEFAULT}${C_NC}"
            echo
            echo "  1) Ver chave pública (Public Key)"
            echo "  2) Reiniciar SlowDNS"
            echo "  3) Reconfigurar"
            echo "  4) Atualizar dnstt (compat HTTP Custom 8.1.22+)"
            echo "  5) Desinstalar"
            echo "  0) Voltar"
        else
            echo -e " ${C_YELLOW}SlowDNS não configurado.${C_NC}"
            echo
            echo "  1) Configurar SlowDNS"
            echo "  0) Voltar"
        fi
        echo
        read -p " Escolha: " op

        if slowdns_is_installed; then
            case $op in
                1) slowdns_show_key ;;
                2) systemctl restart slowdns && ok "Reiniciado." || fail "Erro."; sleep 2 ;;
                3) slowdns_uninstall; slowdns_install ;;
                4) slowdns_rebuild ;;
                5) slowdns_uninstall ;;
                0) break ;;
                *) fail "Opção inválida."; sleep 1 ;;
            esac
        else
            case $op in
                1) slowdns_install ;;
                0) break ;;
                *) fail "Opção inválida."; sleep 1 ;;
            esac
        fi
    done
}
