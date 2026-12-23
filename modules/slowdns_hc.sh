#!/bin/bash
# Backend HC-only (HTTP Custom). Binário oficial fornecido (amd64).
# ARM64: usa binário nativo se existir (slowdns-hc-arm64); senão usa QEMU + amd64.
SDNS_HC_EXPECTED_SHA256="4a455c89e219cc7d045beaf425f3870a023056bbe593aeb9be55f2f2948f98b7"
SDNS_HC_ARM64_SHA256="${SDNS_HC_ARM64_SHA256:-}"  # defina quando houver build arm64 oficial

# Subshell para isolar o trap de rollback do menu principal.
_sdns_hc_apply(){ (
    local domain="$1" port="$2" upstream="$3"
    local source_bin="$INSTALL_DIR/modules/slowdns-hc-amd64"
    local payload="/usr/local/lib/vpnmanager/slowdns-hc-${SDNS_HC_EXPECTED_SHA256:0:12}"
    local runner="" backup active=0 enabled=0 changed=0 success=0 rc had_rule=0
    local upstream_pattern='^([a-zA-Z0-9.-]+|\[[a-fA-F0-9:]+\]):([0-9]{1,5})$'
    [[ "$domain" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ && ${#domain} -le 253 ]] || {
        fail "Domínio NS inválido."; exit 1; }
    [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((10#$port > 0 && 10#$port < 65536)) || {
        fail "Porta inválida."; exit 1; }
    [[ "$upstream" =~ $upstream_pattern ]] && ((10#${BASH_REMATCH[2]} > 0 && 10#${BASH_REMATCH[2]} < 65536)) || {
        fail "Destino SSH inválido."; exit 1; }
    case "$(uname -m)" in
        x86_64|amd64) ;;
        aarch64|arm64)
            if [[ -f "$INSTALL_DIR/modules/slowdns-hc-arm64" ]]; then
                source_bin="$INSTALL_DIR/modules/slowdns-hc-arm64"
                if [[ -n "$SDNS_HC_ARM64_SHA256" ]]; then
                    printf '%s  %s\n' "$SDNS_HC_ARM64_SHA256" "$source_bin" | sha256sum -c --status || {
                        fail "Binário SlowDNS HC arm64 com checksum inválido."; exit 1; }
                    payload="/usr/local/lib/vpnmanager/slowdns-hc-arm64-${SDNS_HC_ARM64_SHA256:0:12}"
                else
                    payload="/usr/local/lib/vpnmanager/slowdns-hc-arm64-$(sha256sum "$source_bin" | awk '{print substr($1,1,12)}')"
                fi
                msg "SlowDNS HC ARM64 nativo detectado (sem emulador)."
            else
                runner="/usr/bin/qemu-x86_64-static"
                _qemu_need_upgrade=0
                if [[ -x "$runner" ]]; then
                    _qver=\$("$runner" --version 2>/dev/null | awk '/version/{print $NF; exit}')
                    case "$_qver" in 0.*|1.*|2.*|3.*|4.*|5.*|6.*|7.*) _qemu_need_upgrade=1 ;; esac
                fi
                if [[ ! -x "$runner" || "$_qemu_need_upgrade" -eq 1 ]]; then
                    msg "ARM64 sem binário HC nativo: instalando/atualizando qemu-x86_64-static (8.2+) para rodar o pacote amd64..."
                    dpkg --remove-architecture amd64 >/dev/null 2>&1 || true
                    if [[ ! -x "$runner" ]]; then
                        apt-get update -qq >/tmp/slowdns_qemu_apt.log 2>&1 || true
                        apt-get install -y qemu-user-static >>/tmp/slowdns_qemu_apt.log 2>&1 || true
                    fi
                    # garante qemu >=8.2 (6.x é muito lento para SlowDNS HC)
                    _qver=""
                    [[ -x "$runner" ]] && _qver=\$("$runner" --version 2>/dev/null | awk '/version/{print $NF; exit}')
                    case "$_qver" in ''|0.*|1.*|2.*|3.*|4.*|5.*|6.*|7.*)
                        local _qdeb="/tmp/qemu-user-static.deb" _qdir="/tmp/qemu-extract"
                        rm -rf "$_qdir" "$_qdeb"
                        if wget -q -O "$_qdeb" "http://ports.ubuntu.com/ubuntu-ports/pool/universe/q/qemu/qemu-user-static_8.2.2+ds-0ubuntu1_arm64.deb" 2>/dev/null \
                           || curl -fsSL -o "$_qdeb" "http://ports.ubuntu.com/ubuntu-ports/pool/universe/q/qemu/qemu-user-static_8.2.2+ds-0ubuntu1_arm64.deb" 2>/dev/null; then
                            mkdir -p "$_qdir" && dpkg-deb -x "$_qdeb" "$_qdir" 2>/dev/null || true
                            if [[ -f "$_qdir/usr/bin/qemu-x86_64-static" ]]; then
                                install -m 755 "$_qdir/usr/bin/qemu-x86_64-static" "${runner}.new" && mv -f "${runner}.new" "$runner"
                            fi
                        fi
                        ;;
                    esac
                fi
                [[ -x "$runner" ]] || { fail "qemu-x86_64-static não disponível. Instale 'qemu-user-static' ou forneça modules/slowdns-hc-arm64 (build arm64)."; exit 1; }
                timeout 10 "$runner" "$source_bin" -help >/tmp/slowdns-hc-help-qemu.log 2>&1 || true
                grep -q -- '-record-type' /tmp/slowdns-hc-help-qemu.log || {
                    fail "qemu-x86_64-static não conseguiu executar o binário SlowDNS HC amd64."; sed -n '1,5p' /tmp/slowdns-hc-help-qemu.log 2>/dev/null; exit 1; }
                msg "SlowDNS HC amd64 em ARM64 via QEMU (sem build arm64 oficial disponível)."
            fi
            ;;
        *) fail "Arquitetura não suportada para SlowDNS HC: $(uname -m)"; exit 1 ;;
    esac
    if [[ -z "$runner" && "$source_bin" == "$INSTALL_DIR/modules/slowdns-hc-amd64" ]]; then
        printf '%s  %s\n' "$SDNS_HC_EXPECTED_SHA256" "$source_bin" | sha256sum -c --status || {
            fail "Binário SlowDNS HC ausente ou checksum inválido. Atualize o VPNManager."; exit 1; }
    fi
    install -d -m 755 /usr/local/lib/vpnmanager || exit 1
    if [[ ! -f "$payload" ]] || { [[ -z "$runner" && "$source_bin" == "$INSTALL_DIR/modules/slowdns-hc-amd64" ]] && ! printf '%s  %s\n' "$SDNS_HC_EXPECTED_SHA256" "$payload" | sha256sum -c --status; }; then
        install -m 755 "$source_bin" "$payload.new" && mv -f "$payload.new" "$payload" || exit 1
    fi
    local command=("$payload")
    [[ -z "$runner" ]] || command=("$runner" "$payload")
    timeout 20 "${command[@]}" -help > /tmp/slowdns-hc-help.log 2>&1
    grep -q -- '-record-type' /tmp/slowdns-hc-help.log || {
        fail "O binário HC não executou nesta VPS."; sed -n '1,5p' /tmp/slowdns-hc-help.log 2>/dev/null; exit 1; }

    mkdir -p /root/vpnmanager_backups || exit 1
    backup=$(mktemp -d /root/vpnmanager_backups/slowdns-hc.XXXXXXXX) || exit 1
    [[ ! -e "$SDNS_BIN" ]] || cp -a "$SDNS_BIN" "$backup/slowdns-server" || exit 1
    [[ ! -f "$SDNS_SERVICE" ]] || cp -a "$SDNS_SERVICE" "$backup/slowdns.service" || exit 1
    [[ ! -d "$SDNS_DIR" ]] || cp -a "$SDNS_DIR" "$backup/config" || exit 1
    systemctl is-active --quiet slowdns && active=1
    systemctl is-enabled --quiet slowdns && enabled=1
    iptables -t nat -C PREROUTING -p udp --dport 53 -j REDIRECT --to-port "$port" 2>/dev/null && had_rule=1
    trap '
        rc=$?
        if [[ $changed -eq 1 && $success -eq 0 ]]; then
            systemctl stop slowdns 2>/dev/null || true
            [[ $enabled -eq 1 ]] || systemctl disable slowdns 2>/dev/null || true
            [[ $had_rule -eq 1 ]] || iptables -t nat -D PREROUTING -p udp --dport 53 -j REDIRECT --to-port "$port" 2>/dev/null || true
            if [[ -e "$backup/slowdns-server" ]]; then
                cp -a "$backup/slowdns-server" "$SDNS_BIN.rollback" && mv -f "$SDNS_BIN.rollback" "$SDNS_BIN"
            else rm -f "$SDNS_BIN"; fi
            if [[ -f "$backup/slowdns.service" ]]; then
                cp -a "$backup/slowdns.service" "$SDNS_SERVICE"
            else rm -f "$SDNS_SERVICE"; fi
            if [[ -d "$backup/config" ]]; then
                cp -a "$backup/config/." "$SDNS_DIR/"
                [[ -f "$backup/config/slowdns.conf" ]] || rm -f "$SDNS_CONF"
                [[ -f "$backup/config/server.key" ]] || rm -f "$SDNS_DIR/server.key"
                [[ -f "$backup/config/server.pub" ]] || rm -f "$SDNS_DIR/server.pub"
            else rm -rf "$SDNS_DIR"; fi
            systemctl daemon-reload
            [[ $active -eq 0 ]] || systemctl restart slowdns
            fail "Atualização falhou; instalação anterior restaurada. Backup: $backup"
        fi
        exit "$rc"
    ' EXIT
    changed=1
    mkdir -p "$SDNS_DIR" || exit 1
    # Não gerar outra identidade quando apenas metade do par foi perdida.
    if [[ -f "$SDNS_DIR/server.key" || -f "$SDNS_DIR/server.pub" ]]; then
        [[ -s "$SDNS_DIR/server.key" && -s "$SDNS_DIR/server.pub" ]] || {
            fail "Par de chaves incompleto; restaure o arquivo ausente."; exit 1; }
    else
        (umask 077; "${command[@]}" -gen-key -privkey-file "$SDNS_DIR/server.key" -pubkey-file "$SDNS_DIR/server.pub") || exit 1
        chmod 644 "$SDNS_DIR/server.pub"
    fi
    # Teste de inicialização em porta efêmera, sem interromper o serviço atual.
    timeout 3 "${command[@]}" -udp 127.0.0.1:0 -record-type auto \
        -privkey-file "$SDNS_DIR/server.key" "$domain" "$upstream" > "$backup/preflight.log" 2>&1
    rc=$?
    [[ $rc -eq 124 ]] && grep -q 'DNS mode auto enabled' "$backup/preflight.log" || {
        fail "Falha no teste de inicialização HC."; exit 1; }
    printf '#!/bin/bash\nexec %s %s "$@"\n' "$runner" "$payload" > "$SDNS_BIN.new" || exit 1
    chmod 755 "$SDNS_BIN.new" && mv -f "$SDNS_BIN.new" "$SDNS_BIN" || exit 1
    SDNS_BACKEND="hc"
    _write_slowdns_service "$domain" "$port" "$upstream" || exit 1
    systemctl enable slowdns && systemctl restart slowdns || exit 1
    sleep 3
    systemctl is-active --quiet slowdns || exit 1
    [[ "$(systemctl show slowdns -p NRestarts --value)" == 0 ]] || exit 1
    cat > "$SDNS_CONF.new" << CONF
SDNS_NS_DOMAIN="$domain"
SDNS_INT_PORT="$port"
SDNS_UPSTREAM="$upstream"
SDNS_BACKEND="hc"
SDNS_RECORD_TYPE="auto"
SDNS_PACKAGE_SHA256="$SDNS_HC_EXPECTED_SHA256"
CONF
    [[ $? -eq 0 ]] && mv -f "$SDNS_CONF.new" "$SDNS_CONF" || exit 1
    success=1
    ok "SlowDNS HC ativo: Automatic / TXT, NULL, ST, FT, RX e VX."
    ok "Chaves preservadas. Backup: $backup"
) ; }
