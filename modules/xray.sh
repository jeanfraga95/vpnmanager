#!/bin/bash
#============================================================
# xray.sh - instala├º├úo, gerenciamento e credenciais do Xray
# Config gerada ├® compat├¡vel byte-a-byte com o config.json de
# refer├¬ncia confirmado funcional pelo usu├írio (path fixo "/",
# xhttpSettings completo, certificado autoassinado opcional).
#============================================================
source "$INSTALL_DIR/modules/common.sh"

XRAY_DIR="/usr/local/etc/xray"
XRAY_CONFIG="$XRAY_DIR/config.json"
XRAY_SSL_DIR="$XRAY_DIR/ssl"
XRAY_REALITY_INTERNAL_PORT_DEFAULT=2443

gen_uuid(){ cat /proc/sys/kernel/random/uuid; }

xray_gen_shortid(){
    # 8-16 hex chars (4-8 bytes)
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex 8
    else
        head -c 8 /dev/urandom | od -An -tx1 | tr -d ' \n' | cut -c1-16
    fi
}

xray_reality_enabled(){
    [[ "$(conf_get XRAY_REALITY 2>/dev/null || true)" == "on" ]]
}

# Retorna JSON array de clients do config atual (preserva usuarios).
# Se nao houver config, gera um cliente padrao com o UUID informado.
xray_get_clients_json(){
    local fallback_uuid="${1:-}"
    if [[ -f "$XRAY_CONFIG" ]]; then
        local clients
        clients=$(jq -c '([.inbounds[]? | select(.protocol=="vless") | .settings.clients[]?] | reduce .[] as $c ([]; if any(.[]; .id == $c.id) then . else . + [$c] end))' "$XRAY_CONFIG" 2>/dev/null)
        if [[ -n "$clients" && "$clients" != "[]" && "$clients" != "null" ]]; then
            echo "$clients"
            return 0
        fi
    fi
    if [[ -n "$fallback_uuid" ]]; then
        jq -nc --arg id "$fallback_uuid" '[{id:$id,email:"cliente1",level:0}]'
    else
        echo '[]'
    fi
}

# Gera par de chaves Reality (x25519). Define XRAY_REALITY_PRIV/PUB.
xray_reality_keypair(){
    local out priv pub
    if ! command -v xray >/dev/null 2>&1; then
        return 1
    fi
    out=$(xray x25519 2>/dev/null || true)
    priv=$(printf '%s\n' "$out" | awk -F': *' 'tolower($0) ~ /private/ && tolower($0) ~ /key/{print $2; exit}' | tr -d '\r')
    pub=$(printf '%s\n' "$out" | awk -F': *' 'tolower($0) ~ /password/ || (tolower($0) ~ /public/ && tolower($0) ~ /key/){print $2; exit}' | tr -d '\r')
    if [[ -z "$priv" || -z "$pub" ]]; then
        priv=$(printf '%s\n' "$out" | sed -n 's/^[Pp]rivate[Kk]ey: *//p' | head -1 | tr -d '\r')
        pub=$(printf '%s\n' "$out" | sed -n 's/^[Pp]assword: *//p' | head -1 | tr -d '\r')
    fi
    [[ -n "$priv" && -n "$pub" ]] || return 1
    XRAY_REALITY_PRIV="$priv"
    XRAY_REALITY_PUB="$pub"
    return 0
}

# Garante chaves/shortId/sni do Reality salvos no conf.
xray_reality_ensure(){
    local sni="${1:-$(conf_get XRAY_REALITY_SNI 2>/dev/null || true)}"
    sni="${sni:-www.apple.com}"
    local sid priv pub
    sid=$(conf_get XRAY_REALITY_SHORTID 2>/dev/null || true)
    priv=$(conf_get XRAY_REALITY_PRIV 2>/dev/null || true)
    pub=$(conf_get XRAY_REALITY_PUB 2>/dev/null || true)

    if [[ -z "$priv" || -z "$pub" ]]; then
        XRAY_REALITY_PRIV=""; XRAY_REALITY_PUB=""
        xray_reality_keypair || { fail "Falha ao gerar chaves Reality (xray x25519)."; return 1; }
        priv="$XRAY_REALITY_PRIV"; pub="$XRAY_REALITY_PUB"
    fi
    if [[ -z "$sid" ]]; then
        sid=$(xray_gen_shortid)
    fi

    conf_set "XRAY_REALITY_PRIV"    "$priv"
    conf_set "XRAY_REALITY_PUB"     "$pub"
    conf_set "XRAY_REALITY_SHORTID" "$sid"
    conf_set "XRAY_REALITY_SNI"     "$sni"
    conf_set "XRAY_REALITY_DEST"    "127.0.0.1:${XRAY_REALITY_INTERNAL_PORT_DEFAULT}"
    return 0
}

xray_is_installed(){
    command -v xray &>/dev/null && [[ -f /etc/systemd/system/xray.service ]]
}

