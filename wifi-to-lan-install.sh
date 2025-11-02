#!/usr/bin/env bash
# wifi-to-lan-install.sh — Wi-Fi conhecido -> Ethernet (DHCP) + NAT + Watchdog + LED pronto
# Versão: 2025-11-02T01:15-03 (LED compatível gpiod/raspi-gpio; sem -m/-q)
# Uso: sudo ./wifi-to-lan-install.sh

set -euo pipefail

# ===== PARÂMETROS =====
LAN_IP="192.168.77.1"
LAN_NET="192.168.77.0/24"
LAN_RANGE_START="192.168.77.10"
LAN_RANGE_END="192.168.77.200"
LEASE_TIME="12h"

LED_ENABLE=1          # 1=habilita LED pronto; 0=desliga
LED_GPIO=26           # BCM 26 (pino físico 37)
LED_TIMEOUT=90        # seg
LED_SLEEP_STEP=2      # seg

# Caminhos
DNSMASQ_DROPIN="/etc/dnsmasq.d/wifi-to-lan.conf"
WATCHDOG_SH="/usr/local/bin/wifi-watchdog.sh"
WATCHDOG_SERVICE="/etc/systemd/system/wifi-watchdog.service"
WATCHDOG_TIMER="/etc/systemd/system/wifi-watchdog.timer"
LED_SH="/usr/local/bin/led-ready.sh"
LED_SVC="/etc/systemd/system/led-ready.service"

# ===== CHECAGENS =====
[[ $EUID -eq 0 ]] || { echo "Execute como root (sudo)."; exit 1; }
command -v nmcli >/dev/null || { echo "Instale NetworkManager: sudo apt update && sudo apt install -y network-manager"; exit 1; }

detect_wifi_if(){ command -v iw >/dev/null && iw dev 2>/dev/null | awk '/Interface/ {print $2; exit}' || echo wlan0; }
detect_lan_if(){ ip -br link | awk '$1 ~ /^e/ {print $1; exit}' || echo eth0; }
WIFI_IF="$(detect_wifi_if)"; LAN_IF="$(detect_lan_if)"
LAN_PREFIX="${LAN_IP%.*}."
echo "Wi-Fi IF: $WIFI_IF"
echo "LAN   IF: $LAN_IF"

echo "[1/9] Pacotes..."
apt-get update -y
DEBIAN_FRONTEND=noninteractive apt-get install -y dnsmasq iptables-persistent netfilter-persistent gpiod || true
# raspi-gpio costuma vir no Raspberry Pi OS; se não vier, seguimos só com gpiod

echo "[2/9] Encaminhamento IPv4..."
sysctl -w net.ipv4.ip_forward=1 >/dev/null
grep -q '^net.ipv4.ip_forward=1' /etc/sysctl.conf || echo 'net.ipv4.ip_forward=1' >> /etc/sysctl.conf
sysctl -p >/dev/null

echo "[3/9] LAN estática via NetworkManager..."
nmcli -t -f NAME con show | grep -q '^wifi2lan-lan$' && nmcli con delete wifi2lan-lan || true
nmcli con add type ethernet ifname "$LAN_IF" con-name wifi2lan-lan ipv4.addresses "${LAN_IP}/24" ipv4.method manual ipv6.method ignore
nmcli con mod wifi2lan-lan connection.autoconnect yes
nmcli con up wifi2lan-lan || true

echo "[4/9] Wi-Fi autoconnect..."
nmcli radio wifi on || true
while IFS= read -r name; do nmcli con mod "$name" connection.autoconnect yes || true; done < <(nmcli -t -f NAME,TYPE con show | awk -F: '$2=="802-11-wireless"{print $1}')
nmcli dev set "$WIFI_IF" managed yes || true
nmcli dev wifi rescan || true

echo "[5/9] NAT/forward (iptables)..."
# Limpa regras antigas
iptables -t nat -D POSTROUTING -o "$WIFI_IF" -j MASQUERADE 2>/dev/null || true
iptables -D FORWARD -i "$LAN_IF" -o "$WIFI_IF" -j ACCEPT 2>/dev/null || true
iptables -D FORWARD -i "$WIFI_IF" -o "$LAN_IF" -m state --state ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || true
# Recria
iptables -t nat -A POSTROUTING -o "$WIFI_IF" -j MASQUERADE
iptables -A FORWARD -i "$LAN_IF" -o "$WIFI_IF" -j ACCEPT
iptables -A FORWARD -i "$WIFI_IF" -o "$LAN_IF" -m state --state ESTABLISHED,RELATED -j ACCEPT
netfilter-persistent save >/dev/null 2>&1 || true
netfilter-persistent reload >/dev/null 2>&1 || true
echo " - NAT ativo em $WIFI_IF <- $LAN_IF"
# Garantir encaminhamento IPv4 ativo (runtime + persistente)
sudo sysctl -w net.ipv4.ip_forward=1 >/dev/null
echo "net.ipv4.ip_forward=1" | sudo tee /etc/sysctl.d/99-ipforward.conf >/dev/null


