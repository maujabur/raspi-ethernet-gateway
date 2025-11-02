#!/usr/bin/env bash
# wifi-to-lan-uninstall.sh — restaura sistema ao estado de fábrica
# Versão: 2025-11-02T01:28-03 (sudo-check + LED off: gpiod → raspi-gpio)

set -euo pipefail

# --- Verificação de privilégios ---
if [[ $EUID -ne 0 ]]; then
  echo "Este script requer privilégios de root. Rode com: sudo $0"
  exit 1
fi

LED_GPIO=${LED_GPIO:-26}
LED_CHIP=${LED_CHIP:-gpiochip0}
DEFAULT_TIMEOUT=15

# --- Confirmação inicial ---
read -t "$DEFAULT_TIMEOUT" -r -p "Remover toda a configuração wifi-to-lan e restaurar o sistema? [y/N]: " CONFIRM || CONFIRM="n"
CONFIRM=${CONFIRM,,}
if [[ "$CONFIRM" != "y" && "$CONFIRM" != "yes" ]]; then
  echo "Cancelado."
  exit 0
fi

echo "==> Iniciando remoção de wifi-to-lan..."

# 1) Parar/Desabilitar serviços
systemctl stop dnsmasq 2>/dev/null || true
systemctl disable dnsmasq 2>/dev/null || true
systemctl stop wifi-watchdog.timer 2>/dev/null || true
systemctl disable wifi-watchdog.timer 2>/dev/null || true
systemctl stop wifi-watchdog.service 2>/dev/null || true
systemctl disable wifi-watchdog.service 2>/dev/null || true
systemctl stop led-ready.service 2>/dev/null || true
systemctl disable led-ready.service 2>/dev/null || true

# 2) Remover arquivos
echo "==> Removendo arquivos..."
rm -f /etc/dnsmasq.d/wifi-to-lan.conf
rm -f /usr/local/bin/wifi-watchdog.sh
rm -f /usr/local/bin/led-ready.sh
rm -f /etc/systemd/system/wifi-watchdog.service
rm -f /etc/systemd/system/wifi-watchdog.timer
rm -f /etc/systemd/system/led-ready.service

# 3) Remover conexão NM criada pelo install
if command -v nmcli >/dev/null 2>&1 && nmcli -t -f NAME con show | grep -q '^wifi2lan-lan$'; then
  echo "==> Removendo conexão wifi2lan-lan..."
  nmcli con delete wifi2lan-lan || true
fi

# 4) Restaurar DHCP padrão (dhcpcd)
echo "==> Restaurando DHCP padrão..."
systemctl enable --now dhcpcd >/dev/null 2>&1 || true

# 5) Desinstalar pacotes do roteador (mantém raspi-gpio, se existir)
echo "==> Removendo pacotes relacionados..."
DEBIAN_FRONTEND=noninteractive apt-get remove -y --purge dnsmasq iptables-persistent netfilter-persistent gpiod || true
apt-get autoremove -y >/dev/null 2>&1 || true

# 6) Limpar NAT/iptables
echo "==> Limpando NAT e regras de encaminhamento..."
iptables -t nat -F || true
iptables -F FORWARD || true
command -v netfilter-persistent >/dev/null 2>&1 && netfilter-persistent save >/dev/null 2>&1 || true

# 7) Apagar leases residuais do dnsmasq
LEASES_FILE="/var/lib/misc/dnsmasq.leases"
if [[ -f "$LEASES_FILE" ]]; then
  echo "==> Removendo leases residuais ($LEASES_FILE)..."
  rm -f "$LEASES_FILE"
fi

# 8) Desligar LED com fallback (gpiod → raspi-gpio)
echo "==> Desligando LED (GPIO${LED_GPIO})..."
if command -v gpioset >/dev/null 2>&1; then
  gpioset -c "$LED_CHIP" "${LED_GPIO}=0" 2>/dev/null || gpioset "$LED_CHIP" "${LED_GPIO}=0" 2>/dev/null || true
elif command -v raspi-gpio >/dev/null 2>&1; then
  raspi-gpio set "$LED_GPIO" op dl || true
else
  echo "(Nenhuma ferramenta para GPIO encontrada — gpioset/raspi-gpio ausentes; ignorado)"
fi

# 9) Recarregar systemd
systemctl daemon-reload
systemctl reset-failed >/dev/null 2>&1 || true

echo "------------------------------------------------------------"
echo "✅ Sistema restaurado ao padrão."
echo "   - dnsmasq/watchdog/LED removidos"
echo "   - NAT limpo; sem DHCP na LAN (eth0 deverá pegar 169.254.x.x)"
echo "   - dhcpcd reativado (padrão)"
echo "------------------------------------------------------------"

# 10) Perguntar reboot
read -t "$DEFAULT_TIMEOUT" -r -p "Deseja reiniciar agora? [y/N]: " REBOOT || REBOOT="n"
REBOOT=${REBOOT,,}
if [[ "$REBOOT" == "y" || "$REBOOT" == "yes" ]]; then
  echo "Reiniciando..."
  sleep 1
  reboot
else
  echo "Reinicialização ignorada."
fi