#------------------------------------------------------------
# Remo├º├úo completa (bin├írio, config, certs, servi├ºo)
#------------------------------------------------------------
xray_full_uninstall(){
    systemctl disable --now xray 2>/dev/null
    bash <(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh) remove --purge >/dev/null 2>&1
    rm -rf "$XRAY_DIR"
    rm -f /etc/systemd/system/xray.service
    rm -f "$CRED_FILE"
    systemctl daemon-reload
}

#------------------------------------------------------------
# Instala o bin├írio do Xray-core, garantindo que o service file
# do systemd existe mesmo se o instalador achar "j├í atualizado"
#------------------------------------------------------------
install_xray_core(){
    rm -f /tmp/xray_install.log

    if ! command -v curl &>/dev/null; then
        fail "curl n├úo encontrado. Instale com: apt-get install -y curl"
        return 1
    fi
    if ! command -v jq &>/dev/null; then
        fail "jq n├úo encontrado. Instale com: apt-get install -y jq"
        return 1
    fi

    if command -v xray &>/dev/null; then
        # Bin├írio j├í existe (cen├írio: service file foi removido por algum
        # motivo, ou estamos reinstalando por cima). --reinstall exige que
        # o Xray j├í esteja instalado ÔÇö sem isso ele recusa com
        # "error: Xray is not installed" e sai, ent├úo s├│ usamos a flag
        # quando sabemos que h├í uma instala├º├úo pr├®via de fato.
        msg "Xray-core j├í instalado, recriando servi├ºo/atualizando..."
        bash <(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh) install --reinstall >/tmp/xray_install.log 2>&1
    else
        # Instala├º├úo do zero ÔÇö sem --reinstall, que falharia justamente
        # por n├úo haver nada instalado ainda para "reinstalar".
        msg "Instalando Xray-core (script oficial XTLS)..."
        bash <(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh) install >/tmp/xray_install.log 2>&1
    fi
    systemctl daemon-reload

    if ! command -v xray &>/dev/null; then
        fail "Falha ao instalar o bin├írio do Xray-core. Detalhes:"
        tail -n 15 /tmp/xray_install.log
        return 1
    fi
    if [[ ! -f /etc/systemd/system/xray.service ]]; then
        fail "O servi├ºo systemd do Xray n├úo foi criado. Detalhes:"
        tail -n 15 /tmp/xray_install.log
        return 1
    fi

    # O instalador oficial usa "User=nobody", o que o systemd moderno
    # reporta como aviso de seguran├ºa (n├úo impede o servi├ºo de rodar,
    # mas trocamos por root por consist├¬ncia com o resto do painel).
    if grep -q "^User=nobody" /etc/systemd/system/xray.service 2>/dev/null; then
        sed -i "s|^User=nobody|User=root|" /etc/systemd/system/xray.service
        systemctl daemon-reload
    fi
    return 0
}

#------------------------------------------------------------
# Gera certificado autoassinado (n├úo exige dom├¡nio nem porta 80
# liberada ÔÇö funciona s├│ com IP, como pedido)
#------------------------------------------------------------
generate_selfsigned_cert(){
    local ip="$1"
    mkdir -p "$XRAY_SSL_DIR"
    if [[ -s "$XRAY_SSL_DIR/cert.pem" && -s "$XRAY_SSL_DIR/priv.key" ]]; then
        ok "Certificado autoassinado j├í existe. Reaproveitando."
    else
        msg "Gerando certificado autoassinado (v├ílido por 10 anos)..."
        if ! openssl req -x509 -nodes -newkey rsa:2048 \
            -keyout "$XRAY_SSL_DIR/priv.key" \
            -out "$XRAY_SSL_DIR/cert.pem" \
            -days 3650 \
            -subj "/CN=$ip" \
            -addext "subjectAltName=IP:$ip" >/tmp/cert_gen.log 2>&1; then
            fail "Falha ao gerar certificado. Detalhes:"
            cat /tmp/cert_gen.log
            return 1
        fi
    fi

    # Xray 26.x roda com User=xray (versoes antigas usavam nobody): a chave
    # gerada por root com modo 600 impede o servi├ºo de ler o certificado.
    if id xray >/dev/null 2>&1; then
        chown root:xray "$XRAY_SSL_DIR/priv.key" 2>/dev/null || true
        chmod 640 "$XRAY_SSL_DIR/priv.key" 2>/dev/null || true
    fi
    return 0
}