echo "[6/9] DHCP (dnsmasq) na LAN..."
mkdir -p /etc/dnsmasq.d
cat > "$DNSMASQ_DROPIN" <<EOF
# Gerado por wifi-to-lan-install.sh
interface=${LAN_IF}
bind-interfaces
domain-needed
bogus-priv
dhcp-range=${LAN_RANGE_START},${LAN_RANGE_END},${LEASE_TIME}
dhcp-option=3,${LAN_IP}
dhcp-option=6,1.1.1.1,8.8.8.8
EOF
sed -i 's/^\#\?conf-dir=\/etc\/dnsmasq.d,*.conf/conf-dir=\/etc\/dnsmasq.d,*.conf/' /etc/dnsmasq.conf || true
systemctl restart dnsmasq
systemctl enable dnsmasq >/dev/null

echo "[7/9] Watchdog de Wi-Fi..."
cat > "$WATCHDOG_SH" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
detect_wifi_if(){ command -v iw >/dev/null && iw dev 2>/dev/null | awk '/Interface/ {print $2; exit}' || echo wlan0; }
WIFI_IF="$(detect_wifi_if)"
command -v nmcli >/dev/null 2>&1 || exit 0
state="$(nmcli -t -f GENERAL.STATE dev show "$WIFI_IF" 2>/dev/null | awk -F: '/GENERAL.STATE/{print $2}')"
ok_net=false; ping -I "$WIFI_IF" -c 1 -W 2 1.1.1.1 >/dev/null 2>&1 && ok_net=true
if [[ "$state" != "100 (connected)" || "$ok_net" == "false" ]]; then
  nmcli radio wifi on || true
  nmcli dev set "$WIFI_IF" managed yes || true
  nmcli dev disconnect "$WIFI_IF" || true
  nmcli dev wifi rescan || true
  mapfile -t KNOWN < <(nmcli -t -f NAME,TYPE,802-11-wireless.ssid con show | awk -F: '$2=="802-11-wireless"&&$3!=""{print $3}' | sort -u)
  best="$(nmcli -t -f SSID,SIGNAL dev wifi | sort -t: -k2 -nr | awk -F: -v k0="${KNOWN[*]}" 'BEGIN{split(k0,K," ");for(i in K)KS[K[i]]=1} $1!=""&&KS[$1]{print $1;exit}')"
  if [[ -n "${best:-}" ]]; then
    nmcli dev wifi connect "$best" ifname "$WIFI_IF" || true
  else
    nmcli con up id "$(nmcli -t -f NAME,TYPE con show | awk -F: '$2=="802-11-wireless"{print $1; exit}')" || true
  fi
fi
EOF
chmod +x "$WATCHDOG_SH"

cat > "$WATCHDOG_SERVICE" <<EOF
[Unit]
Description=wifi-to-lan AUTO watchdog
Wants=network-online.target
After=network-online.target
[Service]
Type=oneshot
ExecStart=$WATCHDOG_SH
EOF

