# 🛰️ raspi-ethernet-gateway

Sistema completo para transformar um **Raspberry Pi** em um **gateway Wi-Fi → LAN** autônomo, ideal para cenários de entrega e validação de sistemas de automação em campo — quando não há rede estruturada disponível.

---

## 📘 Visão geral

O **raspi-ethernet-gateway** permite que o Raspberry Pi:
- Receba **internet via Wi-Fi** (ex.: hotspot do celular);
- Forneça **rede cabeada com DHCP ativo** pela porta Ethernet;
- Atue como **roteador NAT** entre as interfaces (`wlan0` ↔ `eth0`);
- Exiba um **LED indicador** do estado do sistema (GPIO 26);
- Reestabeleça automaticamente a Wi-Fi caso caia;
- Forneça ferramentas de diagnóstico e limpeza completa.

> 💡 Projeto testado em Raspberry Pi 3B, Debian 12 (Trixie).

---

## 🪣 Preparação do sistema operacional

1. **Baixe o Raspberry Pi Imager** em:  
   https://www.raspberrypi.com/software/

2. **Grave a imagem no cartão microSD** usando o Imager:
   - **Sistema operacional:** `Raspberry Pi OS (64-bit)` — *Lite* (sem GUI) é suficiente.
   - **Dispositivo:** selecione o cartão microSD.
   - Opcional: use as configurações avançadas (⚙️) para pré-configurar hostname, usuário, senha, SSH e Wi‑Fi.

3. **Antes do primeiro boot** (acessando a partição `boot` do cartão — que no Raspberry Pi aparece como `/boot/firmware`):
   - Você pode colocar arquivos de configuração para provisionamento automático.
   - Arquivo recomendado para redes Wi‑Fi: `wpa_supplicant.conf` (texto, UTF‑8), exemplo:

```ini
country=BR
ctrl_interface=DIR=/var/run/wpa_supplicant GROUP=netdev
update_config=1

network={
    ssid="CASA_DA_PRAIA"
    psk="senha"
    key_mgmt=WPA-PSK
}

network={
    ssid="caverna"
    psk="xxx"
    key_mgmt=WPA-PSK
}
```

> Nota: a partição `boot` do SD é montada como `/boot/firmware` no sistema após o primeiro boot. Arquivos colocados em `boot`/`boot/firmware` são acessíveis e podem ser usados para configuração inicial.

---

## 🧩 Estrutura dos arquivos do projeto

```
raspi-ethernet-gateway/
├── wifi-to-lan-install.sh
├── wifi-to-lan-uninstall.sh
├── gateway-status.sh
└── lan-clientes.sh
```

---

## ⚙️ Requisitos

- Raspberry Pi 3B ou superior  
- Sistema baseado em **Debian 12 (Trixie)** ou **Raspberry Pi OS Bookworm**
- Conexão Wi-Fi configurada (via `wpa_supplicant.conf` ou NetworkManager)
- Acesso root via `sudo`

---

## 🚀 Instalação

1. Transfira a pasta `raspi-ethernet-gateway` para o Raspberry Pi (SCP, pendrive ou rede).  
2. Dê permissão de execução a todos os scripts e execute o instalador:

```bash
cd ~/raspi-ethernet-gateway
chmod +x *.sh
sudo ./wifi-to-lan-install.sh
```

3. Quando solicitado, confirme as operações.  
4. Ao finalizar, reinicie o sistema:
```bash
sudo reboot
```

Após o boot:
- O LED pisca duas vezes e fica **aceso fixo** quando o gateway está ativo.  
- A interface Ethernet (`eth0`) atua como **servidor DHCP (192.168.77.x)**.  
- Dispositivos conectados via cabo terão **acesso à internet via Wi-Fi**.

---

## 🔍 Diagnóstico

Execute:
```bash
./gateway-status.sh
```

O relatório exibe:
- Interfaces, IPs e rotas ativas;  
- Estado dos serviços (`dnsmasq`, `led-ready`, `wifi-watchdog`);  
- Disponibilidade de internet (`ping 1.1.1.1`);  
- Estado lógico do LED (`gpiod`).  

Para listar clientes conectados à LAN:
```bash
./lan-clientes.sh
```

---

## 🧹 Desinstalação

Restaura o sistema ao estado original:
```bash
sudo ./wifi-to-lan-uninstall.sh
```

O script:
- Desativa e remove `dnsmasq`, NAT, watchdog e LED;  
- Reativa o `dhcpcd`;  
- Limpa arquivos de configuração;  
- Pergunta antes de reiniciar.

---

## 💡 LED de status (GPIO 26)

| Estado | Significado |
|---------|--------------|
| **Apagado** | Sistema inicializando |
| **2 piscadas curtas** | Gateway pronto (Wi-Fi e LAN ativos) |
| **Aceso fixo** | Operação normal |
| **3 piscadas longas** | Falha de inicialização ou timeout |

Conexão recomendada:
- **Anodo (positivo)** → GPIO 26 (pino físico 37)  
- **Catodo (negativo)** → GND (pino físico 39)  
- Resistor de **330 Ω a 470 Ω**

---

## 🔧 Componentes internos

| Serviço / Script | Função |
|------------------|--------|
| `dnsmasq` | Servidor DHCP da LAN (192.168.77.0/24) |
| `iptables-persistent` | Mantém o roteamento NAT entre Wi-Fi e LAN |
| `wifi-watchdog.service/timer` | Garante reconexão automática da Wi-Fi |
| `led-ready.service` | Pisca e acende o LED quando o sistema está pronto |
| `libgpiod` | Interface moderna para controle de GPIOs (substitui sysfs) |

---

## 🧠 Troubleshooting rápido

| Sintoma | Causa provável | Solução |
|----------|----------------|----------|
| LED nunca acende | LED invertido ou GPIO incorreto | Verifique a ligação no pino 37 → resistor → GND 39 |
| Cliente Ethernet sem IP | `dnsmasq` inativo | `sudo systemctl restart dnsmasq` |
| Sem internet no cliente | NAT não ativo | `sudo netfilter-persistent reload` |
| LED aceso, mas sem internet | Wi-Fi conectado sem gateway | `nmcli dev wifi list` e `nmcli con show` |
| Mensagem “busy” ao usar `gpioget` | LED ocupado pelo serviço | Normal — significa que o LED está sob controle do `led-ready.service` |

---

## 🧾 Histórico de versões

| Data | Versão | Alterações |
|------|---------|------------|
| 2025-11-01 | v1.0 | Instalação e DHCP funcionais |
| 2025-11-02 | v1.1 | LED via `gpiod`, watchdog com timer, status expandido |
| 2025-11-02 | v1.2 | README GitHub e limpeza unificada |
| 2025-11-02 | v1.3 | Inclusão de `chmod +x *.sh` na instalação |
| 2025-11-02 | v1.4 | Adicionada seção de preparação do SO; senha oculta |

---

## 📜 Licença
Licença **MIT** — uso livre, sem garantias.  
© 2025 Jabur Consulting / Mau Maker

---

## 🧭 Repositório

📦 GitHub: https://github.com/SEU_USUARIO/raspi-ethernet-gateway