#------------------------------------------------------------
# Escreve o config.json via jq.
# Suporta xhttp/httpupgrade/grpc + TLS opcional.
# Se XRAY_REALITY=on, cria:
#   - inbound REALITY (publico, porta $port, tcp+vision) com fallback
#     para o inbound XHTTP local (127.0.0.1:$xhttp_local_port)
#   - inbound XHTTP (local, TLS) preservando o metodo atual
# Assim os dois metodos funcionam juntos na mesma porta publica.
#------------------------------------------------------------
write_xray_config(){
    local port="$1" mode="$2" uuid="$3" ssh_fallback_port="$4" transport="${5:-xhttp}" clients_json="${6:-}"
    mkdir -p "$XRAY_DIR"

    # clientes (preserva existentes quando fornecidos)
    if [[ -z "$clients_json" ]]; then
        clients_json=$(jq -nc --arg id "$uuid" '[{id:$id,email:"cliente1",level:0}]')
    fi

    local reality_on
    reality_on=$(conf_get XRAY_REALITY 2>/dev/null || true)
    local reality_sni reality_pub reality_priv reality_sid reality_dest xhttp_local_port
    reality_sni=$(conf_get XRAY_REALITY_SNI 2>/dev/null || true);   reality_sni="${reality_sni:-www.apple.com}"
    reality_pub=$(conf_get XRAY_REALITY_PUB 2>/dev/null || true)
    reality_priv=$(conf_get XRAY_REALITY_PRIV 2>/dev/null || true)
    reality_sid=$(conf_get XRAY_REALITY_SHORTID 2>/dev/null || true)
    reality_dest=$(conf_get XRAY_REALITY_DEST 2>/dev/null || true); reality_dest="${reality_dest:-127.0.0.1:${xhttp_local_port}}"
    xhttp_local_port=$(conf_get XRAY_REALITY_XHTTP_PORT 2>/dev/null || true); xhttp_local_port="${xhttp_local_port:-$XRAY_REALITY_INTERNAL_PORT_DEFAULT}"

    # ── streamSettings do XHTTP (metodo atual) ─────────────────
    local stream_json
    stream_json=$(jq -n \
        --arg net  "$transport" \
        --arg mode "$mode" \
        --arg cert "$XRAY_SSL_DIR/cert.pem" \
        --arg key  "$XRAY_SSL_DIR/priv.key" \
        '{ network: $net } |
         if   $net == "xhttp" then . + { xhttpSettings: {
               path: "/", host: "", mode: "auto", noSSEHeader: false,
               scMaxBufferedPosts: 30,
               scMaxEachPostBytes: "1000000",
               scStreamUpServerSecs: "20-80",
               xPaddingBytes: "100-1000", headers: {} } }
         elif $net == "httpupgrade" then . + { httpupgradeSettings: { path: "/", host: "" } }
         elif $net == "grpc"        then . + { grpcSettings:        { serviceName: "/", multiMode: false } }
         else . end |
         if $mode == "tls" then
             . + { security: "tls",
                   tlsSettings: {
                       certificates: [{ certificateFile: $cert, keyFile: $key }],
                       alpn: ["h2","http/1.1"] } }
         else . + { security: "none" } end')

    # ── fallbacks XHTTP (apenas xhttp/httpupgrade) ─────────────
    local fallbacks_json="[]"
    if [[ -n "$ssh_fallback_port" ]] && \
       [[ "$transport" == "xhttp" || "$transport" == "httpupgrade" ]]; then
        fallbacks_json=$(jq -n --argjson dest "$ssh_fallback_port" '[{dest: $dest}]')
    fi

    # ── clients para XHTTP (sem flow) ──────────────────────────
    local xhttp_clients_json reality_clients_json
    xhttp_clients_json=$(jq -c '[.[] | {id:.id, email:(.email//""), level:(.level//0)}]' <<<"$clients_json")

    local final_config
    if [[ "$reality_on" == "on" && -n "$reality_priv" && -n "$reality_pub" && -n "$reality_sid" ]]; then
        # Reality ligado: clients ganham flow xtls-rprx-vision no inbound reality
        reality_clients_json=$(jq -c '[.[] | {id:.id, email:(.email//""), level:(.level//0), flow:"xtls-rprx-vision"}]' <<<"$clients_json")

        # inbound Reality (publico)
        local reality_inbound
        reality_inbound=$(jq -n \
            --argjson port "$port" \
            --argjson clients "$reality_clients_json" \
            --arg priv "$reality_priv" \
            --arg sid "$reality_sid" \
            --arg sni "$reality_sni" \
            --arg dest "$reality_dest" \
            --argjson xport "$xhttp_local_port" \
            '{ listen:"0.0.0.0", port:$port, protocol:"vless",
               settings:{ clients:$clients, decryption:"none",
                 fallbacks:[{dest:("127.0.0.1:"+($xport|tostring)), xver:0}] },
               streamSettings:{ network:"tcp", security:"reality",
                 realitySettings:{ show:false, dest:$dest, xver:0,
                   serverNames:[$sni], privateKey:$priv, shortIds:[$sid] } },
               sniffing:{ enabled:true, destOverride:["http","tls","quic","fakedns"], metadataOnly:false, routeOnly:false },
               tag:"inbound-reality" }')

        # inbound XHTTP local (TLS) — recebe fallback do Reality
        local xhttp_inbound
        xhttp_inbound=$(jq -n \
            --argjson port "$xhttp_local_port" \
            --argjson clients "$xhttp_clients_json" \
            --argjson stream "$stream_json" \
            --argjson fallbacks "$fallbacks_json" \
            '{ listen:"127.0.0.1", port:$port, protocol:"vless",
               settings:{ clients:$clients, decryption:"none", fallbacks:$fallbacks },
               sniffing:{ enabled:true, destOverride:["http","tls","quic","fakedns"], metadataOnly:false, routeOnly:false },
               streamSettings:$stream,
               tag:"inbound-xray" }')

        final_config=$(jq -n \
            --argjson rin "$reality_inbound" \
            --argjson xin "$xhttp_inbound" \
            '{ log:{loglevel:"warning"},
               api:{ tag:"api", services:["HandlerService","LoggerService","StatsService"] },
               stats:{},
               policy:{ levels:{ "0":{ statsUserUplink:true, statsUserDownlink:true, statsUserOnline:true } } },
               inbounds:[
                 $rin,
                 $xin,
                 { listen:"127.0.0.1", port:8099, protocol:"dokodemo-door", settings:{address:"127.0.0.1"}, tag:"api" }
               ],
               outbounds:[
                 { protocol:"freedom", settings:{}, tag:"direct" },
                 { protocol:"blackhole", settings:{}, tag:"blocked" }
               ],
               routing:{ domainStrategy:"AsIs", rules:[
                 { type:"field", inboundTag:["api"], outboundTag:"api" },
                 { type:"field", ip:["geoip:private"], outboundTag:"blocked" },
                 { type:"field", protocol:["bittorrent"], outboundTag:"blocked" }
               ] }
             }')
    else
        # Modo original (um inbound so, como antes)
        local inbound_json
        inbound_json=$(jq -n \
            --argjson port      "$port" \
            --arg     uuid      "$uuid" \
            --argjson clients   "$xhttp_clients_json" \
            --argjson stream    "$stream_json" \
            --argjson fallbacks "$fallbacks_json" \
            '{ port: $port, protocol: "vless",
               settings: { clients: $clients, decryption: "none", fallbacks: $fallbacks },
               sniffing: { enabled: true, destOverride: ["http","tls","quic","fakedns"], metadataOnly: false, routeOnly: false },
               streamSettings: $stream,
               tag: "inbound-xray" }')

        final_config=$(jq -n \
            --argjson inbound "$inbound_json" \
            '{ log: { loglevel: "warning" },
               api: { tag: "api", services: ["HandlerService", "LoggerService", "StatsService"] },
               stats: {},
               policy: { levels: { "0": { statsUserUplink: true, statsUserDownlink: true, statsUserOnline: true } } },
               inbounds: [
                   $inbound,
                   { listen: "127.0.0.1", port: 8099, protocol: "dokodemo-door", settings: { address: "127.0.0.1" }, tag: "api" }
               ],
               outbounds: [
                   { protocol: "freedom",   settings: {}, tag: "direct"  },
                   { protocol: "blackhole", settings: {}, tag: "blocked" }
               ],
               routing: { domainStrategy: "AsIs", rules: [
                   { type: "field", inboundTag: ["api"], outboundTag: "api" },
                   { type: "field", ip: ["geoip:private"],      outboundTag: "blocked" },
                   { type: "field", protocol: ["bittorrent"],   outboundTag: "blocked" }
               ] }
             }')
    fi

    echo "$final_config" | jq empty 2>/dev/null || {
        fail "JSON gerado é inválido — bug interno."; return 1
    }
    echo "$final_config" > "$XRAY_CONFIG"
}

#------------------------------------------------------------
# Sobe o Xray e checa se realmente ficou ativo (logs filtrados
# por hor├írio, para n├úo misturar erro de tentativa antiga)
#------------------------------------------------------------
xray_restart_and_check(){
    local port="$1"
    local restart_time; restart_time=$(date '+%Y-%m-%d %H:%M:%S')
    systemctl enable xray >/dev/null 2>&1
    systemctl restart xray
    sleep 2
    if ! systemctl is-active --quiet xray; then
        fail "O Xray n├úo conseguiu iniciar. Detalhes (apenas desta tentativa):"
        journalctl -u xray --since "$restart_time" --no-pager 2>/dev/null
        return 1
    fi

    # Confirma se algo j├í ocupava a porta antes de declarar sucesso
    sleep 1
    if ! ss -tln 2>/dev/null | grep -q ":$port "; then
        fail "O Xray est├í ativo, mas n├úo encontrei nada escutando na porta $port."
        journalctl -u xray --since "$restart_time" --no-pager 2>/dev/null
        return 1
    fi
    return 0
}

#------------------------------------------------------------
# Instala├º├úo principal ÔÇö escolha de transporte + modo + porta
#------------------------------------------------------------
xray_install(){
    clear
    echo -e "${C_CYAN}== Instalar Xray (VLESS) ==${C_NC}"
    echo
    echo "Escolha o transporte:"
    echo "  1) XHTTP        (recomendado ÔÇö path /)"
    echo "  2) HTTPUpgrade  (CDN compat├¡vel ÔÇö path /)"
    echo "  3) gRPC         (serviceName /)"
    echo ""
    echo -e "  ${C_YELLOW}H2 foi removido do Xray 26.x (migrado para XHTTP).${C_NC}"
    echo -e "  ${C_YELLOW}HTTPUpgrade pode desconectar em idle ÔÇö use XHTTP se tiver problemas.${C_NC}"
    read -p "Transporte [1-3]: " topt
    local transport
    case $topt in
        1) transport="xhttp" ;;
        2) transport="httpupgrade" ;;
        3) transport="grpc" ;;
        *) fail "Op├º├úo inv├ílida."; pause; return ;;
    esac

    echo
    echo "Seguran├ºa:"
    echo "  1) Sem TLS  (Direct)"
    echo "  2) TLS (certificado autoassinado)"
    read -p "Modo [1-2]: " modeopt
    local mode
    case $modeopt in
        1) mode="none" ;;
        2) mode="tls" ;;
        *) fail "Op├º├úo inv├ílida."; pause; return ;;
    esac

    read -p "Porta (ex: 443): " port
    [[ ! "$port" =~ ^[0-9]+$ ]] && { fail "Porta inv├ílida."; pause; return; }

    msg "Detectando IP p├║blico..."
    local detected_ip; detected_ip=$(get_ip)
    read -p "IP/dom├¡nio [${detected_ip:-desconhecido}] (Enter = usar detectado): " hostaddr
    hostaddr=${hostaddr:-$detected_ip}
    [[ -z "$hostaddr" ]] && { fail "IP n├úo detectado e n├úo informado."; pause; return; }

    echo
    # fallback SSH ÔÇö apenas em transportes que suportam (xhttp e httpupgrade)
    local ssh_fallback_port=""
    if [[ "$transport" == "xhttp" || "$transport" == "httpupgrade" ]]; then
        echo -e "${C_YELLOW}Compartilhar esta porta com SSH? (fallback VLESS)${C_NC}"
        echo " Conex├Áes SSH normais nessa porta s├úo encaminhadas ao sshd."
        read -p "Ativar? [s/N]: " ssh_fallback
        if [[ "$ssh_fallback" =~ ^[sS]$ ]]; then
            local sshd_port
            sshd_port=$(grep -E "^Port " /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' | head -1)
            ssh_fallback_port="${sshd_port:-22}"
            msg "Fallback ÔåÆ sshd porta $ssh_fallback_port"
        fi
    else
        echo -e "${C_YELLOW}Nota: fallback SSH n├úo dispon├¡vel para $transport.${C_NC}"
    fi

    # verifica conflito de porta
    local port_pid port_service
    port_pid=$(ss -tlnp 2>/dev/null | awk -v p=":$port " '$4==p{print $NF}'         | grep -oP 'pid=\K[0-9]+' | head -1)
    if [[ -n "$port_pid" ]]; then
        port_service=$(ps -p "$port_pid" -o comm= 2>/dev/null)
        if [[ "$port_service" == "xray" ]]; then
            systemctl stop xray 2>/dev/null; sleep 1
        else
            fail "Porta $port em uso por '$port_service'. Pare ou escolha outra."
            pause; return
        fi
    fi

    install_xray_core || { pause; return; }

    if [[ "$mode" == "tls" ]]; then
        generate_selfsigned_cert "$hostaddr" || { pause; return; }
    fi

    # REALITY (opcional) - VLESS TCP Vision, coexiste com XHTTP na mesma porta
    local enable_reality="n"
    local reality_sni_choice="www.apple.com"
    if [[ "$mode" == "tls" ]]; then
        echo
        echo -e "${C_YELLOW}Ativar REALITY (VLESS + TCP + Vision) junto com XHTTP na mesma porta?${C_NC}"
        echo " Isso mantém o XHTTP+TLS atual e adiciona Reality (SNI de camuflagem)."
        echo " Ambos funcionam na mesma porta pública (Reality na frente, XHTTP por fallback interno)."
        read -p "Ativar Reality? [S/n]: " enable_reality
        enable_reality=${enable_reality:-s}
        if [[ "$enable_reality" =~ ^[sS]$ ]]; then
            read -p "SNI de camuflagem Reality [www.apple.com]: " reality_sni_choice
            reality_sni_choice=${reality_sni_choice:-www.apple.com}
            conf_set "XRAY_REALITY" "on"
            xray_reality_ensure "$reality_sni_choice" || { pause; return; }
            conf_set "XRAY_REALITY_XHTTP_PORT" "${XRAY_REALITY_INTERNAL_PORT_DEFAULT}"
            ok "Reality habilitado (SNI: ${reality_sni_choice})"
        else
            conf_set "XRAY_REALITY" "off"
        fi
    else
        conf_set "XRAY_REALITY" "off"
    fi

    local uuid; uuid=$(gen_uuid)
    write_xray_config "$port" "$mode" "$uuid" "$ssh_fallback_port" "$transport"

    if ! xray_restart_and_check "$port"; then
        pause; return
    fi

    ufw allow "$port"/tcp >/dev/null 2>&1

    conf_set "XRAY_PORT"      "$port"
    conf_set "XRAY_HOST"      "$hostaddr"
    conf_set "XRAY_MODE"      "$mode"
    conf_set "XRAY_TRANSPORT" "$transport"

    xray_save_credentials "$port" "$mode" "$hostaddr" "$uuid" "$transport"

    ok "Xray instalado com sucesso!"
    echo
    cat "$CRED_FILE"
    pause
}

