#!/bin/bash
#============================================================
# slowdns.sh - SlowDNS HC (HTTP Custom), backend único
#
# Fluxo: App (porta 53 UDP) -> SlowDNS HC (5300) -> sshd/VPN
# Usa somente o pacote HC multi-tipo (Automatic / TXT, NULL, ST, FT, RX, VX).
# AMD64 nativo. ARM64: binário arm64 nativo se existir; senão QEMU (amd64).
# Mantém chaves e domínio existentes.
#============================================================
source "$INSTALL_DIR/modules/common.sh"
source "$INSTALL_DIR/modules/slowdns_hc.sh"

SDNS_DIR="/etc/slowdns"
SDNS_SERVICE="/etc/systemd/system/slowdns.service"
SDNS_CONF="$SDNS_DIR/slowdns.conf"
SDNS_LOG="/var/log/slowdns.log"
SDNS_BIN="/usr/local/bin/slowdns-server"

# ── Helpers ──────────────────────────────────────────────────

slowdns_is_installed(){
    [[ -x "$SDNS_BIN" ]] && [[ -f "$SDNS_SERVICE" ]]
}

slowdns_is_active(){
    systemctl is-active --quiet slowdns 2>/dev/null
}

_sdns_load_conf(){
    SDNS_BACKEND="hc"
    [[ -f "$SDNS_CONF" ]] && source "$SDNS_CONF" 2>/dev/null
    SDNS_BACKEND="hc"
}

# ── Redirecionamento de porta via iptables ────────────────────
# UDP 53 -> 5300 (SlowDNS HC escuta na 5300, clientes enviam para 53)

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
    local extra_args=""
    extra_args="-record-type auto"
    cat > "$SDNS_SERVICE" << SVC
[Unit]
Description=SlowDNS HC Server
After=network.target

[Service]
User=root
ExecStartPre=/bin/bash -c 'iptables -t nat -C PREROUTING -p udp --dport 53 -j REDIRECT --to-port ${internal_port} 2>/dev/null || iptables -t nat -A PREROUTING -p udp --dport 53 -j REDIRECT --to-port ${internal_port}'
ExecStart=$SDNS_BIN $extra_args \
    -udp :${internal_port} \
    -privkey-file ${SDNS_DIR}/server.key \
    ${ns_domain} ${upstream_addr}
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
SVC
    [[ $? -eq 0 ]] || return 1
    systemctl daemon-reload
}

# ── Instalação principal ──────────────────────────────────────

slowdns_install(){
    clear
    echo -e "${C_CYAN}== Configurar SlowDNS HC (HTTP Custom) ==${C_NC}"
    echo
    echo " O SlowDNS tunela tráfego via DNS UDP."
    echo " Fluxo: App (UDP 53) -> iptables -> SlowDNS HC (5300) -> SSH/VPN"
    echo
    echo " Pré-requisito: você precisa ter um domínio com registro NS"
    echo " apontando para o IP desta VPS. Exemplo:"
    echo -e "   ${C_GREEN}ns1.seudominio.com${C_NC} → A record → IP desta VPS"
    echo -e "   ${C_GREEN}tunnel.seudominio.com${C_NC} → NS → ns1.seudominio.com"
    echo
    _sdns_load_conf
    local ns_domain
    read -p " Domínio NS para o túnel [${SDNS_NS_DOMAIN:-tunnel.seudominio.com}]: " ns_domain
    ns_domain="${ns_domain:-${SDNS_NS_DOMAIN:-}}"
    [[ -z "$ns_domain" ]] && { fail "Domínio não pode ser vazio."; pause; return; }

    # porta interna fixa em 5300 (UDP 53 → 5300)
    local internal_port="${SDNS_INT_PORT:-5300}"

    # destino final fixo: SSH local (porta 22 ou configurada no sshd)
    local sshd_port
    sshd_port=$(grep -E "^Port " /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' | head -1)
    sshd_port="${sshd_port:-22}"
    local upstream_addr="${SDNS_UPSTREAM:-127.0.0.1:${sshd_port}}"

    _sdns_hc_apply "$ns_domain" "$internal_port" "$upstream_addr" || { pause; return 1; }
    _setup_iptables "$internal_port"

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
    echo -e "${C_WHITE} CONFIGURAÇÃO DO APP (HTTP Custom / SlowDNS HC)${C_NC}"
    echo -e "${C_CYAN}════════════════════════════════════════════════════${C_NC}"
    echo " Domínio NS  : $ns_domain"
    echo " Porta DNS   : 53 (UDP)"
    echo " Tipo        : Automatic (TXT, NULL, ST, FT, RX, VX)"
    echo -e " Chave pública (Public Key):"
    echo
    if [[ -f "$SDNS_DIR/server.pub" ]]; then
        echo -e "  ${C_GREEN}$(cat "$SDNS_DIR/server.pub")${C_NC}"
    else
        echo -e "  ${C_YELLOW}(arquivo não encontrado: $SDNS_DIR/server.pub)${C_NC}"
    fi
    echo
    echo " No HTTP Custom atualizado: SlowDNS -> Automatic, cole o NS e a chave."
    echo " Pacote HC-only: se usa build 934, atualize o aplicativo."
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
    echo " Backend    : ${SDNS_BACKEND:-hc}"
    echo " Tipo       : Automatic (TXT, NULL, ST, FT, RX, VX)"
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
    echo -e "${C_CYAN}== Atualizar SlowDNS HC (mantém chaves/config) ==${C_NC}"
    echo
    echo " Instala o pacote HC multi-tipo. Use o HTTP Custom atualizado."
    echo " As chaves e o domínio NS serão mantidos."
    echo
    read -p " Continuar? [s/N]: " conf
    [[ "$conf" =~ ^[sS]$ ]] || return
    _sdns_load_conf
    _sdns_hc_apply "${SDNS_NS_DOMAIN:-}" "${SDNS_INT_PORT:-5300}" "${SDNS_UPSTREAM:-127.0.0.1:22}" || { pause; return 1; }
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
    rm -f "$SDNS_BIN" /usr/local/bin/dnstt-server  # inclui wrapper legado (dnstt) em migracoes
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
        echo -e "${C_CYAN}║${C_WHITE}                       SLOWDNS HC                     ${C_CYAN}║${C_NC}"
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
            echo -e " Backend : ${C_GREEN}${SDNS_BACKEND:-hc}${C_NC}"
            echo " Tipos   : Automatic (TXT, NULL, ST, FT, RX, VX)"
            echo
            echo "  1) Ver chave pública (Public Key)"
            echo "  2) Reiniciar SlowDNS"
            echo "  3) Reconfigurar"
            echo "  4) Atualizar para SlowDNS HC (mantém chaves)"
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
                3) slowdns_install ;;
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
