#!/usr/bin/env bash
# gateway-status.sh — status do gateway Wi-Fi→LAN + LED
# Versão: 2025-11-02T01:45-03
# Nota: não depende de raspi-gpio (usa apenas gpiod se existir)

set -euo pipefail

PIN=${PIN:-26}             # GPIO do LED (BCM)
CHIP=${CHIP:-gpiochip0}    # chip padrão no Raspberry Pi

hr(){ printf '\n%s\n' "----------------------------------------------------------------------"; }
svc_state(){ systemctl is-active --quiet "$1" && echo "ativo" || echo "inativo"; }

now="$(date '+%Y-%m-%d %H:%M:%S')"
echo
hr
echo "📡 STATUS GERAL DE REDE — ${now}"
hr

# 1) Conexões configuradas
echo
echo "🧭 CONEXÕES CONFIGURADAS (nmcli con show):"
if command -v nmcli >/dev/null 2>&1; then
  nmcli -t -f NAME,TYPE,DEVICE,AUTOCONNECT,ACTIVE con show \
  | awk -F: 'BEGIN{
      printf "%-22s %-16s %-10s %-6s %-7s\n","NAME","TYPE","DEVICE","AUTO","ACTIVE";
      printf "%-22s %-16s %-10s %-6s %-7s\n","----","----","------","----","------"
    }{
      dev=$3; if(dev=="")dev="—";
      act=($5=="yes"?"yes":"no");
      printf "%-22s %-16s %-10s %-6s %-7s\n",$1,$2,dev,$4,act
    }'
else
  echo "(NetworkManager/nmcli indisponível)"
fi

# 2) Dispositivos
echo
echo "🌐 INTERFACES E ESTADO (nmcli dev status):"
if command -v nmcli >/dev/null 2>&1; then
  nmcli dev status
else
  ip -br link
fi

# 3) Redes Wi-Fi
echo
echo "📶 REDES WI-FI DISPONÍVEIS (nmcli dev wifi list):"
if command -v nmcli >/dev/null 2>&1; then
  nmcli dev wifi list || echo "(falhou o scan Wi-Fi)"
else
  echo "(nmcli indisponível)"
fi

# 4) Endereços IP
echo
echo "🖧 ENDEREÇOS IP (ip -4 a):"
ip -4 a

# 5) Rotas
echo
echo "➡️ ROTAS ATIVAS (ip route show):"
ip route show

# 6) DNS/Gateway (resumo NM)
echo
echo "🔄 DNS E GATEWAY:"
if command -v nmcli >/dev/null 2>&1; then
  nmcli -g GENERAL.DEVICE,IP4.GATEWAY,IP4.DNS dev show \
  | awk -F: 'BEGIN{printf "%-10s %-18s %-18s\n","DEVICE","IP4.GATEWAY","IP4.DNS"}
             NR%3==1{dev=$0}
             NR%3==2{gw=$0}
             NR%3==3{dns=$0; printf "%-10s %-18s %-18s\n",dev,(gw==""?"--":gw),(dns==""?"--":dns)}'
else
  echo "(nmcli indisponível)"
fi

# 7) Serviços relevantes
echo
echo "⚙️ SERVIÇOS IMPORTANTES:"
printf "  %-24s : %s\n" "NetworkManager"     "$(svc_state NetworkManager.service || echo n/d)"
printf "  %-24s : %s\n" "dnsmasq"            "$(svc_state dnsmasq || echo inativo)"
printf "  %-24s : %s\n" "dhcpcd"             "$(svc_state dhcpcd || echo inativo)"
printf "  %-24s : %s\n" "led-ready.service"  "$(svc_state led-ready.service || echo inativo)"
printf "  %-24s : %s\n" "wifi-watchdog.timer" "$(svc_state wifi-watchdog.timer || echo inativo)"

# 8) Encaminhamento IPv4
echo
echo "🌐 CONFIGURAÇÃO DE ROTEAMENTO IPv4:"
IPFWD=$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null || echo "0")
if [ "$IPFWD" = "1" ]; then
  echo "  ✅ Encaminhamento de pacotes IPv4: ativado (net.ipv4.ip_forward=1)"
else
  echo "  ⚠️ Encaminhamento de pacotes IPv4: DESATIVADO!"
  echo "     → O sistema não roteará tráfego entre wlan0 e eth0."
  echo "       Para corrigir: sudo sysctl -w net.ipv4.ip_forward=1"
fi

# 9) LED (GPIO)
echo
echo "💡 LED (GPIO${PIN}) — estado lógico e serviço:"
led_service="$(svc_state led-ready.service || true)"
led_level="indeterminado"
led_note=""

if command -v gpioget >/dev/null 2>&1; then
  if out=$(gpioget -c "$CHIP" "$PIN" 2>&1); then
    case "$out" in
      0) led_level="0 (baixo)";;
      1) led_level="1 (alto)";;
      *inactive*) led_level="0 (inactive)";;
      *active*)   led_level="1 (active)";;
      *) led_level="$out";;
    esac
  else
    if echo "$out" | grep -qi 'busy'; then
      led_level="ocupado"
      led_note="(reservado por serviço)"
    else
      if out2=$(gpioget "$CHIP" "$PIN" 2>&1); then
        case "$out2" in
          0) led_level="0 (baixo)";;
          1) led_level="1 (alto)";;
          *inactive*) led_level="0 (inactive)";;
          *active*)   led_level="1 (active)";;
          *) led_level="$out2";;
        esac
      fi
    fi
  fi
else
  led_level="indisp."
  led_note="(gpiod não instalado)"
fi

printf "  %-24s : %s\n" "led-ready.service" "$led_service"
printf "  %-24s : %s %s\n" "nível GPIO" "$led_level" "$led_note"

# 10) Conectividade
echo
echo "🌍 TESTE DE CONECTIVIDADE:"
if ping -c1 -W2 1.1.1.1 >/dev/null 2>&1; then
  echo "  ✅ Ping 1.1.1.1 ok"
else
  echo "  ⚠️  Ping 1.1.1.1 falhou"
fi

# 11) Sistema
echo
echo "🧩 VERSÕES E SISTEMA:"
printf "  %-8s: %s\n" "Sistema" "$(grep -hs PRETTY_NAME /etc/os-release | cut -d= -f2- | tr -d '"')"
printf "  %-8s: %s\n" "Kernel"  "$(uname -r)"
printf "  %-8s: %s\n" "Host"    "$(hostname)"
printf "  %-8s: %s\n" "Uptime"  "$(uptime -p | sed 's/^up //')"
hr
echo
