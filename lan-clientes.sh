#!/usr/bin/env bash
# lan-clientes.sh — Lista clientes na LAN com detalhes (DHCP dnsmasq + ARP + OUI opcional)
# Versão: 2025-10-28

set -euo pipefail

IFACE="eth0"
LEASES="/var/lib/misc/dnsmasq.leases"
INCLUDE_ARP_ONLY=false
DO_PING=false

while getopts ":i:l:ap" opt; do
  case "$opt" in
    i) IFACE="$OPTARG" ;;
    l) LEASES="$OPTARG" ;;
    a) INCLUDE_ARP_ONLY=true ;;
    p) DO_PING=true ;;
    \?) echo "Uso: $0 [-i iface] [-l /caminho/leases] [-a] [-p]" >&2; exit 1 ;;
  esac
done

if [[ ! -r "$LEASES" ]]; then
  echo "Arquivo de leases não encontrado ou sem leitura: $LEASES"
  echo "Ajuste com: $0 -l /caminho/para/dnsmasq.leases"
  exit 1
fi

# Base OUI (opcional): tente localizar
OUI_DB=""
for f in /usr/share/ieee-data/oui.txt /usr/share/ieee-oui.txt /usr/share/misc/oui.txt; do
  [[ -r "$f" ]] && OUI_DB="$f" && break
done
# Dica para instalar se desejar
if [[ -z "$OUI_DB" ]]; then
  OUI_HINT="(instale a base OUI com: sudo apt install ieee-data)"
else
  OUI_HINT=""
fi

# Carrega ARP (ip neighbor) para a interface
# Formato: IP MAC STATE
declare -A ARP_MAC ARP_STATE
while read -r IP dev kw IF state STATE mac MAC rest; do
  # ip neigh show dev eth0 => linhas do tipo: "192.168.77.23 dev eth0 lladdr aa:bb:cc:dd:ee:ff REACHABLE"
  [[ "$dev" != "dev" || "$IF" != "$IFACE" ]] && continue
  # alguns formatos variam, então normalizamos
  if [[ "$kw" == "lladdr" ]]; then
    ARP_MAC["$IP"]="$state"
    ARP_STATE["$IP"]="$STATE"
  else
    # fallback simples (quando falta lladdr)
    ARP_STATE["$IP"]="$state"
  fi
done < <(ip neigh show dev "$IFACE" 2>/dev/null || true)

# Função: fabricante por OUI
lookup_oui() {
  local mac="$1"
  local oui="${mac^^}"
  oui="${oui:0:8}"           # AA:BB:CC
  if [[ -n "$OUI_DB" ]]; then
    # formatos variam; tentamos chaves "AA-BB-CC" e "AABBCC"
    local key1="${oui//:/-}"
    local key2="${oui//:/}"
    # Greps cuidadosos e rápidos
    local res
    res="$(grep -i -m1 -E "^($key1|$key2)" "$OUI_DB" 2>/dev/null || true)"
    if [[ -n "$res" ]]; then
      echo "$res" | sed -E 's/^\S+\s+//; s/\s{2,}/ /g'
      return
    fi
  fi
  echo "—"
}

# Cabeçalho
printf "%-15s  %-17s  %-22s  %-9s  %-19s  %-19s  %-9s\n" "IP" "MAC" "HOSTNAME" "ARP" "LEASE_FIM" "RESTANTE" "FABRICANTE"
printf "%-15s  %-17s  %-22s  %-9s  %-19s  %-19s  %-9s\n" "--------------" "-----------------" "----------------------" "---------" "-------------------" "-------------------" "---------"

now=$(date +%s)

# Para controle de duplicados
declare -A SEEN_IP

# 1) Listar do leases (fonte principal)
while read -r EXP MAC IP HOST REST; do
  [[ -z "$IP" || "$IP" == "#"* ]] && continue

  # Lease infinito?
  local_exp="$EXP"
  lease_end_human=""
  remaining_human=""
  if [[ "$local_exp" == "0" ]]; then
    lease_end_human="infinito"
    remaining_human="infinito"
  else
    # Pode estar em epoch ou 'never' dependendo do build; tratamos epoch
    if [[ "$local_exp" =~ ^[0-9]+$ ]]; then
      delta=$(( local_exp - now ))
      if (( delta < 0 )); then
        remaining_human="expirado"
      else
        # formata delta ~human
        # (dias hh:mm:ss simples)
        days=$((delta/86400)); rem=$((delta%86400))
        hh=$((rem/3600)); rem=$((rem%3600))
        mm=$((rem/60)); ss=$((rem%60))
        remaining_human=$(printf "%dd %02d:%02d:%02d" "$days" "$hh" "$mm" "$ss")
      fi
      lease_end_human="$(date -d @"$local_exp" "+%Y-%m-%d %H:%M:%S")"
    else
      lease_end_human="$local_exp"
      remaining_human="—"
    fi
  fi

  # Hostname legível
  [[ "$HOST" == "*" || -z "$HOST" ]] && HOST="(sem-nome)"

  # Estado ARP
  arp_state="${ARP_STATE[$IP]:-—}"

  # Ping opcional
  if $DO_PING; then
    if ping -c 1 -W 1 "$IP" >/dev/null 2>&1; then
      [[ "$arp_state" == "—" ]] && arp_state="ALIVE"
    else
      [[ "$arp_state" == "—" ]] && arp_state="NOK"
    fi
  fi

  # Fabricante
  vendor="$(lookup_oui "$MAC")"

  printf "%-15s  %-17s  %-22s  %-9s  %-19s  %-19s  %-9s\n" "$IP" "$MAC" "$HOST" "$arp_state" "$lease_end_human" "$remaining_human" "$vendor"

  SEEN_IP["$IP"]=1
done < "$LEASES"

# 2) Se solicitado, incluir IPs vistos na ARP mas sem lease (estáticos)
if $INCLUDE_ARP_ONLY; then
  # Descobre sub-rede da iface (para filtrar vizinhos)
  SUBNET=$(ip -o -f inet addr show "$IFACE" | awk '{print $4}' | head -n1)
  if [[ -n "$SUBNET" ]]; then
    for ip in "${!ARP_STATE[@]}"; do
      [[ -n "${SEEN_IP[$ip]:-}" ]] && continue
      # Apenas IPs da mesma sub-rede
      if ipcalc_out="$(ipcalc -c "$SUBNET" "$ip" 2>/dev/null)" && [[ "$ipcalc_out" == *"OK"* ]]; then
        mac="${ARP_MAC[$ip]:-—}"
        host="$(getent hosts "$ip" | awk '{print $2}' | head -n1)"
        [[ -z "$host" ]] && host="(estático/sem-lease)"
        state="${ARP_STATE[$ip]:-—}"
        vendor="—"
        [[ "$mac" != "—" ]] && vendor="$(lookup_oui "$mac")"
        # Ping opcional
        if $DO_PING; then
          if ping -c 1 -W 1 "$ip" >/dev/null 2>&1; then
            [[ "$state" == "—" ]] && state="ALIVE"
          else
            [[ "$state" == "—" ]] && state="NOK"
          fi
        fi
        printf "%-15s  %-17s  %-22s  %-9s  %-19s  %-19s  %-9s\n" "$ip" "$mac" "$host" "$state" "—" "—" "$vendor"
      fi
    done
  fi
fi

# Rodapé com dica da OUI
[[ -n "$OUI_HINT" ]] && echo -e "\nDica OUI: $OUI_HINT"