#------------------------------------------------------------
# Credenciais ÔÇö gera link vless:// por transporte
#------------------------------------------------------------
# Credenciais - gera link vless:// por transporte
#------------------------------------------------------------
xray_save_credentials(){
    local port="$1" mode="$2" hostaddr="$3" uuid="$4" transport="${5:-xhttp}"
    local sec_param="none"; [[ "$mode" == "tls" ]] && sec_param="tls"

    local type_param path_param extra_params
    case "$transport" in
        xhttp)       type_param="xhttp";       path_param="%2F"; extra_params="&mode=auto" ;;
        httpupgrade) type_param="httpupgrade"; path_param="%2F"; extra_params="" ;;
        grpc)        type_param="grpc";        path_param="%2F"; extra_params="&serviceName=%2F&mode=gun" ;;
        *)           type_param="xhttp";       path_param="%2F"; extra_params="&mode=auto" ;;
    esac

    local vless_link="vless://${uuid}@${hostaddr}:${port}?security=${sec_param}&encryption=none&type=${type_param}&path=${path_param}&host=${hostaddr}${extra_params}#VPNManager-Xray"

    local reality_block=""
    if xray_reality_enabled; then
        local r_sni r_pub r_sid
        r_sni=$(conf_get XRAY_REALITY_SNI 2>/dev/null || true); r_sni="${r_sni:-www.apple.com}"
        r_pub=$(conf_get XRAY_REALITY_PUB 2>/dev/null || true)
        r_sid=$(conf_get XRAY_REALITY_SHORTID 2>/dev/null || true)
        local reality_link="vless://${uuid}@${hostaddr}:${port}?security=reality&encryption=none&pbk=${r_pub}&headerType=none&fp=chrome&type=tcp&flow=xtls-rprx-vision&sni=${r_sni}&sid=${r_sid}#VPNManager-Xray-Reality"
        reality_block="