cat > "$WATCHDOG_TIMER" <<EOF
[Unit]
Description=Executa watchdog wifi-to-lan a cada 30s
[Timer]
OnBootSec=20s
OnUnitActiveSec=30s
AccuracySec=5s
Unit=wifi-watchdog.service
[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now wifi-watchdog.timer >/dev/null

echo "[8/9] LED de pronto..."
if [[ "$LED_ENABLE" -eq 1 ]]; then
  cat > "$LED_SH" <<'EOF'
#!/usr/bin/env bash
# led-ready.sh — LED “pronto” com fallback (raspi-gpio -> gpiod)
# Mantém serviço vivo com sleep infinity (não depende de “hold mode”).

set -eu
PIN=${PIN:-26}
CHIP=${CHIP:-gpiochip0}
TIMEOUT=${TIMEOUT:-90}
SLEEP_STEP=${SLEEP_STEP:-2}
LAN_IF=${LAN_IF:-eth0}
LAN_PREFIX=${LAN_PREFIX:-192.168.77.}

have_cmd(){ command -v "$1" >/dev/null 2>&1; }

# Implementações de ON/OFF por ordem de preferência
if have_cmd raspi-gpio; then
  on()  { raspi-gpio set "$PIN" op dh; }
  off() { raspi-gpio set "$PIN" op dl; }
elif have_cmd gpioset; then
  # Tenta sintaxe com --chip (Trixie): gpioset -c gpiochip0 26=1
  if gpioset -c "$CHIP" "$PIN=1" 2>/dev/null; then
    on()  { gpioset -c "$CHIP" "$PIN=1"; }
    off() { gpioset -c "$CHIP" "$PIN=0"; }
  else
    # Fallback: chip posicional (algumas builds antigas)
    on()  { gpioset "$CHIP" "$PIN=1"; }
    off() { gpioset "$CHIP" "$PIN=0"; }
  fi
else
  echo "Nenhuma ferramenta de GPIO disponível (raspi-gpio/gpioset)."
  exit 1
fi

blink_short(){ on; sleep 0.15; off; sleep 0.15; }
blink_long() { on; sleep 0.50; off; sleep 0.50; }

nm_connected() {
  state="$(nmcli -t -f GENERAL.STATE dev show wlan0 2>/dev/null | awk -F: '/GENERAL.STATE/{print $2}' || true)"
  [ "$state" = "100 (connected)" ]
}
have_default_route() { ip route show default >/dev/null 2>&1; }
ping_ok()           { ping -I wlan0 -c 1 -W 2 1.1.1.1 >/dev/null 2>&1; }
eth_lan_ok()        { ip -4 addr show dev "$LAN_IF" | grep -q "inet ${LAN_PREFIX}"; }
dnsmasq_active()    { systemctl is-active --quiet dnsmasq; }

ready() { nm_connected && have_default_route && ping_ok && eth_lan_ok && dnsmasq_active; }

main() {
  off || true
  elapsed=0
  while [ $elapsed -lt $TIMEOUT ]; do
    if ready; then
      blink_short; blink_short
      on
      # Mantém o serviço vivo — LED permanece no estado atual
      sleep infinity
      exit 0
    fi
    sleep "$SLEEP_STEP"
    elapsed=$((elapsed + SLEEP_STEP))
  done
  blink_long; blink_long; blink_long
  off
  exit 1
}
main
EOF
  chmod +x "$LED_SH"

  cat > "$LED_SVC" <<EOF
[Unit]
Description=LED indicador de sistema pronto (GPIO${LED_GPIO})
Wants=NetworkManager.service dnsmasq.service
After=multi-user.target NetworkManager.service dnsmasq.service
[Service]
Type=simple
Environment=PIN=${LED_GPIO} TIMEOUT=${LED_TIMEOUT} SLEEP_STEP=${LED_SLEEP_STEP} LAN_IF=${LAN_IF} LAN_PREFIX=${LAN_PREFIX} CHIP=gpiochip0
ExecStart=$LED_SH
RemainAfterExit=yes
Restart=no
[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable --now led-ready.service >/dev/null || true
else
  echo " - LED desabilitado (LED_ENABLE=0)."
fi

echo "[9/9] Testes..."
if ping -I "$WIFI_IF" -c 1 -W 2 1.1.1.1 >/dev/null 2>&1; then
  echo "✅ Wi-Fi do Pi tem internet."
else
  echo "⚠️ Sem internet no Wi-Fi (verifique SSID/senha/sinal)."
fi
if iptables -t nat -C POSTROUTING -o "$WIFI_IF" -j MASQUERADE 2>/dev/null; then
  echo "✅ NAT ativo ($WIFI_IF ← $LAN_IF)."
else
  echo "❌ NAT ausente; refaça regras e salve."
fi

echo "------------------------------------------------------------"
echo "Concluído."
echo "• LAN (${LAN_IF}) -> ${LAN_IP}/24 + DHCP (${LAN_RANGE_START}-${LAN_RANGE_END})"
echo "• NAT/forward ativos; watchdog de Wi-Fi habilitado"
[[ "$LED_ENABLE" -eq 1 ]] && echo "• LED: GPIO${LED_GPIO} (raspi-gpio/gpiod) — 2x curto ao pronto; permanece aceso"
echo "------------------------------------------------------------"
