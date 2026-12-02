# agent-vpn-sandbox

**Ejecuta agentes de IA para programar — Claude Code, Codex CLI, Gemini CLI, GitHub Copilot CLI, OpenCode, Amp, Goose o cualquier otro CLI — en un sandbox de Docker cuya única salida a la red es tu propio servidor VPN.** A prueba de fallos: si el túnel cae, el sandbox se queda sin red y nada sale por tu dirección IP real: una fuga de IP no tiene camino aquí.

[![ci](https://github.com/abdulovia/agent-vpn-sandbox/actions/workflows/ci.yml/badge.svg)](https://github.com/abdulovia/agent-vpn-sandbox/actions/workflows/ci.yml)
[![release](https://img.shields.io/github/v/release/abdulovia/agent-vpn-sandbox)](https://github.com/abdulovia/agent-vpn-sandbox/releases)
[![license](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

[English](README.md) | [Русский](README.ru.md) | [简体中文](README.zh-CN.md) | Español

Esta traducción sigue la versión v0.2.0; si README.md ha cambiado, manda la versión inglesa.

## Por qué

Un agente de programación ejecuta comandos que tú no escribiste y habla con servicios que tú no elegiste. De ahí se siguen dos cosas: no debería ver más de tu ordenador de lo que el proyecto necesita, y la red que usa debería ser tuya.

Una VPN encendida en todo el ordenador es un ajuste que se apaga, o que filtra mientras se reconecta. Aquí la salida es una propiedad del sandbox, no del ordenador:

- **Una sola salida, por construcción.** El contenedor del agente no tiene salida propia (egress). Comparte un espacio de nombres con un túnel de sing-box, y una regla de cortafuegos en ese espacio de nombres no deja llegar a la interfaz de red a nadie más que al propio sing-box. El enrutamiento por sí solo no basta: un proceso sin privilegios puede vincular un socket a la interfaz y salir directamente. La regla lo detiene.
- **Verificado desde fuera.** Cada 30 segundos, y otra vez antes de arrancar cualquier herramienta, se pregunta a servicios de eco qué dirección ven. Dos deben nombrar la dirección de tu servidor y ninguno otra; de lo contrario el sandbox se queda sin red. La comprobación nunca imprime la dirección equivocada: esa podría ser la tuya.
- **El DNS va por el mismo camino.** Cada paquete al puerto 53 se captura y se resuelve por DoH a través del túnel. Ningún resolvedor del anfitrión: sin fugas de DNS.
- **El propio sandbox del agente sigue funcionando.** Codex CLI y Claude Code aíslan sus comandos con bubblewrap; el perfil seccomp del contenedor permite los espacios de nombres de usuario que eso necesita. Obtienes ambas vallas.
- **Nada más del ordenador.** Sin capacidades, sistema de archivos raíz de solo lectura, techo de procesos y memoria, el proyecto montado en su propia ruta y un volumen home propio de cada herramienta. Ni socket de Docker, ni llavero, ni otros directorios.

## Cómo funciona

```
 tu ordenador                             un espacio de nombres de red de Docker
 ┌──────────────────────────────┐         ┌───────────────────────────────────────┐
 │ agent-vpn-sandbox (lanzador)  │         │ túnel: sing-box, TUN, cortafuegos      │
 │   avs claude "arregla los     │         │   cortafuegos: solo sing-box envía     │
 │   tests"          ──────────────────▶  │   por eth0 · DNS por DoH vía el túnel   │
 │                              │         ├───────────────────────────────────────┤
 │   imágenes etiquetadas con   │         │ claude · codex · gemini · copilot      │
 │   el hash de sus entradas;   │         │   sin capacidades · raíz de solo       │
 │   perfil en el llavero       │         │   lectura · seccomp · límites           │
 └──────────────────────────────┘         └───────────────────┬───────────────────┘
                                                              │ el outbound de tu perfil
                                                              ▼
                                                 tu servidor VPN  ──▶  internet
                                     WireGuard, VLESS, Shadowsocks, Trojan, Hysteria2, …
```

El lanzador arranca el túnel, espera hasta que la salida está confirmada y ejecuta la herramienta como contenedor desechable en ese espacio de nombres. El túnel nunca se recrea bajo una sesión en curso. Cuando termina la última sesión, el túnel desaparece: nada del sandbox sigue ejecutándose. Los detalles están en [docs/design.md](docs/design.md) (inglés); qué protege y qué no, en [docs/threat-model.md](docs/threat-model.md).

## Requisitos

- Docker con Compose v2: Docker Desktop en macOS (Apple Silicon e Intel) o Linux, Docker Engine en Linux, o la integración WSL2 de Docker Desktop.
- `jq` y `curl` en el anfitrión; `git` para la identidad con la que el agente hace sus commits.
- Un servidor VPN o proxy propio, y su dirección pública. Cualquiera que sing-box hable: WireGuard, Shadowsocks, VLESS (con REALITY), Trojan, VMess, Hysteria2, TUIC, SSH, AnyTLS, Tor o un proxy SOCKS/HTTP.

## Inicio rápido

```sh
git clone https://github.com/abdulovia/agent-vpn-sandbox.git
cd agent-vpn-sandbox
./install.sh                       # o: PREFIX="$HOME/.local" ./install.sh

avs doctor                         # Docker, jq, el perfil, las imágenes: qué falta
avs profile set < salida.json      # el perfil, más abajo
avs setup                           # construir las imágenes y verificar el sandbox
avs login claude                    # el paso del navegador va por el proxy del propio túnel
cd ~/codigo/mi-proyecto && avs claude  # el proyecto es el directorio actual
```

`avs` es el nombre corto de `agent-vpn-sandbox`. El primer `avs setup` construye las imágenes: unos minutos.

### El perfil

La dirección de salida que el mundo exterior debe ver, y cómo llegar al servidor:

```json
{
  "exit": { "ipv4": "203.0.113.10" },
  "endpoint": {
    "type": "wireguard",
    "address": ["10.8.0.2/32"],
    "private_key": "<tu clave>",
    "peers": [{ "address": "203.0.113.10", "port": 51820, "public_key": "<la clave del servidor>", "allowed_ips": ["0.0.0.0/0"] }]
  }
}
```

Para los demás protocolos la segunda parte es `"outbound"` con un outbound de sing-box de ese tipo: [examples/profiles/](examples/profiles/) tiene uno por protocolo, y [docs/profiles.md](docs/profiles.md) explica los campos. Un nombre de host se resuelve una vez, al guardar el perfil, y se fija a una dirección. El perfil vive en el llavero en un Mac y en `~/.config/avs/profile` en otros sistemas, nunca en el repositorio.

## Herramientas

| Herramienta | Ejecutar | Sin supervisión | Iniciar sesión | Su propio sandbox de comandos dentro |
|---|---|---|---|---|
| Claude Code | `avs claude` | `avs exec claude "…"` | `avs login claude`: un token de larga duración; su URL se abre en el navegador que va por el proxy | bubblewrap: funciona; `avs verify claude` comprueba que se puede activar |
| Codex CLI | `avs codex` | `avs exec codex "…"` | `avs login codex`: un código de dispositivo | bubblewrap: funciona, comprobado por efectos |
| Gemini CLI | `avs gemini` | `avs exec gemini "…"` | una clave de API en `~/.gemini/.env`, o una cuenta de Google | su sandbox opcional necesita Docker o Podman propios: dentro, la valla es el contenedor |
| GitHub Copilot CLI | `avs copilot` | `avs exec copilot "…"` | `avs login copilot`: un código de dispositivo | — |
| OpenCode | `avs opencode` | `avs exec opencode "…"` | `avs login opencode` | — |
| Amp | `avs amp` | `avs exec amp "…"` | `avs login amp`: imprime su página y acepta el código que muestra; la página se abre en el navegador que va por el proxy | — |
| Goose | `avs goose` | `avs exec goose "…"` | `avs login goose`: el proveedor y su clave se introducen en su propio diálogo; la página de acceso del proveedor se abre a mano en el navegador que va por el proxy | — |

Cualquier otro CLI está a un pequeño archivo de distancia: [`avs tools add`](examples/tools/qwen-code.sh). Las integradas se instalan desde lockfiles sin scripts de instalación; [docs/tools.md](docs/tools.md) lista los campos y los compromisos de cada una.

La herramienta que arranca un `avs` a secas es `AVS_TOOL` en `avs.env`; si no, Claude Code.

## Servidores de salida

| Protocolo | Dónde está el servidor | Ejemplo |
|---|---|---|
| WireGuard | `endpoint` | [wireguard.json](examples/profiles/wireguard.json) |
| Shadowsocks | `outbound` | [shadowsocks.json](examples/profiles/shadowsocks.json) |
| VLESS + REALITY | `outbound` | [vless-reality.json](examples/profiles/vless-reality.json) |
| Trojan | `outbound` | [trojan.json](examples/profiles/trojan.json) |
| VMess | `outbound` | [vmess.json](examples/profiles/vmess.json) |
| Hysteria2 | `outbound` | [hysteria2.json](examples/profiles/hysteria2.json) |
| TUIC | `outbound` | [tuic.json](examples/profiles/tuic.json) |
| SSH | `outbound` | [ssh.json](examples/profiles/ssh.json) |
| AnyTLS | `outbound` | [anytls.json](examples/profiles/anytls.json) |

Un proxy SOCKS o HTTP también sirve, con la salvedad de que el enlace hasta él es lo que el proxy dé: prefiere un tipo que cifre. `direct`, `block`, `selector` y `urltest` se rechazan: la salida tiene que ser un solo servidor, para que una sola dirección pueda verificarse. Las salidas que rotan su dirección aún no son compatibles.

## Comandos

```
avs [TOOL] [args…]        ejecutar una herramienta aquí; el proyecto es el directorio actual
avs run TOOL [args…]      lo mismo, explícito
avs exec TOOL "petición"  una petición de entrada, la respuesta de salida
avs shell [-c CMD]        un shell corriente dentro del sandbox, en este directorio
avs login [TOOL]          iniciar sesión dentro del sandbox; el paso del navegador va por su túnel
avs tools                 las herramientas de esta copia;  tools info TOOL;  tools add FILE;  tools remove TOOL
avs profile set|export|import         el perfil de salida (llavero, o AVS_PROFILE_JSON)
avs auth TOOL export|import          la cuenta de una herramienta, cifrada con una frase
avs config TOOL show|edit|path       el archivo de configuración de la herramienta, en el volumen home
avs volume add DIR | list | remove DIR   un directorio pesado del proyecto, en un volumen
avs status | verify | doctor | logs [--debug] | setup | upgrade | down | uninstall
```

Los ajustes van en `avs.env` junto al lanzador; cada valor tiene un valor por omisión ([avs.env.example](avs.env.example)): dónde está el perfil, la herramienta por defecto, un tiempo de inactividad para el túnel, los límites del contenedor, el puerto del proxy de inicio de sesión.

## Qué demuestra `verify`

`avs verify` es la razón para confiar en el sandbox en *tu* máquina, con *tu* servidor:

1. **El cortafuegos** está en su sitio en el espacio de nombres del túnel.
2. **El propio sandbox de la herramienta** funciona — donde la herramienta lo tiene: un comando aislado escribe dentro del espacio de trabajo, no fuera, y llega a la red solo por la salida.
3. **La tormenta**: un proceso sin privilegios prueba todas las salidas que tiene — sockets vinculados a la interfaz, `SO_BINDTODEVICE`, IPv6, UDP y STUN, ICMP, DNS a otros resolvedores, sockets en crudo, rutas y sysctls, un espacio de nombres propio — y cada intento se juzga por lo que responde el mundo exterior. Ninguno puede mostrar una dirección distinta de la de salida.

Se niega a ejecutarse mientras el propio ordenador salga por el mismo servidor (una VPN hacia él encendida): con eso, la comprobación de salida no podría distinguir el túnel de la conexión propia del ordenador, y un informe en verde no significaría nada.

## Plataformas

- **macOS**: Docker Desktop; desarrollado y verificado en Apple Silicon. Las imágenes se construyen también para Intel.
- **Linux**: Docker Engine; sin llavero, así que el perfil es un archivo. La regla del cortafuegos entra por el backend de iptables al que responde el kernel del anfitrión, el clásico o nftables; los módulos que necesita (`xt_owner`, `xt_conntrack`) los tiene cualquier anfitrión con Docker, o los carga `modprobe`. Toda la batería de pruebas, incluida una ejecución de extremo a extremo contra un par WireGuard creado para la prueba ([test/ci.sh](test/ci.sh)), corre en CI sobre Ubuntu.
- **Windows**: por WSL2 y la integración de Docker Desktop, como Linux. Aún sin probar: los reportes son bienvenidos.

## Preguntas frecuentes

**¿Oculta mi dirección IP al proveedor de IA?**
Todo lo que envía el proceso del agente sale desde la dirección de tu servidor: el proveedor, y cualquier otro servicio con el que hable el agente, ven esa. El operador del servidor, a su vez, ve el tráfico. Lo que no hace es disfrazar el tráfico de otra cosa, ni cambiar el comportamiento de la cuenta.

**¿Es esto una VPN?**
No. Es un sandbox con una salida obligatoria. El servidor VPN o proxy es tuyo: este proyecto pone la valla alrededor del agente y la prueba de que la valla aguanta.

**¿Por qué no encender simplemente una VPN?**
Porque es un interruptor. Puede estar apagado, puede caerse y reconectarse mientras las aplicaciones siguen enviando, y cubre todo el ordenador por igual. Aquí, «apagado» significa que el sandbox no tiene red en absoluto.

**¿Qué pasa cuando el túnel muere?**
El sandbox pierde la red y se queda así; nada se redirige. Una sesión en curso sigue en curso, y una notificación avisa de que la salida se ha ido. Una sesión nueva espera a que el túnel se recupere, y se niega si no lo hace.

**¿Puedo usar una VPN comercial?**
Si te da una configuración que sing-box entiende y una dirección fija que conoces, sí. Un servicio que rota su dirección de salida no se puede verificar y aún no es compatible.

**¿Sigue funcionando el propio sandbox del agente?**
Para Codex CLI y Claude Code, sí: ambos usan bubblewrap, y el perfil seccomp permite lo que necesita. El sandbox opcional de Gemini CLI necesita Docker o Podman propios, cosa que un contenedor no puede tener; dentro de agent-vpn-sandbox la valla es el contenedor.

**¿Qué de mi ordenador puede alcanzar el agente?**
El directorio del proyecto, montado en la misma ruta que tiene en el anfitrión, y el volumen home propio de la herramienta con su estado. Nada más: ningún otro directorio, ningún socket de Docker, ningún llavero. Los permisos propios del agente se aplican además de esto.

**¿Funciona con la extensión de agente de un IDE?**
No en esta versión: la extensión se ejecuta fuera del sandbox. El CLI dentro de él es la forma admitida; [la hoja de ruta](https://github.com/abdulovia/agent-vpn-sandbox/milestones) sigue el resto.

**¿Lo permiten los proveedores?**
Eso va entre tú y ellos; lee sus condiciones. Este proyecto no cambia nada en la cuenta, solo desde dónde sale el tráfico.

## Alternativas

[gluetun](https://github.com/passteque/gluetun) pone un cliente VPN en un contenedor para que lo usen otros; [vpnonly](https://github.com/kanishkdan/vpnonly) enruta las aplicaciones elegidas por WireGuard en macOS; [jailoc](https://github.com/seznam/jailoc) ejecuta agentes en microVM con reglas de salida; [locklane](https://github.com/leoaic0nt3nt/locklane) es Claude Code con un kill switch de VPN. agent-vpn-sandbox se diferencia en estar construido en torno a una única salida verificada para cualquier CLI: la regla del cortafuegos, la comprobación de salida desde fuera y el inicio de sesión por el proxy del propio túnel.

## Colaboradores

El proyecto lo construyen las personas cuyos cambios están en él, y la primera contribución de fuera llegó al día siguiente del lanzamiento: [@samriddhi34](https://github.com/samriddhi34) trajo OpenCode como herramienta integrada ([#18](https://github.com/abdulovia/agent-vpn-sandbox/pull/18)). La [lista de colaboradores](https://github.com/abdulovia/agent-vpn-sandbox/graphs/contributors) la lleva GitHub; con un pull request fusionado ya estás en ella. A quien contribuye con regularidad se le invita a ser colaborador del repositorio, con voz en los issues y los pull requests.

## Hoja de ruta y contribuciones

Lo previsto está en los [milestones](https://github.com/abdulovia/agent-vpn-sandbox/milestones); los issues con la etiqueta [`good first issue`](https://github.com/abdulovia/agent-vpn-sandbox/labels/good%20first%20issue) son buen punto de partida. [CONTRIBUTING.md](CONTRIBUTING.md) tiene el entorno de desarrollo y las pruebas. Problemas de seguridad: [SECURITY.md](SECURITY.md).

## Licencia

[MIT](LICENSE)