--------------------------------------------
REALITY (VLESS + TCP + Vision) - mesma porta ${port}
SNI/ServerName:   ${r_sni}
PublicKey (pbk):  ${r_pub}
ShortId (sid):    ${r_sid}
Fingerprint:      chrome
Flow:             xtls-rprx-vision

Link de importacao REALITY (cole no app):
${reality_link}
"
    fi

    cat > "$CRED_FILE" <<CRED
============================================
 XRAY (VLESS) - Credenciais de Conexao
============================================
Transporte:       $transport
Modo:             $([[ "$mode" == "tls" ]] && echo "TLS (certificado autoassinado)" || echo "Direct (sem TLS)")
Endereco:         $hostaddr
Porta:            $port
UUID:             $uuid
Path:             /
--------------------------------------------
Link de importacao XHTTP (cole no app, ex: v2rayNG):
$vless_link
${reality_block}============================================
$([[ "$mode" == "tls" ]] && echo "Nota: certificado autoassinado (XHTTP) - o app cliente pode pedir" )
$([[ "$mode" == "tls" ]] && echo "para confirmar/ignorar o aviso de certificado nao confiavel." )
CRED
}

xray_show_credentials(){
    clear
    echo -e "${C_CYAN}== Credenciais do Xray ==${C_NC}"
    echo
    if [[ -f "$CRED_FILE" ]]; then
        cat "$CRED_FILE"
    else
        echo -e "${C_YELLOW}Nenhuma credencial salva ainda.${C_NC}"
        echo " Para regenerar: reinstale o Xray pelo menu."
    fi
    pause
}

xray_show_uuids(){
    clear
    echo -e "${C_CYAN}== UUIDs cadastrados no Xray ==${C_NC}"
    echo
    if [[ -f "$XRAY_CONFIG" ]]; then
        python3 -c "
import json
try:
    d = json.load(open('$XRAY_CONFIG'))
    clients = []
    for ib in d.get('inbounds', []):
        if ib.get('protocol') == 'vless':
            clients = ib.get('settings',{}).get('clients',[])
            if clients:
                break
    if not clients:
        print('Nenhum cliente cadastrado.')
    for c in clients:
        extra = ' [flow=vision]' if c.get('flow') else ''
        print(f\"  {c.get('email','(sem nome)'):20s} {c.get('id','')}{extra}\")
except Exception as e:
    print(f'Erro ao ler config: {e}')
"
    else
        echo -e "${C_YELLOW}Xray não está configurado.${C_NC}"
    fi
    pause
}

xray_restart(){
    clear
    echo -e "${C_CYAN}== Reiniciar Xray ==${C_NC}"
    local port; port=$(conf_get XRAY_PORT)
    if xray_restart_and_check "${port:-443}"; then
        ok "Xray reiniciado com sucesso."
    fi
    pause
}

xray_uninstall(){
    clear
    echo -e "${C_RED}== Desinstalar Xray ==${C_NC}"
    read -p "Isso remove o Xray por completo (bin├írio, config, certificados). Confirma? [s/N]: " conf
    [[ "$conf" != "s" && "$conf" != "S" ]] && return
    xray_full_uninstall
    ok "Xray removido por completo."
    pause
}

#------------------------------------------------------------
# Menu ÔÇö muda de cara dependendo se j├í est├í instalado ou n├úo
#------------------------------------------------------------
# Ativa/atualiza Reality em instalacao existente (preserva clientes)
#------------------------------------------------------------
xray_enable_reality_existing(){
    clear
    echo -e "${C_CYAN}== Ativar/Configurar REALITY (VLESS TCP Vision) ==${C_NC}"
    echo
    if ! xray_is_installed; then
        fail "Xray não está instalado."; pause; return
    fi
    local port mode transport hostaddr
    port=$(conf_get XRAY_PORT); port="${port:-443}"
    mode=$(conf_get XRAY_MODE); mode="${mode:-tls}"
    transport=$(conf_get XRAY_TRANSPORT); transport="${transport:-xhttp}"
    hostaddr=$(conf_get XRAY_HOST); hostaddr="${hostaddr:-$(get_ip)}"

    if [[ "$mode" != "tls" ]]; then
        echo -e "${C_YELLOW}Aviso:${C_NC} o modo atual é '${mode}'. Para coexistir Reality+XHTTP na mesma porta,"
        echo "o XHTTP precisa estar com TLS. Ajuste reinstalando em modo TLS ou prossiga se souber o que faz."
        read -p "Continuar mesmo assim? [s/N]: " cont
        [[ "$cont" =~ ^[sS]$ ]] || { pause; return; }
    fi

    echo "Config atual: porta=${port} transporte=${transport} tls=${mode} host=${hostaddr}"
    echo
    local sni
    sni=$(conf_get XRAY_REALITY_SNI); sni="${sni:-www.apple.com}"
    read -p "SNI de camuflagem Reality [${sni}]: " sni_in
    sni="${sni_in:-$sni}"

    local new_port
    read -p "Porta pública (mesma do XHTTP para coexistir) [${port}]: " new_port
    new_port="${new_port:-$port}"
    [[ ! "$new_port" =~ ^[0-9]+$ ]] && { fail "Porta inválida."; pause; return; }

    if [[ "$mode" == "tls" ]]; then
        generate_selfsigned_cert "$hostaddr" || { pause; return; }
    fi

    local clients_json uuid_first
    clients_json=$(xray_get_clients_json "")
    uuid_first=$(echo "$clients_json" | jq -r '.[0].id // empty' 2>/dev/null)
    if [[ -z "$uuid_first" ]]; then
        uuid_first=$(gen_uuid)
        clients_json=$(jq -nc --arg id "$uuid_first" '[{id:$id,email:"cliente1",level:0}]')
    fi

    local ssh_fallback_port=""
    local sshd_port
    sshd_port=$(grep -E "^Port " /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' | head -1)
    if jq -e '.inbounds[]? | .settings.fallbacks[]? | select((.dest==22) or (.dest==2222) or (.dest=="22") or (.dest=="2222"))' "$XRAY_CONFIG" >/dev/null 2>&1; then
        ssh_fallback_port="${sshd_port:-22}"
    fi

    conf_set "XRAY_REALITY" "on"
    xray_reality_ensure "$sni" || { pause; return; }
    conf_set "XRAY_REALITY_XHTTP_PORT" "${XRAY_REALITY_INTERNAL_PORT_DEFAULT}"
    conf_set "XRAY_PORT" "$new_port"
    conf_set "XRAY_HOST" "$hostaddr"

    write_xray_config "$new_port" "$mode" "$uuid_first" "$ssh_fallback_port" "$transport" "$clients_json" || { pause; return; }

    if ! xray_restart_and_check "$new_port"; then
        fail "Falha ao reiniciar Xray com Reality. Verifique: journalctl -u xray -n 80 --no-pager"
        pause; return
    fi

    ufw allow "$new_port"/tcp >/dev/null 2>&1
    xray_save_credentials "$new_port" "$mode" "$hostaddr" "$uuid_first" "$transport"
    ok "REALITY ativado junto com XHTTP na porta ${new_port} (mesma porta, fallback interno)."
    echo
    cat "$CRED_FILE"
    pause
}

xray_disable_reality(){
    clear
    echo -e "${C_CYAN}== Desativar REALITY (manter XHTTP) ==${C_NC}"
    echo
    if ! xray_is_installed; then
        fail "Xray não está instalado."; pause; return
    fi
    local port mode transport hostaddr
    port=$(conf_get XRAY_PORT); port="${port:-443}"
    mode=$(conf_get XRAY_MODE); mode="${mode:-tls}"
    transport=$(conf_get XRAY_TRANSPORT); transport="${transport:-xhttp}"
    hostaddr=$(conf_get XRAY_HOST); hostaddr="${hostaddr:-$(get_ip)}"

    local clients_json uuid_first
    clients_json=$(xray_get_clients_json "")
    uuid_first=$(echo "$clients_json" | jq -r '.[0].id // empty' 2>/dev/null)
    [[ -z "$uuid_first" ]] && uuid_first=$(gen_uuid)

    local ssh_fallback_port=""
    local sshd_port
    sshd_port=$(grep -E "^Port " /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' | head -1)
    if jq -e '.inbounds[]? | .settings.fallbacks[]? | select((.dest==22) or (.dest==2222) or (.dest=="22") or (.dest=="2222"))' "$XRAY_CONFIG" >/dev/null 2>&1; then
        ssh_fallback_port="${sshd_port:-22}"
    fi

    conf_set "XRAY_REALITY" "off"
    write_xray_config "$port" "$mode" "$uuid_first" "$ssh_fallback_port" "$transport" "$clients_json" || { pause; return; }
    if ! xray_restart_and_check "$port"; then
        fail "Falha ao reiniciar Xray."; pause; return
    fi
    xray_save_credentials "$port" "$mode" "$hostaddr" "$uuid_first" "$transport"
    ok "REALITY desativado. XHTTP mantido."
    pause
}

xray_menu(){
    while true; do
        clear
        echo -e "${C_CYAN}ÔòöÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòù${C_NC}"
        echo -e "${C_CYAN}Ôòæ${C_WHITE}                          XRAY                             ${C_CYAN}Ôòæ${C_NC}"
        echo -e "${C_CYAN}ÔòÜÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòÉÔòØ${C_NC}"
        echo

        if xray_is_installed; then
            local status_badge reality_badge
            systemctl is-active --quiet xray && status_badge="${C_GREEN}● ATIVO${C_NC}" || status_badge="${C_RED}● PARADO${C_NC}"
            if xray_reality_enabled; then
                reality_badge="${C_GREEN}ON${C_NC} (sni=$(conf_get XRAY_REALITY_SNI))"
            else
                reality_badge="${C_YELLOW}OFF${C_NC}"
            fi
            echo -e " Status: $status_badge"
            echo -e " Porta: ${C_GREEN}$(conf_get XRAY_PORT)${C_NC}  Transporte: ${C_GREEN}$(conf_get XRAY_TRANSPORT 2>/dev/null || echo xhttp)${C_NC}  TLS: ${C_GREEN}$(conf_get XRAY_MODE)${C_NC}"
            echo -e " REALITY: ${reality_badge}"
            echo
            echo "  1) Ver credenciais (links XHTTP + Reality)"
            echo "  2) Ver UUIDs cadastrados"
            echo "  3) Reiniciar Xray"
            echo "  4) Ativar/Configurar REALITY (coexiste com XHTTP na mesma porta)"
            echo "  5) Desativar REALITY (manter XHTTP)"
            echo "  6) Desinstalar Xray"
            echo "  7) Reinstalar do zero (remove tudo e instala de novo)"
            echo "  0) Voltar"
            echo
            read -p " Escolha: " op
            case $op in
                1) xray_show_credentials ;;
                2) xray_show_uuids ;;
                3) xray_restart ;;
                4) xray_enable_reality_existing ;;
                5) xray_disable_reality ;;
                6) xray_uninstall ;;
                7)
                    read -p "Confirma reinstalação completa? [s/N]: " c
                    if [[ "$c" == "s" || "$c" == "S" ]]; then
                        xray_full_uninstall
                        xray_install
                    fi
                    ;;
                0) break ;;
                *) fail "Opção inválida"; sleep 1 ;;
            esac
        else
            echo -e " ${C_YELLOW}Xray n├úo est├í instalado.${C_NC}"
            echo
            echo "  1) Instalar Xray"
            echo "  0) Voltar"
            echo
            read -p " Escolha: " op
            case $op in
                1) xray_install ;;
                0) break ;;
                *) fail "Op├º├úo inv├ílida"; sleep 1 ;;
            esac
        fi
    done
}
